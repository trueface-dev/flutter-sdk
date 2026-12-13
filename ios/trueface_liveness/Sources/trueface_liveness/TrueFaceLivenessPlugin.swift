import Flutter
import UIKit

public class TrueFaceLivenessPlugin: NSObject, FlutterPlugin {
  public static func register(with registrar: FlutterPluginRegistrar) {
    let factory = LivenessViewFactory(messenger: registrar.messenger())
    registrar.register(factory, withId: "com.trueface/trueface_liveness_view")

    let channel = FlutterMethodChannel(name: "trueface_liveness", binaryMessenger: registrar.messenger())
    let instance = TrueFaceLivenessPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)

    // Runs on every launch, including background relaunches for location
    // events, so address sampling resumes and queued samples upload.
    AddressSamplingManager.shared.bootstrap()
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    let address = AddressSamplingManager.shared
    switch call.method {
    case "getPlatformVersion":
      result("iOS " + UIDevice.current.systemVersion)
    case "address.permissionStatus":
      result(address.permissionLevel())
    case "address.requestPermission":
      address.requestPermission(background: args["background"] as? Bool ?? false) { result($0) }
    case "address.capturePin":
      let timeout = (args["timeoutMs"] as? NSNumber)?.doubleValue ?? 30_000
      let desired = (args["desiredAccuracyM"] as? NSNumber)?.doubleValue ?? 50
      address.capturePin(timeout: timeout / 1000, desiredAccuracy: desired) { outcome in
        switch outcome {
        case .success(let loc):
          result([
            "lat": loc.coordinate.latitude,
            "lng": loc.coordinate.longitude,
            "accuracyM": loc.horizontalAccuracy,
            "mock": AddressSamplingManager.isMock(loc),
            "capturedAtMs": Int64(loc.timestamp.timeIntervalSince1970 * 1000),
          ])
        case .failure(let error):
          let code = (error as NSError).code == 2 ? "permission_denied" : "location_unavailable"
          result(FlutterError(code: code, message: error.localizedDescription, details: nil))
        }
      }
    case "address.start":
      do {
        try address.start(config: args)
        result(nil)
      } catch {
        result(FlutterError(code: "platform_error", message: error.localizedDescription, details: nil))
      }
    case "address.status":
      result(address.status())
    case "address.stop":
      address.stop { result(nil) }
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
