import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:trueface_liveness/src/document/identity_api.dart';

/// Exercises the client against a local HTTP server that mimics the API's
/// SDK-facing identity session endpoints and a presigned S3 PUT.
void main() {
  late HttpServer server;
  late List<HttpRequest> seen;
  late Map<String, dynamic Function(HttpRequest req, String body)> routes;
  final bodies = <String, String>{};
  var putFailuresLeft = 0;

  setUp(() async {
    seen = [];
    bodies.clear();
    putFailuresLeft = 0;
    routes = {};
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final body = await utf8.decoder.bind(req).join();
      seen.add(req);
      bodies['${req.method} ${req.uri.path}'] = body;
      if (req.method == 'PUT' && req.uri.path == '/bucket/front') {
        if (putFailuresLeft-- > 0) {
          req.response.statusCode = 503;
        }
        await req.response.close();
        return;
      }
      final handler = routes['${req.method} ${req.uri.path}'];
      if (handler == null) {
        req.response.statusCode = 404;
        await req.response.close();
        return;
      }
      final out = handler(req, body);
      if (out is int) {
        req.response.statusCode = out;
        req.response.write(jsonEncode({'message': out == 403 ? 'Invalid capture nonce' : {'code': 'x', 'message': 'bad'}}));
      } else {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(out));
      }
      await req.response.close();
    });
  });

  tearDown(() => server.close(force: true));

  IdentitySessionApi api() => IdentitySessionApi(
        backendBaseUrl: 'http://127.0.0.1:${server.port}/',
        publicKey: 'pk_test_1',
        sessionId: 'sess1',
        clientSecret: 'is_secret',
      );

  test('upload-urls sends credentials and parses targets', () async {
    routes['POST /v1/identity-sessions/sess1/document/upload-urls'] = (req, body) => {
          'captureNonce': 'nonce1',
          'front': {'key': 'k/front', 'url': 'http://127.0.0.1:${server.port}/bucket/front', 'contentType': 'image/jpeg'},
          'back': null,
        };
    final urls = await api().uploadUrls(back: false);
    expect(urls.captureNonce, 'nonce1');
    expect(urls.front.contentType, 'image/jpeg');
    expect(urls.back, isNull);
    final req = seen.single;
    expect(req.headers.value('x-public-key'), 'pk_test_1');
    expect(req.headers.value('x-client-secret'), 'is_secret');
    expect(jsonDecode(bodies['POST /v1/identity-sessions/sess1/document/upload-urls']!), {'back': false});
  });

  test('submit always declares a camera capture', () async {
    routes['POST /v1/identity-sessions/sess1/document/submit'] = (req, body) => {'id': 'sess1', 'status': 'processing'};
    await api().submit(captureNonce: 'n', back: true, consent: true);
    expect(jsonDecode(bodies['POST /v1/identity-sessions/sess1/document/submit']!), {
      'captureNonce': 'n',
      'captureSource': 'sdk_camera',
      'back': true,
      'consent': true,
    });
  });

  test('API errors surface the server message', () async {
    routes['POST /v1/identity-sessions/sess1/document/submit'] = (req, body) => 403;
    await expectLater(
      api().submit(captureNonce: 'n', back: false),
      throwsA(isA<IdentityApiException>()
          .having((e) => e.statusCode, 'status', 403)
          .having((e) => e.message, 'message', 'Invalid capture nonce')),
    );
  });

  test('quality check: pass, retake hints, and advisory fallback', () async {
    routes['POST /v1/identity-sessions/sess1/document/quality-check'] =
        (req, body) => {'passed': false, 'hints': ['retake_glare']};
    var (passed, hints) = await api().qualityCheck('front');
    expect(passed, isFalse);
    expect(hints, ['retake_glare']);

    routes['POST /v1/identity-sessions/sess1/document/quality-check'] = (req, body) => 422;
    (passed, hints) = await api().qualityCheck('front');
    expect(passed, isFalse);
    expect(hints, ['retake_document_not_found']);

    // Service down: never block the user on an advisory check.
    routes['POST /v1/identity-sessions/sess1/document/quality-check'] = (req, body) => 503;
    (passed, hints) = await api().qualityCheck('front');
    expect(passed, isTrue);
    expect(hints, isEmpty);
  });

  test('presigned PUT retries transient failures with the signed content type', () async {
    putFailuresLeft = 2;
    final target = PresignedUpload('k', 'http://127.0.0.1:${server.port}/bucket/front', 'image/jpeg');
    await api().put(target, Uint8List.fromList([1, 2, 3]));
    final puts = seen.where((r) => r.method == 'PUT').toList();
    expect(puts.length, 3);
    expect(puts.last.headers.contentType?.mimeType, 'image/jpeg');
  });

  test('network failure maps to a friendly error', () async {
    final dead = IdentitySessionApi(
      backendBaseUrl: 'http://127.0.0.1:1',
      publicKey: 'pk',
      sessionId: 's',
      clientSecret: 'c',
    );
    await expectLater(dead.status(), throwsA(isA<IdentityApiException>().having((e) => e.statusCode, 'status', 0)));
  });
}
