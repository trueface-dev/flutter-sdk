import 'package:flutter/material.dart';

import 'address_config.dart';
import 'address_verification.dart';

enum _Step { loading, enterAddress, confirmAddress, disclosure, permission, pin, starting, done, error }

/// Ready-made address verification flow: address entry (when the merchant
/// sent none) → confirmation → prominent background-location disclosure and
/// consent → permission → at-home pin → start background sampling.
///
/// Build your own UI with [TrueFaceAddressVerification] if this does not fit;
/// keep the disclosure step either way (Google Play requires it before the
/// background location prompt).
class AddressVerificationFlow extends StatefulWidget {
  const AddressVerificationFlow({
    super.key,
    required this.config,
    required this.onStarted,
    this.onCancel,
    this.appName = 'This app',
  });

  final AddressVerificationConfig config;

  /// Background sampling is scheduled; the result arrives on your server by webhook.
  final void Function(AddressSamplingStatus status) onStarted;
  final VoidCallback? onCancel;

  /// Shown in the disclosure ("`appName` collects location data…").
  final String appName;

  @override
  State<AddressVerificationFlow> createState() => _AddressVerificationFlowState();
}

class _AddressVerificationFlowState extends State<AddressVerificationFlow> {
  late final TrueFaceAddressVerification _av = TrueFaceAddressVerification(widget.config);
  final _addressCtrl = TextEditingController();
  _Step _step = _Step.loading;
  AddressInfo? _info;
  String? _error;
  bool _busy = false;
  bool _consent = false;
  LocationPermissionLevel? _level;
  int _windowDays = 5;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _addressCtrl.dispose();
    _av.close();
    super.dispose();
  }

  Future<void> _guard(Future<void> Function() f) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await f();
    } on AddressVerificationException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _load() => _guard(() async {
        try {
          final info = await _av.addressInfo();
          final status = await TrueFaceAddressVerification.status();
          if (!mounted) return;
          setState(() {
            _info = info;
            _windowDays = info.windowDays ?? _windowDays;
            if (status.state == AddressSamplingState.sampling) {
              _step = _Step.done;
            } else if (info.status != null && info.status != 'requires_input') {
              _step = _Step.done;
            } else {
              _step = info.needsAddressText ? _Step.enterAddress : _Step.confirmAddress;
            }
          });
        } on AddressVerificationException catch (e) {
          if (mounted) {
            setState(() {
              _step = _Step.error;
              _error = e.message;
            });
          }
        }
      });

  Future<void> _submitAddress() => _guard(() async {
        final text = _addressCtrl.text.trim();
        if (text.length < 5) throw AddressVerificationException('invalid', 'Enter your full home address.');
        final info = await _av.submitAddress(text);
        setState(() {
          _info = info;
          _step = _Step.confirmAddress;
        });
      });

  Future<void> _requestPermission() => _guard(() async {
        final level = await TrueFaceAddressVerification.requestPermission();
        setState(() {
          _level = level;
          if (level != LocationPermissionLevel.denied) _step = _Step.pin;
        });
        if (level == LocationPermissionLevel.denied) {
          throw AddressVerificationException('permission_denied', 'Location access is needed to verify your address.');
        }
      });

  Future<void> _captureAndStart() => _guard(() async {
        setState(() => _step = _Step.starting);
        try {
          await _av.capturePin();
          final status = await _av.start(consent: _consent);
          if (!mounted) return;
          setState(() => _step = _Step.done);
          widget.onStarted(status);
        } catch (_) {
          if (mounted) setState(() => _step = _Step.pin);
          rethrow;
        }
      });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Verify your address'),
        leading: widget.onCancel == null ? null : CloseButton(onPressed: widget.onCancel),
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: SingleChildScrollView(child: _body(theme))),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
                ),
              ..._actions(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(ThemeData theme) {
    final h = theme.textTheme.titleLarge;
    final p = theme.textTheme.bodyMedium;
    switch (_step) {
      case _Step.loading:
      case _Step.starting:
        return Padding(
          padding: const EdgeInsets.only(top: 80),
          child: Column(children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(_step == _Step.starting ? 'Getting your location…' : 'Loading…', style: p),
          ]),
        );
      case _Step.enterAddress:
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Where do you live?', style: h),
          const SizedBox(height: 8),
          Text('Enter your full home address, including street, area and city.', style: p),
          const SizedBox(height: 16),
          TextField(
            controller: _addressCtrl,
            minLines: 2,
            maxLines: 4,
            maxLength: 500,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              hintText: 'e.g. 12 Admiralty Way, Lekki Phase 1, Lagos',
            ),
          ),
        ]);
      case _Step.confirmAddress:
        final info = _info;
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Is this your home address?', style: h),
          const SizedBox(height: 16),
          Card(
            child: ListTile(
              leading: const Icon(Icons.home_outlined),
              title: Text(info?.addressText ?? '—'),
              subtitle: info?.formattedAddress != null && info!.formattedAddress != info.addressText
                  ? Text('Found as: ${info.formattedAddress}')
                  : null,
            ),
          ),
          if (info?.needsAddressText == false && info?.formattedAddress == null && info?.addressText != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('We could not find this address on the map; it will be checked manually.', style: p),
            ),
        ]);
      case _Step.disclosure:
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Location use', style: h),
          const SizedBox(height: 12),
          Text(
            '${widget.appName} collects your device location in the background, even when the app is closed '
            'or not in use, to confirm that you live at the address you provided.',
            style: p?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 12),
          _bullet(p, 'Your location is checked about once an hour, mostly overnight, for up to $_windowDays days.'),
          _bullet(p, 'It is used only to verify your address, and stops automatically when the check is done.'),
          _bullet(p, 'Raw location data is deleted after the check.'),
          _bullet(p, 'You can stop at any time by turning off location access for this app in Settings.'),
          const SizedBox(height: 12),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: _consent,
            onChanged: (v) => setState(() => _consent = v ?? false),
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text('I agree to background location collection for address verification.'),
          ),
        ]);
      case _Step.permission:
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Allow location access', style: h),
          const SizedBox(height: 12),
          Text(
            Theme.of(context).platform == TargetPlatform.iOS
                ? 'Choose "Allow While Using App", then "Change to Always Allow" when asked.'
                : 'Allow location, then choose "Allow all the time" on the next screen.',
            style: p,
          ),
          if (_level == LocationPermissionLevel.whenInUse)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                'Without "always" access we can only check occasionally, and verification may not complete.',
                style: p?.copyWith(color: theme.colorScheme.error),
              ),
            ),
        ]);
      case _Step.pin:
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Are you at home right now?', style: h),
          const SizedBox(height: 12),
          Text(
            'We will mark your current location as home. Do this only while you are at the address above.',
            style: p,
          ),
          if (_level == LocationPermissionLevel.whenInUse)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text('Background access is off: verification may take longer or not complete.', style: p),
            ),
        ]);
      case _Step.done:
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.check_circle_outline, size: 56, color: theme.colorScheme.primary),
          const SizedBox(height: 12),
          Text('You are all set', style: h),
          const SizedBox(height: 8),
          Text(
            'Keep location on and use your phone as usual. Verification completes automatically within '
            '$_windowDays days; you do not need to open the app.',
            style: p,
          ),
        ]);
      case _Step.error:
        return Padding(
          padding: const EdgeInsets.only(top: 40),
          child: Text('Address verification is unavailable.', style: h),
        );
    }
  }

  Widget _bullet(TextStyle? p, String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('•  ', style: p),
          Expanded(child: Text(text, style: p)),
        ]),
      );

  List<Widget> _actions() {
    Widget primary(String label, VoidCallback? onPressed) =>
        FilledButton(onPressed: _busy ? null : onPressed, child: Text(label));
    switch (_step) {
      case _Step.enterAddress:
        return [primary('Continue', _submitAddress)];
      case _Step.confirmAddress:
        return [
          primary('Yes, this is my home', () => setState(() => _step = _Step.disclosure)),
          if (_info?.addressText != null && _addressCtrl.text.isNotEmpty)
            TextButton(onPressed: () => setState(() => _step = _Step.enterAddress), child: const Text('Edit address')),
        ];
      case _Step.disclosure:
        return [
          primary('Continue', _consent ? () => setState(() => _step = _Step.permission) : null),
          if (widget.onCancel != null) TextButton(onPressed: widget.onCancel, child: const Text('Not now')),
        ];
      case _Step.permission:
        return [primary('Allow location', _requestPermission)];
      case _Step.pin:
        return [primary("I'm at home — set location", _captureAndStart)];
      case _Step.error:
        return [primary('Retry', _load)];
      case _Step.done:
        return [if (widget.onCancel != null) primary('Done', widget.onCancel)];
      case _Step.loading:
      case _Step.starting:
        return const [];
    }
  }
}
