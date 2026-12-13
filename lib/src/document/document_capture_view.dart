import 'dart:async';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

import 'document_config.dart';
import 'identity_api.dart';

const double _cardAspect = 1.586; // ID-1: 85.6 × 54 mm
const Duration _pollEvery = Duration(milliseconds: 1500);
const Duration _pollTimeout = Duration(seconds: 90);

const Map<String, String> _hintText = {
  'retake_low_resolution': 'Move closer so the document fills the frame.',
  'retake_blurry': 'The photo is blurry. Hold steady and let the camera focus.',
  'retake_glare': 'There is glare on the document. Tilt it away from the light.',
  'retake_too_dark': 'It is too dark. Move somewhere brighter.',
  'retake_too_bright': 'It is too bright. Avoid direct light on the document.',
  'retake_document_not_found': 'We could not find the document. Place it inside the frame on a plain surface.',
  'retake_move_closer': 'Move closer so the document fills the frame.',
};

enum _Phase { camera, review, busy, done, error }

/// Captures an ID document for an identity session (plan v2 §3).
///
/// Rear camera with a card frame, photo review, upload to presigned URLs, a
/// server quality gate (retake with advice, at most twice), then submit and
/// wait for the document result. Uploads the camera's own JPEG; the server
/// finds and flattens the document, so nothing is cropped on the device.
///
/// The session decision itself arrives on your server by webhook.
class DocumentCaptureView extends StatefulWidget {
  const DocumentCaptureView({super.key, required this.config, required this.onResult});

  final DocumentCaptureConfig config;

  /// Called exactly once with the outcome.
  final void Function(DocumentCaptureResult result) onResult;

  @override
  State<DocumentCaptureView> createState() => _DocumentCaptureViewState();
}

class _DocumentCaptureViewState extends State<DocumentCaptureView> with WidgetsBindingObserver {
  late final IdentitySessionApi _api = IdentitySessionApi(
    backendBaseUrl: widget.config.backendBaseUrl,
    publicKey: widget.config.publicKey,
    sessionId: widget.config.sessionId,
    clientSecret: widget.config.clientSecret,
  );

  CameraController? _camera;
  _Phase _phase = _Phase.camera;
  String _side = 'front';
  Uint8List? _front;
  Uint8List? _pending; // photo under review
  List<String> _advice = const [];
  String _busyText = '';
  String? _message;
  bool _capturing = false;
  int _qualityFailures = 0;
  bool _delivered = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_openCamera());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _camera?.dispose();
    _api.close();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Release the camera in the background; reopen on return.
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      final cam = _camera;
      _camera = null;
      cam?.dispose();
      if (mounted) setState(() {});
    } else if (state == AppLifecycleState.resumed && _phase == _Phase.camera && _camera == null) {
      unawaited(_openCamera());
    }
  }

  Future<void> _openCamera() async {
    try {
      final cams = await availableCameras();
      if (cams.isEmpty) throw CameraException('noCamera', 'No camera available');
      final back = cams.firstWhere((c) => c.lensDirection == CameraLensDirection.back, orElse: () => cams.first);
      final controller = CameraController(
        back,
        ResolutionPreset.veryHigh, // OCR needs detail
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.jpeg,
      );
      await controller.initialize();
      try {
        await controller.setFocusMode(FocusMode.auto);
        await controller.setFlashMode(FlashMode.off); // flash causes glare on laminated cards
      } catch (_) {
        // not supported on every device
      }
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() => _camera = controller);
    } on CameraException catch (e) {
      final denied = e.code.contains('Denied') || e.code.contains('denied');
      _fail(denied ? 'Camera access was denied. Allow it in Settings and try again.' : 'The camera could not be started.');
    }
  }

  Future<void> _takePhoto() async {
    final cam = _camera;
    if (cam == null || !cam.value.isInitialized || _capturing) return;
    setState(() => _capturing = true);
    try {
      final file = await cam.takePicture();
      final bytes = await file.readAsBytes();
      setState(() {
        _pending = bytes;
        _phase = _Phase.review;
      });
    } on CameraException {
      _snack('Could not take the photo. Try again.');
    } finally {
      if (mounted) setState(() => _capturing = false);
    }
  }

  void _retake() => setState(() {
        _pending = null;
        _phase = _Phase.camera;
      });

  Future<void> _usePhoto() async {
    final photo = _pending!;
    if (_side == 'front') {
      _front = photo;
      if (widget.config.shouldCaptureBack) {
        setState(() {
          _side = 'back';
          _pending = null;
          _advice = const [];
          _phase = _Phase.camera;
        });
        return;
      }
      await _upload(photo, null);
    } else {
      await _upload(_front!, photo);
    }
  }

  Future<void> _upload(Uint8List front, Uint8List? back) async {
    try {
      _busy('Uploading…');
      final urls = await _api.uploadUrls(back: back != null);
      await _api.put(urls.front, front);
      if (back != null && urls.back != null) await _api.put(urls.back!, back);

      _busy('Checking the photo…');
      final (passed, hints) = await _api.qualityCheck('front');
      // Retake with the server's advice, but never trap the user.
      if (!passed && _qualityFailures < 2) {
        _qualityFailures++;
        setState(() {
          _advice = hints;
          _side = 'front';
          _front = null;
          _pending = null;
          _phase = _Phase.camera;
        });
        if (_camera == null) unawaited(_openCamera());
        return;
      }

      _busy('Submitting…');
      final submitted = await _api.submit(
        captureNonce: urls.captureNonce,
        back: back != null,
        consent: widget.config.consent,
      );
      var status = submitted;
      if (widget.config.waitForResult) {
        _busy('Verifying your document…');
        status = await _waitForDocument() ?? submitted;
      }
      final doc = (status['document'] as Map?)?.cast<String, dynamic>();
      final result = DocumentCaptureResult(
        submitted: true,
        sessionStatus: status['status'] as String?,
        documentStatus: doc?['status'] as String?,
        retakeHints: ((doc?['retakeHints'] as List?) ?? const []).cast<String>(),
      );
      setState(() {
        _phase = _Phase.done;
        _message = result.documentStatus == 'rejected' || result.documentStatus == 'failed'
            ? 'We could not verify this document.'
            : 'Document submitted.';
      });
      _deliver(result);
    } on IdentityApiException catch (e) {
      _fail(e.message);
    }
  }

  Future<Map<String, dynamic>?> _waitForDocument() async {
    final until = DateTime.now().add(_pollTimeout);
    Map<String, dynamic>? last;
    while (mounted && DateTime.now().isBefore(until)) {
      last = await _api.status();
      final s = (last['document'] as Map?)?['status'];
      if (s != null && s != 'processing' && s != 'requires_input') return last;
      await Future<void>.delayed(_pollEvery);
    }
    return last;
  }

  void _busy(String text) {
    final cam = _camera;
    _camera = null;
    cam?.dispose();
    setState(() {
      _busyText = text;
      _phase = _Phase.busy;
    });
  }

  void _fail(String message) {
    if (!mounted) return;
    setState(() {
      _phase = _Phase.error;
      _message = message;
    });
    _deliver(DocumentCaptureResult(submitted: false, error: message));
  }

  void _deliver(DocumentCaptureResult r) {
    if (_delivered) return;
    _delivered = true;
    widget.onResult(r);
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(text)));
  }

  // --- UI ---------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final colors = widget.config.colors;
    return ColoredBox(
      color: Colors.black,
      child: switch (_phase) {
        _Phase.camera => _cameraUi(colors.primaryColor),
        _Phase.review => _reviewUi(colors.primaryColor),
        _Phase.busy => _centered(const CircularProgressIndicator(color: Colors.white), _busyText),
        _Phase.done => _centered(
            Icon(_message == 'Document submitted.' ? Icons.check_circle : Icons.error, color: Colors.white, size: 56),
            _message ?? '',
          ),
        _Phase.error => _centered(const Icon(Icons.error_outline, color: Colors.white, size: 56), _message ?? ''),
      },
    );
  }

  Widget _cameraUi(Color accent) {
    final cam = _camera;
    final label = widget.config.documentType.label;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (cam != null && cam.value.isInitialized)
          FittedBox(
            fit: BoxFit.cover,
            child: SizedBox(
              // previewSize is landscape; the preview is shown upright in portrait.
              width: cam.value.previewSize?.height ?? 1080,
              height: cam.value.previewSize?.width ?? 1920,
              child: CameraPreview(cam),
            ),
          )
        else
          const Center(child: CircularProgressIndicator(color: Colors.white)),
        const _CardFrame(),
        Positioned(
          top: 16,
          left: 16,
          right: 16,
          child: SafeArea(
            child: _Panel(
              children: [
                Text(
                  _side == 'front' ? 'Front of your $label' : 'Back of your $label',
                  style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 4),
                const Text(
                  'Place the document inside the frame on a plain surface. Avoid glare.',
                  style: TextStyle(color: Colors.white70, fontSize: 13),
                  textAlign: TextAlign.center,
                ),
                if (_advice.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(color: const Color(0x29FAB219), borderRadius: BorderRadius.circular(10)),
                    child: Text(
                      _advice.map((h) => _hintText[h] ?? 'Please retake the photo.').toSet().join(' '),
                      style: const TextStyle(color: Color(0xFFFCD57A), fontSize: 13),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        Positioned(
          bottom: 28,
          left: 0,
          right: 0,
          child: SafeArea(
            child: Center(
              child: Semantics(
                button: true,
                label: 'Take photo',
                child: GestureDetector(
                  onTap: _takePhoto,
                  child: Container(
                    width: 72,
                    height: 72,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 4),
                      color: _capturing ? Colors.white54 : Colors.white24,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _reviewUi(Color accent) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Check your photo',
                style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            const Text('Make sure all text is readable, with no glare or blur.',
                style: TextStyle(color: Colors.white70, fontSize: 13)),
            const SizedBox(height: 16),
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Image.memory(_pending!, fit: BoxFit.contain, gaplessPlayback: true),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Colors.white38),
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    onPressed: () {
                      _retake();
                      if (_camera == null) unawaited(_openCamera());
                    },
                    child: const Text('Retake'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: accent, padding: const EdgeInsets.symmetric(vertical: 14)),
                    onPressed: _usePhoto,
                    child: const Text('Use this photo'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _centered(Widget icon, String text) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            icon,
            const SizedBox(height: 16),
            Text(text, style: const TextStyle(color: Colors.white, fontSize: 16), textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: const Color(0xC00E1326),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Colors.white24),
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: children),
      );
}

/// Dims everything outside a centred ID-card frame.
class _CardFrame extends StatelessWidget {
  const _CardFrame();

  @override
  Widget build(BuildContext context) => IgnorePointer(child: CustomPaint(painter: _FramePainter(), size: Size.infinite));
}

class _FramePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    var w = size.width * 0.88;
    var h = w / _cardAspect;
    if (h > size.height * 0.7) {
      h = size.height * 0.7;
      w = h * _cardAspect;
    }
    final rect = RRect.fromRectAndRadius(
      Rect.fromCenter(center: size.center(Offset.zero), width: w, height: h),
      const Radius.circular(14),
    );
    final scrim = Path()
      ..addRect(Offset.zero & size)
      ..addRRect(rect)
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(scrim, Paint()..color = const Color(0x8C070913));
    canvas.drawRRect(
      rect,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
