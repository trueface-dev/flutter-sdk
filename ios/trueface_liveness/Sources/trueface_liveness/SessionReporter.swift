import TrueFaceLiveness
import UIKit

/// Tells the backend how far the user got, so sessions that are never submitted
/// can be explained. Best effort: failures are ignored and nothing waits for it.
final class SessionReporter {
    private let url: URL?
    private let publicKey: String
    private let clientSecret: String
    private let lock = NSLock()
    private var ended = false

    init(backendUrl: String, verificationId: String, publicKey: String, clientSecret: String) {
        let base = backendUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        url = URL(string: "\(base)/v1/sessions/\(verificationId)/events")
        self.publicKey = publicKey
        self.clientSecret = clientSecret
    }

    /// One of: opened, camera_ready, challenges_started, uploading.
    func step(_ step: String) {
        lock.lock()
        defer { lock.unlock() }
        if !ended { send("step", step) }
    }

    /// The session ended without being submitted. Only the first reason counts.
    func exit(_ reason: String) {
        lock.lock()
        defer { lock.unlock() }
        if ended { return }
        ended = true
        send("reason", reason)
    }

    func submitted() {
        lock.lock()
        defer { lock.unlock() }
        ended = true
    }

    private func send(_ key: String, _ value: String) {
        guard let url = url else { return }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(publicKey, forHTTPHeaderField: "x-public-key")
        request.setValue(clientSecret, forHTTPHeaderField: "x-client-secret")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            key: value,
            "deviceOs": "ios",
            "deviceModel": SessionReporter.deviceModel,
            "osVersion": UIDevice.current.systemVersion,
            "sdkVersion": "flutter/\(TrueFaceFlutterPlugin.version) \(TrueFaceLiveness.TrueFaceSdk.userAgent)"
        ])
        URLSession.shared.dataTask(with: request).resume()
    }

    /// Hardware identifier such as `iPhone15,3`; `UIDevice.model` only says "iPhone".
    private static let deviceModel: String = {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return simulated
        }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }()
}
