import Foundation
import Security

/// Persistent state of background address sampling. Config lives in a
/// private UserDefaults suite, the sampling token in the Keychain
/// (this-device-only, readable after first unlock so background wakes work
/// while the phone is locked), and pending samples in a JSON-lines file in
/// Application Support that is excluded from backup.
final class AddressSamplingStore {
  static let stateIdle = "idle"
  static let stateSampling = "sampling"
  static let stateCompleted = "completed"
  static let stateStopped = "stopped"

  private static let maxQueue = 2000
  private static let suite = "dev.trueface.address"
  private let defaults = UserDefaults(suiteName: AddressSamplingStore.suite) ?? .standard
  private let lock = NSLock()
  private let keychainService = "dev.trueface.address"
  private let keychainAccount = "samplingToken"

  var state: String {
    get { defaults.string(forKey: "state") ?? Self.stateIdle }
    set { defaults.set(newValue, forKey: "state") }
  }
  var baseUrl: String? {
    get { defaults.string(forKey: "baseUrl") }
    set { defaults.set(newValue, forKey: "baseUrl") }
  }
  var windowEndsAtMs: Int64 {
    get { Int64(defaults.double(forKey: "windowEndsAtMs")) }
    set { defaults.set(Double(newValue), forKey: "windowEndsAtMs") }
  }
  var tokenExpiresAtMs: Int64 {
    get { Int64(defaults.double(forKey: "tokenExpiresAtMs")) }
    set { defaults.set(Double(newValue), forKey: "tokenExpiresAtMs") }
  }
  var intervalMinutes: Int {
    get { max(15, defaults.integer(forKey: "intervalMinutes")) }
    set { defaults.set(newValue, forKey: "intervalMinutes") }
  }
  var geofenceLat: Double {
    get { defaults.double(forKey: "geofenceLat") }
    set { defaults.set(newValue, forKey: "geofenceLat") }
  }
  var geofenceLng: Double {
    get { defaults.double(forKey: "geofenceLng") }
    set { defaults.set(newValue, forKey: "geofenceLng") }
  }
  var geofenceRadiusM: Double {
    get { defaults.double(forKey: "geofenceRadiusM") }
    set { defaults.set(newValue, forKey: "geofenceRadiusM") }
  }
  var lastUploadAtMs: Int64 {
    get { Int64(defaults.double(forKey: "lastUploadAtMs")) }
    set { defaults.set(Double(newValue), forKey: "lastUploadAtMs") }
  }
  var permissionRevokedReported: Bool {
    get { defaults.bool(forKey: "permissionRevokedReported") }
    set { defaults.set(newValue, forKey: "permissionRevokedReported") }
  }

  // MARK: - Keychain

  var token: String? {
    get {
      var query = baseQuery()
      query[kSecReturnData as String] = true
      query[kSecMatchLimit as String] = kSecMatchLimitOne
      var out: CFTypeRef?
      guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
      return String(data: data, encoding: .utf8)
    }
    set {
      SecItemDelete(baseQuery() as CFDictionary)
      guard let value = newValue, let data = value.data(using: .utf8) else { return }
      var add = baseQuery()
      add[kSecValueData as String] = data
      add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      SecItemAdd(add as CFDictionary, nil)
    }
  }

  private func baseQuery() -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: keychainAccount,
    ]
  }

  // MARK: - Queue

  private var queueURL: URL {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("TrueFace", isDirectory: true)
    if !FileManager.default.fileExists(atPath: base.path) {
      try? FileManager.default.createDirectory(
        at: base, withIntermediateDirectories: true,
        attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
      var dir = base
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try? dir.setResourceValues(values)
    }
    return base.appendingPathComponent("address_queue.jsonl")
  }

  func append(_ sample: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: sample),
      let line = String(data: data, encoding: .utf8)
    else { return }
    lock.lock()
    defer { lock.unlock() }
    var lines = readLines()
    lines.append(line)
    if lines.count > Self.maxQueue { lines = Array(lines.suffix(Self.maxQueue)) }
    writeLines(lines)
  }

  func peek(_ n: Int) -> [String] {
    lock.lock()
    defer { lock.unlock() }
    return Array(readLines().prefix(n))
  }

  func drop(_ n: Int) {
    lock.lock()
    defer { lock.unlock() }
    writeLines(Array(readLines().dropFirst(n)))
  }

  func pendingCount() -> Int {
    lock.lock()
    defer { lock.unlock() }
    return readLines().count
  }

  func clearQueue() {
    lock.lock()
    defer { lock.unlock() }
    try? FileManager.default.removeItem(at: queueURL)
  }

  /// Forgets the token, config and queue; keeps only the terminal state.
  func wipe(finalState: String) {
    clearQueue()
    token = nil
    defaults.removePersistentDomain(forName: Self.suite)
    state = finalState
  }

  private func readLines() -> [String] {
    guard let text = try? String(contentsOf: queueURL, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
  }

  private func writeLines(_ lines: [String]) {
    if lines.isEmpty {
      try? FileManager.default.removeItem(at: queueURL)
      return
    }
    let data = (lines.joined(separator: "\n") + "\n").data(using: .utf8)!
    try? data.write(to: queueURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }
}
