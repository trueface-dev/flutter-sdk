import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// A failed call to the identity session API.
class IdentityApiException implements Exception {
  IdentityApiException(this.statusCode, this.message);

  /// HTTP status, or 0 for network failures.
  final int statusCode;
  final String message;

  @override
  String toString() => 'IdentityApiException($statusCode): $message';
}

/// Presigned upload target returned by `document/upload-urls`.
class PresignedUpload {
  PresignedUpload(this.key, this.url, this.contentType);

  factory PresignedUpload.fromJson(Map<String, dynamic> j) =>
      PresignedUpload(j['key'] as String, j['url'] as String, j['contentType'] as String);

  final String key;
  final String url;
  final String contentType;
}

class DocumentUploadUrls {
  DocumentUploadUrls(this.captureNonce, this.front, this.back);

  final String captureNonce;
  final PresignedUpload front;
  final PresignedUpload? back;
}

/// Thin client for the SDK-facing identity session endpoints (publishable
/// key + session clientSecret). Uses `dart:io`, so no extra dependency.
class IdentitySessionApi {
  IdentitySessionApi({
    required String backendBaseUrl,
    required this.publicKey,
    required this.sessionId,
    required this.clientSecret,
    HttpClient? client,
  })  : baseUrl = backendBaseUrl.replaceAll(RegExp(r'/$'), ''),
        _client = client ?? (HttpClient()..connectionTimeout = const Duration(seconds: 15));

  final String baseUrl;
  final String publicKey;
  final String sessionId;
  final String clientSecret;
  final HttpClient _client;

  Uri _uri(String path) => Uri.parse('$baseUrl/v1/identity-sessions/$sessionId/$path');

  Future<Map<String, dynamic>> _call(String method, String path, [Map<String, dynamic>? body]) async {
    try {
      final req = await _client.openUrl(method, _uri(path));
      req.headers
        ..set('content-type', 'application/json')
        ..set('x-public-key', publicKey)
        ..set('x-client-secret', clientSecret);
      if (body != null) req.add(utf8.encode(jsonEncode(body)));
      final res = await req.close().timeout(const Duration(seconds: 30));
      final text = await res.transform(utf8.decoder).join();
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw IdentityApiException(res.statusCode, _errorMessage(text, res.statusCode));
      }
      return text.isEmpty ? <String, dynamic>{} : (jsonDecode(text) as Map).cast<String, dynamic>();
    } on IdentityApiException {
      rethrow;
    } on TimeoutException {
      throw IdentityApiException(0, 'The request timed out. Check your connection.');
    } on SocketException {
      throw IdentityApiException(0, 'No connection. Check your internet and try again.');
    }
  }

  static String _errorMessage(String body, int status) {
    try {
      final j = jsonDecode(body);
      var m = j is Map ? j['message'] : null;
      if (m is Map) m = m['message'];
      if (m is List) return m.join(', ');
      if (m != null) return m.toString();
    } catch (_) {
      // non-JSON body
    }
    return 'Request failed ($status)';
  }

  Future<DocumentUploadUrls> uploadUrls({required bool back}) async {
    final j = await _call('POST', 'document/upload-urls', {'back': back});
    return DocumentUploadUrls(
      j['captureNonce'] as String,
      PresignedUpload.fromJson((j['front'] as Map).cast()),
      j['back'] == null ? null : PresignedUpload.fromJson((j['back'] as Map).cast()),
    );
  }

  /// Returns `(passed, hints)`. The pre-check is advisory: if the service is
  /// unavailable it reports a pass so the user is not blocked.
  Future<(bool, List<String>)> qualityCheck(String side) async {
    try {
      final j = await _call('POST', 'document/quality-check', {'side': side});
      return (j['passed'] == true, List<String>.from((j['hints'] as List?) ?? const []));
    } on IdentityApiException catch (e) {
      if (e.statusCode == 422) return (false, const ['retake_document_not_found']);
      return (true, const <String>[]);
    }
  }

  Future<Map<String, dynamic>> submit({
    required String captureNonce,
    required bool back,
    bool? consent,
  }) =>
      _call('POST', 'document/submit', {
        'captureNonce': captureNonce,
        'captureSource': 'sdk_camera',
        'back': back,
        if (consent == true) 'consent': true,
      });

  Future<Map<String, dynamic>> status() => _call('GET', 'status');

  // --- address check (background location) -----------------------------------

  /// `{needsAddressText, addressText, formattedAddress, status, windowEndsAt}`.
  Future<Map<String, dynamic>> addressState() => _call('GET', 'address');

  /// Submits the address the user typed (only when the merchant sent none).
  Future<Map<String, dynamic>> submitAddress(String text, {String? country}) =>
      _call('POST', 'address/submit', {
        'addressText': text,
        'addressCountry': ?country,
      });

  /// Records the at-home pin and consent; returns the sampling token and schedule.
  Future<Map<String, dynamic>> startAddress({
    required Map<String, dynamic> pin,
    required String permissionLevel,
    required String platform,
    required int deviceTzOffsetMin,
  }) =>
      _call('POST', 'address/start', {
        'pin': pin,
        'permissionLevel': permissionLevel,
        'platform': platform,
        'deviceTzOffsetMin': deviceTzOffsetMin,
        'consent': true,
      });

  /// PUTs bytes to a presigned URL, retrying transient failures.
  Future<void> put(PresignedUpload target, Uint8List bytes) async {
    for (var attempt = 1; ; attempt++) {
      try {
        final req = await _client.putUrl(Uri.parse(target.url));
        req.headers.set('content-type', target.contentType);
        req.contentLength = bytes.length;
        req.add(bytes);
        final res = await req.close().timeout(const Duration(seconds: 60));
        await res.drain<void>();
        if (res.statusCode >= 200 && res.statusCode < 300) return;
        if (res.statusCode < 500 || attempt >= 3) {
          throw IdentityApiException(res.statusCode, 'Upload failed (${res.statusCode})');
        }
      } on SocketException {
        if (attempt >= 3) throw IdentityApiException(0, 'Upload failed. Check your connection.');
      } on TimeoutException {
        if (attempt >= 3) throw IdentityApiException(0, 'Upload timed out.');
      }
      await Future<void>.delayed(Duration(milliseconds: 800 * attempt));
    }
  }

  void close() => _client.close(force: true);
}
