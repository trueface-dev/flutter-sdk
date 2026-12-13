import '../liveness_colors.dart';

/// The ID document being captured. `auto` lets the server detect it.
enum IdentityDocumentType {
  auto,
  passport,
  ninSlip,
  driversLicense;

  String get label => switch (this) {
        IdentityDocumentType.auto => 'ID document',
        IdentityDocumentType.passport => 'passport photo page',
        IdentityDocumentType.ninSlip => 'NIN slip',
        IdentityDocumentType.driversLicense => "driver's licence",
      };
}

/// Configuration for [DocumentCaptureView]: the identity session your server
/// created with `POST /v1/identity-sessions` (secret key). Pass only the
/// session id, its clientSecret and your publishable key to the app.
class DocumentCaptureConfig {
  const DocumentCaptureConfig({
    required this.publicKey,
    required this.sessionId,
    required this.clientSecret,
    this.backendBaseUrl = 'https://api.trueface.dev',
    this.documentType = IdentityDocumentType.auto,
    this.captureBack,
    this.consent = false,
    this.waitForResult = true,
    this.colors = const TrueFaceColors(),
  });

  final String publicKey;
  final String sessionId;

  /// The identity session's clientSecret (`is_...`).
  final String clientSecret;
  final String backendBaseUrl;
  final IdentityDocumentType documentType;

  /// Capture the back too. Defaults to true for driver's licences.
  final bool? captureBack;

  /// The end user agreed to identity verification (required in live mode
  /// unless your server already sent `consent: true`).
  final bool consent;

  /// Poll until the document is decided before returning (default true).
  final bool waitForResult;
  final TrueFaceColors colors;

  bool get shouldCaptureBack => captureBack ?? documentType == IdentityDocumentType.driversLicense;
}

/// Outcome of the document step.
class DocumentCaptureResult {
  const DocumentCaptureResult({
    required this.submitted,
    this.sessionStatus,
    this.documentStatus,
    this.retakeHints = const [],
    this.error,
  });

  /// The document reached the server and was submitted for analysis.
  final bool submitted;

  /// Session status at return time (e.g. `processing`).
  final String? sessionStatus;

  /// Document status: `approved`, `rejected`, `manual_review`, `failed`, or
  /// `processing` if it was still running when polling stopped.
  final String? documentStatus;
  final List<String> retakeHints;

  /// Set when the step failed or was cancelled before submitting.
  final String? error;

  /// The browser/app result is informational. The **session decision** comes
  /// from the `identity_session.completed` webhook or
  /// `GET /v1/identity-sessions/:id` on your server.
  bool get documentAccepted => documentStatus == 'approved' || documentStatus == 'manual_review';
}
