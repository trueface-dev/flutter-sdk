import BackgroundTasks
import CoreLocation
import Foundation
import UIKit

/// Registers the background tasks address verification uses for periodic
/// sampling. Call from `application(_:didFinishLaunchingWithOptions:)`
/// **before** it returns (BGTaskScheduler requires registration during
/// launch), and list both identifiers under
/// `BGTaskSchedulerPermittedIdentifiers` in Info.plist:
///
/// ```swift
/// import trueface_liveness
/// TrueFaceAddressBackground.register()
/// ```
///
/// It also resumes location monitoring at launch, which matters for apps on
/// the implicit-engine / UIScene template: a background relaunch for a
/// location event creates no scene, so the Flutter engine (and plugin
/// registration) may never start.
///
/// Without it, iOS sampling still works from visits, significant location
/// changes and the home region while the engine runs, just without the
/// periodic refresh.
@objc public final class TrueFaceAddressBackground: NSObject {
  @objc public static let refreshTaskIdentifier = "dev.trueface.address.refresh"
  @objc public static let uploadTaskIdentifier = "dev.trueface.address.upload"

  @objc public static func register() {
    AddressSamplingManager.shared.registerBackgroundTasks()
    AddressSamplingManager.shared.bootstrap()
  }
}

/// Background address sampling on iOS (best effort, no `location` background
/// mode): visits (CLVisit dwell intervals — the main overnight signal),
/// significant location changes, a region around the user's pin, and a
/// periodic BGAppRefreshTask that takes one fix with `requestLocation()`.
/// Each of these relaunches the app in the background when it was
/// terminated; the plugin's registration calls [bootstrap] on every launch
/// so monitoring resumes and the queue is uploaded.
final class AddressSamplingManager: NSObject, CLLocationManagerDelegate {
  static let shared = AddressSamplingManager()

  private static let regionId = "dev.trueface.address.home"
  private static let batchSize = 100

  private let manager = CLLocationManager()
  private let store = AddressSamplingStore()
  private var tasksRegistered = false
  private var permissionCallbacks: [(String) -> Void] = []
  private var permissionPoll: Timer?
  private var pin: PinRequest?
  private var refreshTask: BGTask?
  private var uploading = false
  private var uploadWaiters: [(Bool) -> Void] = []

  private struct PinRequest {
    let desiredAccuracy: CLLocationAccuracy
    let completion: (Result<CLLocation, Error>) -> Void
    var best: CLLocation?
    var timer: Timer?
  }

  private override init() {
    super.init()
    manager.delegate = self
    manager.pausesLocationUpdatesAutomatically = true
  }

  // MARK: - Lifecycle

  /// Every launch, including background relaunches for location events.
  func bootstrap() {
    guard store.state == AddressSamplingStore.stateSampling else { return }
    if checkEnded() { return }
    resumeMonitoring()
    scheduleRefresh()
    flush(completion: nil)
  }

  func registerBackgroundTasks() {
    guard !tasksRegistered else { return }
    let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
    if permitted.contains(TrueFaceAddressBackground.refreshTaskIdentifier) {
      BGTaskScheduler.shared.register(forTaskWithIdentifier: TrueFaceAddressBackground.refreshTaskIdentifier, using: .main) {
        [weak self] task in self?.handleRefresh(task)
      }
    } else {
      NSLog("[TrueFaceAddress] add \(TrueFaceAddressBackground.refreshTaskIdentifier) to BGTaskSchedulerPermittedIdentifiers")
    }
    if permitted.contains(TrueFaceAddressBackground.uploadTaskIdentifier) {
      BGTaskScheduler.shared.register(forTaskWithIdentifier: TrueFaceAddressBackground.uploadTaskIdentifier, using: .main) {
        [weak self] task in self?.handleUpload(task)
      }
    }
    tasksRegistered = permitted.contains(TrueFaceAddressBackground.refreshTaskIdentifier)
  }

  func start(config: [String: Any]) throws {
    guard
      let baseUrl = config["baseUrl"] as? String,
      let token = config["token"] as? String,
      let windowEndsAtMs = (config["windowEndsAtMs"] as? NSNumber)?.int64Value,
      let tokenExpiresAtMs = (config["tokenExpiresAtMs"] as? NSNumber)?.int64Value,
      let interval = (config["intervalMinutes"] as? NSNumber)?.intValue,
      let lat = (config["geofenceLat"] as? NSNumber)?.doubleValue,
      let lng = (config["geofenceLng"] as? NSNumber)?.doubleValue,
      let radius = (config["geofenceRadiusM"] as? NSNumber)?.doubleValue
    else {
      throw NSError(domain: "TrueFaceAddress", code: 1, userInfo: [NSLocalizedDescriptionKey: "Incomplete sampling configuration"])
    }
    store.clearQueue()
    store.baseUrl = baseUrl
    store.token = token
    store.windowEndsAtMs = windowEndsAtMs
    store.tokenExpiresAtMs = tokenExpiresAtMs
    store.intervalMinutes = interval
    store.geofenceLat = lat
    store.geofenceLng = lng
    store.geofenceRadiusM = radius
    store.permissionRevokedReported = false
    store.state = AddressSamplingStore.stateSampling
    resumeMonitoring()
    scheduleRefresh()
  }

  func stop(completion: @escaping () -> Void) {
    postEvent("stopped") { [weak self] _ in
      self?.finish(state: AddressSamplingStore.stateStopped)
      completion()
    }
  }

  func status() -> [String: Any] {
    [
      "state": store.state,
      "windowEndsAtMs": store.windowEndsAtMs,
      "pending": store.pendingCount(),
      "lastUploadAtMs": store.lastUploadAtMs,
      "intervalMinutes": store.intervalMinutes,
    ]
  }

  /// Ends sampling: stops all monitoring, cancels tasks, wipes token and queue.
  private func finish(state: String) {
    manager.stopMonitoringVisits()
    manager.stopMonitoringSignificantLocationChanges()
    for region in manager.monitoredRegions where region.identifier == Self.regionId {
      manager.stopMonitoring(for: region)
    }
    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: TrueFaceAddressBackground.refreshTaskIdentifier)
    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: TrueFaceAddressBackground.uploadTaskIdentifier)
    store.wipe(finalState: state)
    NSLog("[TrueFaceAddress] sampling finished: \(state)")
  }

  /// Token expired: stop. Window over: keep only uploading what is queued.
  private func checkEnded() -> Bool {
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    if store.tokenExpiresAtMs > 0 && now > store.tokenExpiresAtMs {
      finish(state: AddressSamplingStore.stateCompleted)
      return true
    }
    return false
  }

  private var windowOver: Bool {
    Int64(Date().timeIntervalSince1970 * 1000) > store.windowEndsAtMs
  }

  private func resumeMonitoring() {
    guard store.state == AddressSamplingStore.stateSampling, !windowOver else { return }
    guard manager.authorizationStatus == .authorizedAlways else { return }
    manager.startMonitoringVisits()
    manager.startMonitoringSignificantLocationChanges()
    let alreadyMonitored = manager.monitoredRegions.contains { $0.identifier == Self.regionId }
    if !alreadyMonitored, CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) {
      let radius = min(max(store.geofenceRadiusM, 100), manager.maximumRegionMonitoringDistance)
      let region = CLCircularRegion(
        center: CLLocationCoordinate2D(latitude: store.geofenceLat, longitude: store.geofenceLng),
        radius: radius, identifier: Self.regionId)
      region.notifyOnEntry = true
      region.notifyOnExit = true
      manager.startMonitoring(for: region)
    }
  }

  // MARK: - Background tasks

  private func scheduleRefresh() {
    guard tasksRegistered, store.state == AddressSamplingStore.stateSampling, !windowOver else { return }
    let request = BGAppRefreshTaskRequest(identifier: TrueFaceAddressBackground.refreshTaskIdentifier)
    request.earliestBeginDate = Date(timeIntervalSinceNow: TimeInterval(store.intervalMinutes * 60))
    do {
      try BGTaskScheduler.shared.submit(request)
    } catch {
      NSLog("[TrueFaceAddress] refresh not scheduled: \(error.localizedDescription)")
    }
  }

  private func scheduleUploadTask() {
    let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
    guard tasksRegistered, permitted.contains(TrueFaceAddressBackground.uploadTaskIdentifier) else { return }
    let request = BGProcessingTaskRequest(identifier: TrueFaceAddressBackground.uploadTaskIdentifier)
    request.requiresNetworkConnectivity = true
    try? BGTaskScheduler.shared.submit(request)
  }

  private func handleRefresh(_ task: BGTask) {
    scheduleRefresh()
    guard store.state == AddressSamplingStore.stateSampling, !checkEnded() else {
      task.setTaskCompleted(success: true)
      return
    }
    refreshTask = task
    task.expirationHandler = { [weak self] in self?.completeRefresh(success: false) }
    if !windowOver, manager.authorizationStatus == .authorizedAlways {
      manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
      manager.requestLocation() // → didUpdateLocations / didFailWithError
    } else {
      flush { [weak self] ok in self?.completeRefresh(success: ok) }
    }
  }

  private func completeRefresh(success: Bool) {
    refreshTask?.setTaskCompleted(success: success)
    refreshTask = nil
  }

  private func handleUpload(_ task: BGTask) {
    task.expirationHandler = { task.setTaskCompleted(success: false) }
    flush { ok in task.setTaskCompleted(success: ok) }
  }

  // MARK: - Permissions

  func permissionLevel() -> String {
    switch manager.authorizationStatus {
    case .authorizedAlways: return "always"
    case .authorizedWhenInUse: return "whenInUse"
    default: return "denied"
    }
  }

  /// When-in-use first, then (if `background`) the upgrade to Always. If iOS
  /// decides not to show a prompt, no delegate callback arrives; the poll
  /// resolves once the app is active again with no prompt on screen.
  func requestPermission(background: Bool, completion: @escaping (String) -> Void) {
    let status = manager.authorizationStatus
    if status == .denied || status == .restricted { return completion("denied") }
    if status == .authorizedAlways { return completion("always") }
    if status == .authorizedWhenInUse && !background { return completion("whenInUse") }

    permissionCallbacks.append(completion)
    guard permissionCallbacks.count == 1 else { return }
    if status == .notDetermined {
      manager.requestWhenInUseAuthorization()
    } else {
      manager.requestAlwaysAuthorization()
    }
    var ticks = 0
    permissionPoll?.invalidate()
    permissionPoll = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] timer in
      ticks += 1
      // A visible prompt makes the app inactive; active for a while = no prompt.
      if UIApplication.shared.applicationState == .active && ticks >= 2 || ticks > 240 {
        timer.invalidate()
        self?.resolvePermission()
      }
    }
  }

  private func resolvePermission() {
    permissionPoll?.invalidate()
    permissionPoll = nil
    let level = permissionLevel()
    let callbacks = permissionCallbacks
    permissionCallbacks.removeAll()
    callbacks.forEach { $0(level) }
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    if !permissionCallbacks.isEmpty && manager.authorizationStatus != .notDetermined {
      resolvePermission()
    }
    guard store.state == AddressSamplingStore.stateSampling else { return }
    let ok = manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorizedWhenInUse
    if !ok && !store.permissionRevokedReported {
      postEvent("permission_revoked") { [weak self] sent in if sent { self?.store.permissionRevokedReported = true } }
    } else if ok && store.permissionRevokedReported {
      postEvent("permission_restored") { [weak self] sent in if sent { self?.store.permissionRevokedReported = false } }
    }
    if ok { resumeMonitoring() }
  }

  // MARK: - Pin

  func capturePin(timeout: TimeInterval, desiredAccuracy: Double, completion: @escaping (Result<CLLocation, Error>) -> Void) {
    let status = manager.authorizationStatus
    guard status == .authorizedAlways || status == .authorizedWhenInUse else {
      return completion(.failure(NSError(domain: "TrueFaceAddress", code: 2, userInfo: [NSLocalizedDescriptionKey: "Location permission is required"])))
    }
    pin?.timer?.invalidate()
    var request = PinRequest(desiredAccuracy: desiredAccuracy, completion: completion, best: nil, timer: nil)
    request.timer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in self?.finishPin() }
    pin = request
    manager.desiredAccuracy = kCLLocationAccuracyBest
    manager.startUpdatingLocation()
  }

  private func finishPin(error: Error? = nil) {
    guard let request = pin else { return }
    pin = nil
    request.timer?.invalidate()
    manager.stopUpdatingLocation()
    if let best = request.best {
      request.completion(.success(best))
    } else {
      request.completion(.failure(error ?? NSError(domain: "TrueFaceAddress", code: 3, userInfo: [NSLocalizedDescriptionKey: "Could not get a location fix. Is Location Services on?"])))
    }
  }

  // MARK: - Location events

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    if var request = pin {
      for loc in locations where loc.horizontalAccuracy >= 0 {
        if request.best == nil || loc.horizontalAccuracy < request.best!.horizontalAccuracy { request.best = loc }
      }
      pin = request
      if let best = request.best, best.horizontalAccuracy <= request.desiredAccuracy { finishPin() }
      return
    }
    guard store.state == AddressSamplingStore.stateSampling else { return }
    let source = refreshTask != nil ? "bg_refresh" : "significant_change"
    for loc in locations where loc.horizontalAccuracy >= 0 {
      store.append(Self.sample(kind: "point", location: loc, source: source))
    }
    flushInBackground { [weak self] ok in self?.completeRefresh(success: ok) }
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    if pin != nil {
      // Transient "unknown location" while the GPS warms up: keep waiting.
      if (error as? CLError)?.code == .locationUnknown { return }
      finishPin(error: error)
      return
    }
    if refreshTask != nil { flush { [weak self] ok in self?.completeRefresh(success: ok) } }
  }

  func locationManager(_ manager: CLLocationManager, didVisit visit: CLVisit) {
    guard store.state == AddressSamplingStore.stateSampling else { return }
    var sample: [String: Any] = [
      "kind": visit.arrivalDate == .distantPast ? "point" : "visit",
      "lat": visit.coordinate.latitude,
      "lng": visit.coordinate.longitude,
      "accuracyM": max(visit.horizontalAccuracy, 0),
      "capturedAt": Self.iso(Date()),
      "mock": false,
      "source": "visit",
    ]
    if visit.arrivalDate != .distantPast { sample["arrivedAt"] = Self.iso(visit.arrivalDate) }
    if visit.departureDate != .distantFuture { sample["departedAt"] = Self.iso(visit.departureDate) }
    store.append(sample)
    flushInBackground(completion: nil)
  }

  func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
    regionEvent(region, source: "enter")
  }

  func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
    regionEvent(region, source: "exit")
  }

  private func regionEvent(_ region: CLRegion, source: String) {
    guard region.identifier == Self.regionId, store.state == AddressSamplingStore.stateSampling else { return }
    let loc = manager.location
    store.append([
      "kind": "geofence",
      "lat": loc?.coordinate.latitude ?? store.geofenceLat,
      "lng": loc?.coordinate.longitude ?? store.geofenceLng,
      "accuracyM": loc.map { max($0.horizontalAccuracy, 0) } ?? 100,
      "capturedAt": Self.iso(Date()),
      "mock": loc.map(Self.isMock) ?? false,
      "source": source,
    ])
    flushInBackground(completion: nil)
  }

  // MARK: - Upload

  /// Uploads within a background-task window (location wakes get ~10 s).
  private func flushInBackground(completion: ((Bool) -> Void)?) {
    var bgId = UIBackgroundTaskIdentifier.invalid
    bgId = UIApplication.shared.beginBackgroundTask(withName: "trueface-address-upload") {
      UIApplication.shared.endBackgroundTask(bgId)
      bgId = .invalid
    }
    flush { ok in
      completion?(ok)
      if bgId != .invalid { UIApplication.shared.endBackgroundTask(bgId) }
    }
  }

  /// Uploads the queue in batches. Calls back `true` when drained.
  func flush(completion: ((Bool) -> Void)?) {
    if let completion = completion { uploadWaiters.append(completion) }
    guard !uploading else { return }
    guard let token = store.token, let base = store.baseUrl, let url = URL(string: "\(base)/v1/address-sampling/samples") else {
      return finishUpload(ok: false)
    }
    let lines = store.peek(Self.batchSize)
    if lines.isEmpty { return finishUpload(ok: true) }
    let samples = lines.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) }
    var request = URLRequest(url: url, timeoutInterval: 30)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.httpBody = try? JSONSerialization.data(withJSONObject: ["samples": samples])
    uploading = true
    URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
      DispatchQueue.main.async {
        guard let self = self else { return }
        self.uploading = false
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200..<300:
          self.store.drop(lines.count)
          self.store.lastUploadAtMs = Int64(Date().timeIntervalSince1970 * 1000)
          let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
          if let interval = (json?["schedule"] as? [String: Any])?["intervalMinutes"] as? Int, interval >= 15 {
            self.store.intervalMinutes = interval
          }
          if (json?["active"] as? Bool) == false && self.store.pendingCount() == 0 {
            self.finish(state: AddressSamplingStore.stateCompleted)
            return self.finishUpload(ok: true)
          }
          self.flush(completion: nil) // next batch
        case 401, 410:
          self.finish(state: AddressSamplingStore.stateCompleted)
          self.finishUpload(ok: true)
        case 400, 422:
          self.store.drop(lines.count) // never acceptable; do not block the queue
          self.flush(completion: nil)
        default:
          if error != nil || code >= 500 { self.scheduleUploadTask() }
          self.finishUpload(ok: false)
        }
      }
    }.resume()
  }

  private func finishUpload(ok: Bool) {
    let waiters = uploadWaiters
    uploadWaiters.removeAll()
    waiters.forEach { $0(ok) }
  }

  private func postEvent(_ type: String, completion: @escaping (Bool) -> Void) {
    guard let token = store.token, let base = store.baseUrl, let url = URL(string: "\(base)/v1/address-sampling/events") else {
      return completion(false)
    }
    var request = URLRequest(url: url, timeoutInterval: 15)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.httpBody = try? JSONSerialization.data(withJSONObject: ["type": type])
    URLSession.shared.dataTask(with: request) { _, response, _ in
      let code = (response as? HTTPURLResponse)?.statusCode ?? 0
      DispatchQueue.main.async { completion((200..<300).contains(code)) }
    }.resume()
  }

  // MARK: - Helpers

  static func isMock(_ loc: CLLocation) -> Bool {
    loc.sourceInformation?.isSimulatedBySoftware ?? false
  }

  static func sample(kind: String, location loc: CLLocation, source: String) -> [String: Any] {
    [
      "kind": kind,
      "lat": loc.coordinate.latitude,
      "lng": loc.coordinate.longitude,
      "accuracyM": max(loc.horizontalAccuracy, 0),
      "capturedAt": iso(loc.timestamp),
      "mock": isMock(loc),
      "source": source,
    ]
  }

  private static let formatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
  }()

  static func iso(_ date: Date) -> String { formatter.string(from: date) }
}
