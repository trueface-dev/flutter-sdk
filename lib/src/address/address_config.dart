/// Models for address verification by background location sampling.
library;

/// Credentials for one identity session's address check. Same values the
/// document flow uses: backend URL, publishable key, session id and client
/// secret from your server's `POST /v1/identity-sessions` response.
class AddressVerificationConfig {
  const AddressVerificationConfig({
    required this.backendBaseUrl,
    required this.publicKey,
    required this.sessionId,
    required this.clientSecret,
    this.country,
  });

  final String backendBaseUrl;
  final String publicKey;
  final String sessionId;
  final String clientSecret;

  /// ISO 3166-1 alpha-2 country used to bias geocoding of a typed address.
  final String? country;
}

/// Location permission the user granted.
enum LocationPermissionLevel {
  /// No location access (or restricted by policy).
  denied,

  /// Foreground only. Background sampling is very sparse with this level.
  whenInUse,

  /// Background access: required for reliable multi-day sampling.
  always;

  static LocationPermissionLevel parse(Object? v) => switch (v) {
        'always' => LocationPermissionLevel.always,
        'whenInUse' => LocationPermissionLevel.whenInUse,
        _ => LocationPermissionLevel.denied,
      };

  /// The value the backend expects (`always` | `whenInUse`).
  String get wireName => this == always ? 'always' : 'whenInUse';
}

/// State of background sampling on this device.
enum AddressSamplingState {
  /// Nothing scheduled on this device.
  idle,

  /// Sampling is scheduled and uploads are flowing.
  sampling,

  /// The server decided the check, or the window ended; sampling stopped.
  completed,

  /// Stopped locally (by [TrueFaceAddressVerification.stop] or a revoked permission).
  stopped;

  static AddressSamplingState parse(Object? v) => switch (v) {
        'sampling' => AddressSamplingState.sampling,
        'completed' => AddressSamplingState.completed,
        'stopped' => AddressSamplingState.stopped,
        _ => AddressSamplingState.idle,
      };
}

/// One high-accuracy fix taken while the user says they are at home.
class AddressPin {
  const AddressPin({
    required this.latitude,
    required this.longitude,
    required this.accuracyMeters,
    required this.isMock,
    required this.capturedAt,
  });

  factory AddressPin.fromMap(Map<Object?, Object?> m) => AddressPin(
        latitude: (m['lat'] as num).toDouble(),
        longitude: (m['lng'] as num).toDouble(),
        accuracyMeters: (m['accuracyM'] as num).toDouble(),
        isMock: m['mock'] == true,
        capturedAt: DateTime.fromMillisecondsSinceEpoch((m['capturedAtMs'] as num).toInt(), isUtc: true),
      );

  final double latitude;
  final double longitude;
  final double accuracyMeters;

  /// The OS flagged this fix as coming from a mock / simulated provider.
  final bool isMock;
  final DateTime capturedAt;

  Map<String, dynamic> toJson() => {
        'lat': latitude,
        'lng': longitude,
        'accuracyM': accuracyMeters,
        'mock': isMock,
        'capturedAt': capturedAt.toUtc().toIso8601String(),
      };
}

/// What the backend knows about the claimed address.
class AddressInfo {
  const AddressInfo({
    required this.needsAddressText,
    this.addressText,
    this.formattedAddress,
    this.status,
    this.windowEndsAt,
    this.windowDays,
  });

  factory AddressInfo.fromJson(Map<String, dynamic> j) => AddressInfo(
        needsAddressText: j['needsAddressText'] == true,
        addressText: j['addressText'] as String?,
        formattedAddress: j['formattedAddress'] as String?,
        status: j['status'] as String?,
        windowEndsAt: j['windowEndsAt'] == null ? null : DateTime.parse(j['windowEndsAt'] as String),
        windowDays: (j['windowDays'] as num?)?.toInt(),
      );

  /// The merchant sent no address: ask the user to type it.
  final bool needsAddressText;
  final String? addressText;

  /// How the geocoder understood the address, for the user to confirm.
  final String? formattedAddress;
  final String? status;
  final DateTime? windowEndsAt;

  /// Length of the sampling window the merchant configured.
  final int? windowDays;
}

/// Local sampling status reported by the native layer.
class AddressSamplingStatus {
  const AddressSamplingStatus({
    required this.state,
    this.windowEndsAt,
    this.pendingSamples = 0,
    this.lastUploadAt,
    this.intervalMinutes,
  });

  factory AddressSamplingStatus.fromMap(Map<Object?, Object?> m) => AddressSamplingStatus(
        state: AddressSamplingState.parse(m['state']),
        windowEndsAt: _ms(m['windowEndsAtMs']),
        pendingSamples: (m['pending'] as num?)?.toInt() ?? 0,
        lastUploadAt: _ms(m['lastUploadAtMs']),
        intervalMinutes: (m['intervalMinutes'] as num?)?.toInt(),
      );

  static DateTime? _ms(Object? v) =>
      v is num && v > 0 ? DateTime.fromMillisecondsSinceEpoch(v.toInt(), isUtc: true) : null;

  final AddressSamplingState state;
  final DateTime? windowEndsAt;

  /// Samples queued on the device, not yet uploaded.
  final int pendingSamples;
  final DateTime? lastUploadAt;
  final int? intervalMinutes;

  @override
  String toString() =>
      'AddressSamplingStatus($state, pending: $pendingSamples, windowEndsAt: $windowEndsAt, lastUploadAt: $lastUploadAt)';
}

/// A failure in the address flow (permission, location fix or API).
class AddressVerificationException implements Exception {
  AddressVerificationException(this.code, this.message);

  /// `permission_denied`, `location_unavailable`, `consent_required`,
  /// `pin_required`, `api_error`, `platform_error`.
  final String code;
  final String message;

  @override
  String toString() => 'AddressVerificationException($code): $message';
}
