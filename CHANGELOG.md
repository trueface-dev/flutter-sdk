## 0.5.0

* **New challenges**: `lookUp`, `lookDown` and `moveCloser`. Hosted sessions use them only if "More challenges" is on in the app's dashboard settings, or `allowedChallenges` names them. Local sessions use them only if you add them to `challengePool`.
* **Breaking**: `LivenessChallenge` has three new values. If your code has a `switch` over it without a default, add `lookUp`, `lookDown` and `moveCloser`.
* **Whole session recorded**: the video no longer stops at 20 seconds, so slower users' last challenges are in it. The limit now follows the number of challenges and `challengeTimeout` (60 seconds to 3 minutes). Most recordings stay the same length.
* **Challenges always come from the backend** (hosted mode): iOS now waits for the issued challenges instead of starting with its own, and keeps them after a restart. Both platforms try a second time if the first request fails.
* **Drop-off reporting** (hosted mode): the SDK reports how far each session got and why it ended, so the dashboard can show where users leave.
* **Android**: fixed a crash at launch in release builds that use Android Gradle Plugin 9.
* Upgraded underlying native SDKs to `dev.trueface:trueface-liveness:0.3.5` on Android and `0.3.5` on iOS (`ios-artifact`).

## 0.4.3

* **Selfie while processing** (hosted mode): the first `LivenessUploadingEvent` now carries the captured selfie as JPEG bytes (`image`). Show it instead of the camera while the upload and verification run; keep the first non-null value. Front-camera frames are mirrored on iOS (like the preview) but not on Android.
* **Android**: the camera now stops once capture finishes, instead of showing a live preview during upload and verification (iOS already did this).

## 0.4.2
* **Debugging**: each verification now records the SDK that completed it (`sdkVersion`, e.g. `flutter/0.4.2 android/0.3.4`), shown on the dashboard.
* Upgraded underlying native SDKs to `dev.trueface:trueface-liveness:0.3.4` on Android and `0.3.4` on iOS (`ios-artifact`).

## 0.4.1

* **Wait for the liveness result** (opt-in): new `LivenessConfig.waitForResult` and `waitTimeout` (default 30 s).
  * In hosted mode the session stays open on "Verifying..." until the backend decides. `LivenessResult.verificationStatus` then carries `approved`, `rejected` or `failed`, so your backend needs one confirming `GET /v1/verifications/:id` instead of a long poll.
  * On timeout the status is still `processing`. `LivenessVerifyingEvent` is emitted while waiting.
  * Always confirm the verdict server-side with your secret key; the client result is informational.
* **Prompts**: on-screen text no longer describes which anti-spoofing checks run.
* **Docs**: `recordVideo` is documented as on-device only. Video is always recorded when a backend is configured.
* Upgraded underlying native SDKs to `dev.trueface:trueface-liveness:0.3.3` on Android and `0.3.3` on iOS (`ios-artifact`).
* **iOS: Swift Package Manager only.** The native binary now comes only from `ios-artifact` through `Package.swift`. The plugin no longer bundles a copy of the XCFramework. Apps that still use CocoaPods for this plugin get an error during `pod install` asking them to enable Swift Package Manager.

## 0.4.0

* **Document verification**: new `DocumentCaptureView` for identity sessions (passport, NIN slip, driver's licence).
  * Rear-camera capture inside a card frame, photo review and retake, and a server quality gate with specific retake advice.
  * Uploads to presigned URLs and submits as an SDK camera capture, then waits for the document result.
  * Adds a dependency on `camera`. Liveness is unchanged.
* **Address verification** (background location): `TrueFaceAddressVerification` and a ready-made `AddressVerificationFlow`.
  * The user confirms or types their address, accepts a background-location disclosure, and drops a pin at home.
  * The device then samples location periodically for the merchant's window (default 5 days) and uploads with a scoped sampling token, even when the app is closed. It stops when the server decides.
  * Android: WorkManager (interval ≥ 15 min) plus a geofence around the pin. Adds `play-services-location` and `androidx.work`. The app must declare `ACCESS_BACKGROUND_LOCATION` itself.
  * iOS: BGAppRefreshTask (best effort), visits, significant location changes and a region around the pin. No `location` background mode. The app must call `TrueFaceAddressBackground.register()` and add the Info.plist keys.
* **Liveness upload reliability**:
  * Upgraded underlying native SDKs to `dev.trueface:trueface-liveness:0.3.2` on Android and `0.3.2` on iOS (`ios-artifact`).
  * Hardened Android and iOS video finalization and cleanup before uploading.


## 0.3.2

* **Face Luminance Sampling & Threshold**:
  * Implemented rotation-invariant $16 \times 16$ normalized grid sampling to measure luminance directly across the detected face bounding box on Android.
  * Raised minimum face luminance threshold to `85.0` to reliably detect dim/low-light environments matching iOS behavior.
  * Paused challenge progression and excluded candidate selfie frame storage while lighting is insufficient, preventing dark/noisy captures from triggering spoof rejections.

## 0.3.1

* **Attentive & Centered Selfie Selection**:
  * Added face centering constraints ($\le 18\%$ horizontal, $\le 20\%$ vertical offset from frame center) with centering score bonus.
  * Heavily prioritized direct frontal camera gaze 
* **Aspect Ratio Preservation**:
  * Fixed iOS `AVAssetWriter` video encoder dimensions to dynamically downscale maintaining the exact $9:16$ portrait camera aspect ratio, preventing squished/stretched video uploads.
  * Synchronized `AVCaptureVideoPreviewLayer` bounds with Flutter platform view layout in `CameraPreviewView.layoutSubviews()`.
  * Preserved full-frame upright selfie image without head clipping.
* **Lighting & Warmup Gating**:
  * Added camera warmup threshold ($\ge 8$ frames) to prevent premature `"Too dark"` prompts while camera hardware auto-exposure stabilizes.
  * Fixed ambient luma fallback and ensured direct environmental hint dispatching on Android and iOS platform views.
* **Life-Cycle & Event Coverage**:
  * Added `LivenessInstructionEvent` for real-time instruction display (e.g. during spectral color flash analysis).
  * Expanded `LivenessFailureReason` and `VerificationStatus` enums with human-readable descriptions and full wire parsing.
  * Prevented general framing events (`FaceDetectedEvent`, `FaceLostEvent`) from overwriting active challenge instructions in the UI.

## 0.3.0
* **Open Mouth Challenge Implementation**: Enabled ML Kit contour and landmark detection (`CONTOUR_MODE_ALL` and inner/outer lip ratio analysis) to accurately detect and satisfy the `openMouth` challenge on Android and iOS.
* **Native SDK Upgrades**: Upgraded underlying native dependencies to `dev.trueface:trueface-liveness:0.3.1` on Android and `0.3.1` on iOS.

* **Dynamic Luminance & Gating Checks**: Integrated dynamic camera frame luminance (luma) calculation to detect low-light/dark room environments as well as excessive glare/overexposure, preventing challenges from running until lighting conditions are optimal.
* **Native SDK Upgrades**: Upgraded underlying native dependencies to `dev.trueface:trueface-liveness:0.3.0` on Android and `v0.3.0` on iOS.
* **Video Encoding & Buffer Pipeline**: Realigned native Android and iOS media recording pipelines with clean surface encoding and synchronized frame acquisition.
* **Human-Friendly Gating & Challenge Hints**: Updated challenge and positioning hint prompts for natural user instructions.

## 0.2.9

* **Attentive-Only Video Recording**: Refactored the native recording sessions on both iOS and Android to only begin capturing/storing video frames once the user has become attentive and the first liveness challenge has officially started.
* **Native Dependency Upgrade**: Upgraded native underlying `TrueFaceLiveness` dependencies to version `v0.2.9` on iOS and `0.2.8` on Android.

## 0.2.8

* **Open-Eyes Upload Enforcement**: Implemented logic to ensure that the uploaded face frame has the user's eyes open (alert check). The system now tracks and scores the frame with the widest open eyes as a baseline fallback instead of blindly uploading the final frame of the camera feed (which could catch the user mid-blink or looking away).
* **Native Dependency Upgrade**: Upgraded native underlying `TrueFaceLiveness` dependencies to version `v0.2.8` on iOS and updated build configurations on Android.

## 0.2.7

* **iOS Framework Fix**: Updated the underlying `TrueFaceLiveness` iOS framework dependency to `v0.2.7`, which restores the missing `Info.plist` inside `TrueFaceLiveness.framework` to prevent compiler and bundling errors on iOS devices and simulators.
* **SPM & CocoaPods Target Alignment**: Refactored the internal podspec and SwiftPM `Package.swift` targets to download and resolve `v0.2.7` of the public iOS binary distribution.

## 0.2.6

* **Custom Color Themes**: Added `TrueFaceColors` for configuring UI colors (`primaryColor`, `backgroundColor`, `textColor`, `accentColor`, `cardBackgroundColor`) natively on both iOS and Android.
* **Upload Progress & Events**: Exposed `LivenessUploadingEvent` (0–100% upload progress) and `LivenessVerifyingEvent` in `LivenessEvent.fromMap` for real-time loading UI overlays.
* **Video Quality & Bitrate Optimization**: Optimized video recording resolution to SD (480p) and capped bitrate to 500 kbps, significantly reducing uploaded MP4 file sizes (~300–400 KB) and accelerating uploads.
* **SDK Version Alignment**: Updated underlying native dependencies to `dev.trueface:trueface-liveness:0.2.6` on Android and `0.2.6` on iOS.

## 0.1.0

* Initial release of the TrueFace Flutter liveness SDK.
* Add configurable randomized blink, smile, turn, and nod challenges.
* Add passive anti-spoof scoring and captured-face image results.
* Support hosted verification sessions with encrypted media uploads.
* Support Android with CameraX and ML Kit Face Detection.
* Support iOS 15 and later with AVFoundation and Apple Vision.
* Add Swift Package Manager support while retaining CocoaPods compatibility.
* Distribute the native iOS SDK through the public `ios-artifact` package.
