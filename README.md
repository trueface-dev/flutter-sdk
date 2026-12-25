# trueface_liveness

A Flutter plugin for **camera-based face liveness detection**. The user is asked
to complete a short, **randomly ordered sequence of active challenges** (blink,
smile, turn head, nod) while a **passive anti-spoof** check runs in parallel.
On success the plugin returns the **captured face image**.

Native ML runs on-device with Google ML Kit Face Detection on Android and Apple
Vision on iOS. No network calls are made and no images leave the device.

## Anti-spoofing

Presentation attacks are handled in two layers:

1. **Active, randomized challenges** — a printed photo or a generic
   pre-recorded/replayed video cannot perform an unpredictable, freshly ordered
   sequence of actions on demand. Order and selection are randomized per
   session.
2. **Passive anti-spoof** — a depth-from-motion (parallax) heuristic plus a
   texture/micro-motion check produce a *realness* score. A flat face shown on a
   **screen** or **paper held to the camera** moves as a rigid 2-D plane and
   fails the parallax test. The score must clear
   `LivenessConfig.spoofScoreThreshold` or the session fails with
   `LivenessFailureReason.spoofDetected`. There is a documented slot to drop in a
   TFLite/CoreML silent-face anti-spoof model for production-grade scoring.

> No liveness system is 100% spoof-proof. For high-assurance use cases, add a
> dedicated anti-spoof model in the provided extension point and tune the
> threshold for your risk profile.

## Platforms

| | Min version | Engine |
|---|---|---|
| Android | API 24 | CameraX + ML Kit Face Detection |
| iOS | 15.0 | AVFoundation + Apple Vision |

## Installation

Add the plugin to your Flutter application:

```yaml
dependencies:
  trueface_liveness: ^0.4.3
```

**iOS requires Swift Package Manager.** The plugin depends on the public
[`trueface-dev/ios-artifact`](https://github.com/trueface-dev/ios-artifact)
package (from version `0.3.4`), which distributes the native SDK as a binary
XCFramework. CocoaPods is not supported: `pod install` stops with an error
telling you to enable Swift Package Manager.

Swift Package Manager is on by default in current Flutter releases. If your app
turned it off, turn it back on:

```bash
flutter config --enable-swift-package-manager
flutter clean && flutter run
```

## Permissions

- **Android**: `CAMERA` (requested at runtime).
- **iOS**: add `NSCameraUsageDescription` to your `Info.plist`.

## Usage

```dart
import 'package:trueface_liveness/trueface_liveness.dart';

// Show the full-screen camera view; it starts the session automatically.
LivenessCameraView(
  config: const LivenessConfig(
    numberOfChallenges: 3,
    enablePassiveAntiSpoof: true,
    spoofScoreThreshold: 0.6,
    // Hosted verification configuration:
    backendBaseUrl: 'https://api.trueface.dev',
    publicKey: 'pk_test_...',
    verificationId: 'ca93f062-7c46-43b1-be08-5136fc02e83b',
    clientSecret: 'vs_4f4PZPic2lkqlY8UEgFcQHLdrMdaY3VM',
  ),
  onEvent: (event) {
    // Drive your UI: instructions, hints, progress, uploading state
    switch (event) {
      case ChallengeStartedEvent(:final challenge):
        print(challenge.instruction);
      case LivenessUploadingEvent(:final progress):
        print('Uploading: ${(progress ?? 0) * 100}%');
      case LivenessVerifyingEvent():
        print('Verifying identity...');
      default:
        break;
    }
  },
  onResult: (result) {
    if (result.success) {
      final jpeg = result.image!;   // Uint8List — the captured face
      print('Liveness approved: ${result.verificationStatus}');
    } else {
      print('Failed: ${result.failureReason}');
    }
  },
);
```

Cancel or restart programmatically via the controller:

```dart
LivenessCameraView(
  config: const LivenessConfig(),
  onControllerReady: (c) => _controller = c,
  onResult: (r) {},
);
// later:
_controller.cancel();
```

See [`example/`](example/) for a complete screen with instructions, a progress
ring, hint badges, and error retries.

## Document verification

`DocumentCaptureView` captures an ID document (international passport, NIN slip, or FRSC driver's licence) for an **identity session**. Your server creates the session with its secret key:

```bash
curl -X POST https://api.trueface.dev/v1/identity-sessions \
  -H "Authorization: Bearer sk_test_..." -H "content-type: application/json" \
  -d '{ "documentType": "passport", "requiredChecks": ["document", "liveness"], "consent": true }'
```

Send only `id`, `clientSecret`, `publicKey` and `liveness` to the app. Never send the secret key, and never send `referenceUpload`.

```dart
DocumentCaptureView(
  config: DocumentCaptureConfig(
    publicKey: session.publicKey,
    sessionId: session.id,
    clientSecret: session.clientSecret,
    documentType: IdentityDocumentType.passport,
  ),
  onResult: (result) {
    if (!result.submitted) {
      // Camera denied, network failure… `result.error` says why.
      return;
    }
    // Then run liveness for the same session:
    // LivenessCameraView(config: LivenessConfig(
    //   publicKey: session.publicKey,
    //   verificationId: session.liveness.id,
    //   clientSecret: session.liveness.clientSecret, ...))
  },
)
```

What it does:

- **Guided capture.** The rear camera opens with an ID-card frame and the flash off (flash causes glare on laminated cards). The user reviews each photo, then uses it or retakes it. Driver's licences capture the back as well.
- **Server quality gate before submitting.** If a photo fails the check, the user is asked to retake it with specific advice, at most twice.
- **Camera captures only.** Photos are sent as camera captures (`captureSource: sdk_camera`), as live mode requires, and only to the session's presigned URLs.
- **Result.** It waits for the document result. The **final decision**, with face match and assurance level, reaches your server through the `identity_session.completed` webhook or `GET /v1/identity-sessions/:id`. Treat that as the source of truth.

Document capture uses the `camera` plugin, with the same camera permission as liveness. Liveness keeps its own native camera.

## Address verification

Checks that the user lives at the address they claim. The device samples
location in the background for several days, mostly overnight, and the
server compares it with the address. Your server creates an identity session
with the `address` check:

```http
POST /v1/identity-sessions
Authorization: Bearer sk_...

{
  "requiredChecks": ["address"],
  "addressText": "12 Admiralty Way, Lekki Phase 1, Lagos",
  "addressPolicy": { "windowDays": 5, "minNights": 3 }
}
```

`addressText` is optional. Without it, the SDK asks the user to type the
address. The result arrives by webhook (`identity_session.completed` or
`identity_session.requires_review`) once enough nights at home are
observed, or when the window ends.

On the device, use the ready-made flow:

```dart
Navigator.of(context).push(MaterialPageRoute(
  builder: (_) => AddressVerificationFlow(
    appName: 'Acme',
    config: AddressVerificationConfig(
      backendBaseUrl: 'https://api.trueface.dev',
      publicKey: session.publicKey,
      sessionId: session.id,
      clientSecret: session.clientSecret,
    ),
    onStarted: (status) => print(status),
  ),
));
```

Or drive it yourself with `TrueFaceAddressVerification`:

1. `addressInfo()`, then `submitAddress()` if needed.
2. Show your own disclosure.
3. `requestPermission()`.
4. `capturePin()` while the user is at home.
5. `start(consent: true)`.

Use `TrueFaceAddressVerification.status()` and `stop()` to inspect or end
sampling on the device.

### Android setup

The plugin declares fine and coarse location. Add background location to
your app's `AndroidManifest.xml`:

```xml
<uses-permission android:name="android.permission.ACCESS_BACKGROUND_LOCATION"/>
```

Google Play requires a background-location declaration (with a demo video)
in the Play Console, and a prominent in-app disclosure before the prompt.
`AddressVerificationFlow` shows that disclosure.

Sampling runs in WorkManager (at least every 15 minutes), and a geofence
around the pin records arrivals and departures. Both survive app kill and
reboot.

### iOS setup

In `Info.plist`, add the two location usage descriptions, the background task
identifiers, and the `fetch` and `processing` background modes. Do **not**
add the `location` background mode; it isn't needed.

```xml
<key>NSLocationWhenInUseUsageDescription</key>
<string>Your location is used to mark your home when you verify your address.</string>
<key>NSLocationAlwaysAndWhenInUseUsageDescription</key>
<string>To verify your address, your location is checked in the background for a few days.</string>
<key>BGTaskSchedulerPermittedIdentifiers</key>
<array>
  <string>dev.trueface.address.refresh</string>
  <string>dev.trueface.address.upload</string>
</array>
<key>UIBackgroundModes</key>
<array>
  <string>fetch</string>
  <string>processing</string>
</array>
```

In `AppDelegate`, register the background tasks before launch finishes:

```swift
import trueface_liveness

override func application(_ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
  TrueFaceAddressBackground.register()
  return super.application(application, didFinishLaunchingWithOptions: launchOptions)
}
```

iOS sampling is best effort, from four sources:

- **Periodic refresh:** iOS decides when it runs, typically a few times a day.
- **Visits:** arrivals and departures, which are the main overnight signal.
- **Significant location changes.**
- **A region around the pin.**

iOS needs "Always" permission for background sampling. With "While Using"
only, verification may not complete.

## Customizing UI Colors

Pass a custom `TrueFaceColors` instance into `LivenessConfig` to style native iOS and Android UI elements:

```dart
LivenessCameraView(
  config: const LivenessConfig(
    colors: TrueFaceColors(
      primaryColor: Color(0xFF10B981),        // Action buttons & active accents
      backgroundColor: Color(0xFFF0FDF4),     // Main view & card items background
      cardBackgroundColor: Colors.white,      // Sheet background
      textColor: Color(0xFF064E3B),           // Primary header & title text
      subtitleColor: Color(0xFF047857),       // Subtitle & secondary body text
      promptBackgroundColor: Colors.white,    // Challenge prompt pill background
      promptTextColor: Color(0xFF064E3B),     // Challenge prompt text color
      promptBorderColor: Color(0xFFA7F3D0),   // Prompt pill border color
      ovalBorderColor: Color(0xFF10B981),     // Oval target border color
      overlayScrimColor: Color(0x80F0FDF4),   // Camera overlay translucent scrim
    ),
  ),
  onResult: (result) {
    // Handle result
  },
);
```

## Configuration

`LivenessConfig` options:

| Property | Type | Default | Description |
|---|---|---|---|
| `challengePool` | `List<LivenessChallenge>` | `defaultPool` | Challenges for local sessions. `lookUp`, `lookDown` and `moveCloser` can be added. Hosted sessions use the ones your backend settings allow. |
| `numberOfChallenges` | `int` | `3` | Number of challenges presented to the user. |
| `randomizeOrder` | `bool` | `true` | Randomize challenge sequence per session. |
| `challengeTimeout` | `Duration` | `12s` | Time budget per challenge. |
| `imageQuality` | `int` | `90` | JPEG compression quality (1–100) of captured still. |
| `enablePassiveAntiSpoof` | `bool` | `true` | Enable passive motion/texture anti-spoof checks. |
| `spoofScoreThreshold` | `double` | `0.6` | Minimum realness score threshold (0.0 – 1.0). |
| `cameraLensDirection` | `CameraLensDirection` | `front` | Front or back camera selection. |
| `backendBaseUrl` | `String?` | `'https://api.trueface.dev'` | Base URL of hosted verification backend. |
| `publicKey` | `String?` | `null` | Merchant publishable key (`pk_...`). |
| `verificationId` | `String?` | `null` | Session ID returned from server session creation. |
| `clientSecret` | `String?` | `null` | Client secret (`vs_...`) returned alongside verification ID. |
| `recordVideo` | `bool` | `false` | On-device mode only. Ignored when a backend is configured: video is always recorded then, because the server's liveness check needs it. |
| `waitForResult` | `bool` | `false` | Hosted only. Keep the session open until the backend decides, so `verificationStatus` carries the verdict. See [Waiting for the result](#waiting-for-the-result). |
| `waitTimeout` | `Duration` | `30s` | Upper bound for `waitForResult`. On timeout the status is `processing`. |
| `showInstructions` | `bool?` | `null` | Controls pre-session instruction card visibility. |
| `colors` | `TrueFaceColors` | `TrueFaceColors()` | Full color theme override for native views. |

### Waiting for the result

By default the SDK returns as soon as the capture is submitted, usually with status `processing`. The liveness check then finishes on the server, and your backend learns the result from the webhook or `GET /v1/verifications/:id`.

Turn on `waitForResult: true` to keep the screen open ("Verifying...") until the server decides, for up to the timeout (default 30 s). The SDK then returns the final status: `approved`, `rejected` or `failed`. Your backend then needs **one** `GET /v1/verifications/:id` call to confirm, instead of polling.

- If the timeout passes first, the status is still `processing`. Handle it as "submitted": fall back to the webhook or a poll.
- The status the SDK returns is for your UI only. **Always confirm the verdict on your server** with your secret key before acting on it.

While it waits, the SDK emits `LivenessVerifyingEvent`. `LivenessResult.verificationStatus` holds the final status, or `processing` if it timed out.
