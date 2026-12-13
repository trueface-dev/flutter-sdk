import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import '../document/identity_api.dart';
import 'address_config.dart';

/// Address verification by background location sampling.
///
/// Flow (see `AddressVerificationFlow` for a ready-made UI):
///  1. [addressInfo] → if `needsAddressText`, collect it and [submitAddress].
///  2. Show a prominent disclosure, then [requestPermission] (foreground,
///     then background).
///  3. While the user is at home, [capturePin].
///  4. [start] with explicit consent. From here the native layer samples
///     location periodically in the background (Android: WorkManager +
///     geofence; iOS: background refresh, visits, significant changes and a
///     region around the pin) and uploads with a scoped sampling token,
///     even after the app is closed. It stops by itself when the server
///     decides the check or the window ends.
class TrueFaceAddressVerification {
  TrueFaceAddressVerification(this.config, {IdentitySessionApi? api})
      : _api = api ??
            IdentitySessionApi(
              backendBaseUrl: config.backendBaseUrl,
              publicKey: config.publicKey,
              sessionId: config.sessionId,
              clientSecret: config.clientSecret,
            );

  static const MethodChannel _channel = MethodChannel('trueface_liveness');

  final AddressVerificationConfig config;
  final IdentitySessionApi _api;
  AddressPin? _pin;

  /// The pin captured by [capturePin], if any.
  AddressPin? get pin => _pin;

  /// Whether the user must type the address, and how it was geocoded.
  Future<AddressInfo> addressInfo() => _wrapApi(() async => AddressInfo.fromJson(await _api.addressState()));

  /// Submits a typed address. Returns the server's view of it (formatted
  /// address to show the user for confirmation).
  Future<AddressInfo> submitAddress(String text) => _wrapApi(() async {
        final j = await _api.submitAddress(text.trim(), country: config.country);
        return AddressInfo(
          needsAddressText: false,
          addressText: j['addressText'] as String?,
          formattedAddress: j['formattedAddress'] as String?,
        );
      });

  /// Current permission without prompting.
  static Future<LocationPermissionLevel> permissionStatus() async =>
      LocationPermissionLevel.parse(await _invoke<String>('address.permissionStatus'));

  /// Asks for foreground location, then (if [background]) for background
  /// access. Show your disclosure *before* calling this: Google Play requires
  /// it for background location. On Android 11+ the background step opens
  /// the system settings page ("Allow all the time").
  static Future<LocationPermissionLevel> requestPermission({bool background = true}) async {
    var level = LocationPermissionLevel.parse(await _invoke<String>('address.requestPermission', {'background': false}));
    if (level == LocationPermissionLevel.denied || !background || level == LocationPermissionLevel.always) {
      return level;
    }
    level = LocationPermissionLevel.parse(await _invoke<String>('address.requestPermission', {'background': true}));
    return level;
  }

  /// Takes one high-accuracy fix. Waits up to [timeout] for an accuracy of
  /// [desiredAccuracyMeters], returning the best fix seen.
  Future<AddressPin> capturePin({
    Duration timeout = const Duration(seconds: 30),
    double desiredAccuracyMeters = 50,
  }) async {
    final m = await _invoke<Map<Object?, Object?>>('address.capturePin', {
      'timeoutMs': timeout.inMilliseconds,
      'desiredAccuracyM': desiredAccuracyMeters,
    });
    if (m == null) throw AddressVerificationException('location_unavailable', 'Could not get your location.');
    return _pin = AddressPin.fromMap(m);
  }

  /// Opens the sampling window on the server and schedules background
  /// sampling on this device. [consent] must reflect an explicit user action.
  Future<AddressSamplingStatus> start({required bool consent}) async {
    if (!consent) {
      throw AddressVerificationException('consent_required', 'The user must agree to background location collection.');
    }
    final pin = _pin;
    if (pin == null) throw AddressVerificationException('pin_required', 'Call capturePin() first, at home.');
    final level = await permissionStatus();
    if (level == LocationPermissionLevel.denied) {
      throw AddressVerificationException('permission_denied', 'Location permission is required.');
    }

    final res = await _wrapApi(() => _api.startAddress(
          pin: pin.toJson(),
          permissionLevel: level.wireName,
          platform: Platform.isIOS ? 'ios' : 'android',
          deviceTzOffsetMin: DateTime.now().timeZoneOffset.inMinutes,
        ));
    final schedule = (res['schedule'] as Map).cast<String, dynamic>();
    final geofence = (res['geofence'] as Map).cast<String, dynamic>();
    await _invoke<void>('address.start', {
      'baseUrl': config.backendBaseUrl.replaceAll(RegExp(r'/$'), ''),
      'token': res['samplingToken'],
      'windowEndsAtMs': DateTime.parse(res['windowEndsAt'] as String).millisecondsSinceEpoch,
      'tokenExpiresAtMs': DateTime.parse(res['tokenExpiresAt'] as String).millisecondsSinceEpoch,
      'intervalMinutes': schedule['intervalMinutes'],
      'geofenceLat': geofence['lat'],
      'geofenceLng': geofence['lng'],
      'geofenceRadiusM': geofence['radiusM'],
    });
    return status();
  }

  /// Local sampling status (works without network).
  static Future<AddressSamplingStatus> status() async =>
      AddressSamplingStatus.fromMap(await _invoke<Map<Object?, Object?>>('address.status') ?? const {});

  /// Stops sampling on this device, tells the server, and wipes stored state.
  static Future<void> stop() => _invoke<void>('address.stop');

  static Future<T?> _invoke<T>(String method, [Map<String, dynamic>? args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on PlatformException catch (e) {
      throw AddressVerificationException(e.code, e.message ?? e.code);
    } on MissingPluginException {
      throw AddressVerificationException('platform_error', 'Address verification is not supported on this platform.');
    }
  }

  Future<T> _wrapApi<T>(Future<T> Function() f) async {
    try {
      return await f();
    } on IdentityApiException catch (e) {
      throw AddressVerificationException('api_error', e.message);
    }
  }

  void close() => _api.close();
}
