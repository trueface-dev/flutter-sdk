/// A Flutter plugin for camera-based liveness detection with active
/// challenges and passive anti-spoofing. Returns the captured face image on
/// success.
library;

export 'src/liveness_camera_view.dart'
    show LivenessCameraView, LivenessController;
export 'src/liveness_challenge.dart';
export 'src/liveness_colors.dart';
export 'src/liveness_config.dart';
export 'src/liveness_event.dart';
export 'src/liveness_result.dart';

// Document identity verification (identity sessions).
export 'src/document/document_capture_view.dart' show DocumentCaptureView;
export 'src/document/document_config.dart';
export 'src/document/identity_api.dart' show IdentityApiException;

// Address verification (background location sampling, identity sessions).
export 'src/address/address_config.dart';
export 'src/address/address_verification.dart' show TrueFaceAddressVerification;
export 'src/address/address_verification_flow.dart' show AddressVerificationFlow;
