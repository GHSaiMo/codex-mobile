// Adapted from Multigravity's PushNotificationManager. See ../Multigravity-LICENSE.txt.
import Foundation
import Observation
import UIKit
import UserNotifications

// MARK: - Cold-Launch Bootstrap Hook

/// Invoked automatically by `MobileApp.init()` via `NSClassFromString("ModexNotificationBootstrap")`.
@objc(ModexNotificationBootstrap)
final class ModexNotificationBootstrap: NSObject, ModexLaunchHook {
  @objc static func activateOnLaunch() {
    if Thread.isMainThread {
      MainActor.assumeIsolated {
        ModexNotificationManager.shared.activateOnLaunch()
      }
    } else {
      Task { @MainActor in
        ModexNotificationManager.shared.activateOnLaunch()
      }
    }
  }
}

// MARK: - Gateway Push Settings Model

struct ModexPushSettings: Codable, Equatable, Sendable {
  var enabled: Bool
  var notifyCompleted: Bool
  var notifyApproval: Bool
  var notifyQuestion: Bool
  var notifyError: Bool
  var desktopActiveMute: Bool
  var desktopIdleSeconds: Int
  var desktopActiveMuteApprovals: Bool
  var desktopApprovalDelaySeconds: Int
  var desktopPresenceSupported: Bool
  var desktopForegroundSupported: Bool
  var muteAppPushWhenExternalActive: Bool
  var quietHoursEnabled: Bool
  var quietHoursStart: String
  var quietHoursEnd: String
  var quietHoursAllow: String
  var quietHoursTZ: String

  static let defaultValue = ModexPushSettings(
    enabled: true,
    notifyCompleted: true,
    notifyApproval: true,
    notifyQuestion: true,
    notifyError: true,
    desktopActiveMute: false,
    desktopIdleSeconds: 60,
    desktopActiveMuteApprovals: false,
    desktopApprovalDelaySeconds: 30,
    desktopPresenceSupported: true,
    desktopForegroundSupported: true,
    muteAppPushWhenExternalActive: false,
    quietHoursEnabled: false,
    quietHoursStart: "23:00",
    quietHoursEnd: "08:00",
    quietHoursAllow: "high_risk_only",
    quietHoursTZ: ""
  )

  var enabledEventCount: Int {
    [notifyCompleted, notifyApproval, notifyQuestion, notifyError].filter { $0 }.count
  }

  enum CodingKeys: String, CodingKey {
    case enabled
    case notifyCompleted = "notify_completed"
    case notifyApproval = "notify_approval"
    case notifyQuestion = "notify_question"
    case notifyError = "notify_error"
    case desktopActiveMute = "desktop_active_mute"
    case desktopIdleSeconds = "desktop_idle_seconds"
    case desktopActiveMuteApprovals = "desktop_active_mute_approvals"
    case desktopApprovalDelaySeconds = "desktop_approval_delay_seconds"
    case desktopPresenceSupported = "desktop_presence_supported"
    case desktopForegroundSupported = "desktop_foreground_supported"
    case muteAppPushWhenExternalActive = "mute_app_push_when_external_active"
    case quietHoursEnabled = "quiet_hours_enabled"
    case quietHoursStart = "quiet_hours_start"
    case quietHoursEnd = "quiet_hours_end"
    case quietHoursAllow = "quiet_hours_allow"
    case quietHoursTZ = "quiet_hours_tz"
  }

  init(
    enabled: Bool,
    notifyCompleted: Bool,
    notifyApproval: Bool,
    notifyQuestion: Bool,
    notifyError: Bool,
    desktopActiveMute: Bool,
    desktopIdleSeconds: Int,
    desktopActiveMuteApprovals: Bool,
    desktopApprovalDelaySeconds: Int,
    desktopPresenceSupported: Bool,
    desktopForegroundSupported: Bool,
    muteAppPushWhenExternalActive: Bool,
    quietHoursEnabled: Bool,
    quietHoursStart: String,
    quietHoursEnd: String,
    quietHoursAllow: String,
    quietHoursTZ: String
  ) {
    self.enabled = enabled
    self.notifyCompleted = notifyCompleted
    self.notifyApproval = notifyApproval
    self.notifyQuestion = notifyQuestion
    self.notifyError = notifyError
    self.desktopActiveMute = desktopActiveMute
    self.desktopIdleSeconds = desktopIdleSeconds
    self.desktopActiveMuteApprovals = desktopActiveMuteApprovals
    self.desktopApprovalDelaySeconds = desktopApprovalDelaySeconds
    self.desktopPresenceSupported = desktopPresenceSupported
    self.desktopForegroundSupported = desktopForegroundSupported
    self.muteAppPushWhenExternalActive = muteAppPushWhenExternalActive
    self.quietHoursEnabled = quietHoursEnabled
    self.quietHoursStart = quietHoursStart
    self.quietHoursEnd = quietHoursEnd
    self.quietHoursAllow = quietHoursAllow
    self.quietHoursTZ = quietHoursTZ
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    notifyCompleted = try c.decodeIfPresent(Bool.self, forKey: .notifyCompleted) ?? true
    notifyApproval = try c.decodeIfPresent(Bool.self, forKey: .notifyApproval) ?? true
    notifyQuestion = try c.decodeIfPresent(Bool.self, forKey: .notifyQuestion) ?? true
    notifyError = try c.decodeIfPresent(Bool.self, forKey: .notifyError) ?? true
    desktopActiveMute = try c.decodeIfPresent(Bool.self, forKey: .desktopActiveMute) ?? false
    let idle = try c.decodeIfPresent(Int.self, forKey: .desktopIdleSeconds) ?? 60
    desktopIdleSeconds = max(10, min(3600, idle))
    desktopActiveMuteApprovals =
      try c.decodeIfPresent(Bool.self, forKey: .desktopActiveMuteApprovals) ?? false
    let delay = try c.decodeIfPresent(Int.self, forKey: .desktopApprovalDelaySeconds) ?? 30
    desktopApprovalDelaySeconds = max(0, min(600, delay))
    desktopPresenceSupported =
      try c.decodeIfPresent(Bool.self, forKey: .desktopPresenceSupported) ?? true
    desktopForegroundSupported =
      try c.decodeIfPresent(Bool.self, forKey: .desktopForegroundSupported) ?? true
    muteAppPushWhenExternalActive =
      try c.decodeIfPresent(Bool.self, forKey: .muteAppPushWhenExternalActive) ?? false
    quietHoursEnabled = try c.decodeIfPresent(Bool.self, forKey: .quietHoursEnabled) ?? false
    let rawStart =
      (try c.decodeIfPresent(String.self, forKey: .quietHoursStart) ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    quietHoursStart = rawStart.isEmpty ? "23:00" : rawStart
    let rawEnd =
      (try c.decodeIfPresent(String.self, forKey: .quietHoursEnd) ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    quietHoursEnd = rawEnd.isEmpty ? "08:00" : rawEnd
    let rawAllow =
      (try c.decodeIfPresent(String.self, forKey: .quietHoursAllow) ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    quietHoursAllow = (rawAllow == "approvals" || rawAllow == "none") ? rawAllow : "high_risk_only"
    quietHoursTZ = try c.decodeIfPresent(String.self, forKey: .quietHoursTZ) ?? ""
  }
}

private struct PushRegisterResponse: Decodable {
  let status: String?
  let deviceID: String?
  let deliveryMode: String?
  let apnsReady: Bool?

  enum CodingKeys: String, CodingKey {
    case status
    case deviceID = "device_id"
    case deliveryMode = "delivery_mode"
    case apnsReady = "apns_ready"
  }
}

// MARK: - Notification Manager

@MainActor
@Observable
final class ModexNotificationManager: NSObject, UNUserNotificationCenterDelegate {
  static let shared = ModexNotificationManager()

  enum TrackedThreadState: String, Sendable {
    case approval
    case question
    case running
    case idle
    case error
  }

  enum NotificationEvent: String, Sendable {
    case approval
    case question
    case completed
    case error

    var categoryIdentifier: String {
      switch self {
      case .approval: return "modex_approval"
      case .question: return "modex_question"
      case .completed: return "modex_complete"
      case .error: return "modex_error"
      }
    }

    var title: String {
      switch self {
      case .approval: return String(localized: "等待审批")
      case .question: return String(localized: "等待回答")
      case .completed: return String(localized: "任务已完成")
      case .error: return String(localized: "任务异常")
      }
    }

    var hapticType: UINotificationFeedbackGenerator.FeedbackType {
      switch self {
      case .completed: return .success
      case .approval, .question: return .warning
      case .error: return .error
      }
    }

    var interruptionLevel: UNNotificationInterruptionLevel {
      switch self {
      case .approval, .question, .error: return .timeSensitive
      case .completed: return .active
      }
    }
  }

  private static let cachedSettingsKey = "modex.push.settings.cache"
  private static let localEnabledKey = "notifications.localEnabled"
  private static let dedupWindow: TimeInterval = 12.0

  private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
  private(set) var settings: ModexPushSettings
  private(set) var isLoadingSettings = false
  private(set) var isSavingSettings = false
  private(set) var settingsSupported = true
  private(set) var settingsSyncError: String? = nil
  private(set) var resolvedAPNsEnvironment: String? = nil
  private(set) var deliveryMode: String = "local_and_external"
  private(set) var gatewayAPNsReady: Bool = false
  private(set) var lastSettingsDeviceID: String? = nil
  var pendingNotification: NotificationTarget?

  var localNotificationsEnabled: Bool {
    didSet {
      UserDefaults.standard.set(localNotificationsEnabled, forKey: Self.localEnabledKey)
    }
  }

  /// True only when the signed app bundle's `embedded.mobileprovision` explicitly grants `aps-environment`.
  var apnsEntitlementAvailable: Bool {
    resolvedAPNsEnvironment != nil
  }

  var isSystemAuthorized: Bool {
    switch authorizationStatus {
    case .authorized, .provisional, .ephemeral:
      return true
    case .notDetermined, .denied:
      return false
    @unknown default:
      return false
    }
  }

  var rulesSummary: String {
    if !settings.enabled {
      return String(localized: "已关闭")
    }
    let count = settings.enabledEventCount
    if count == 4 {
      return String(localized: "全部开启")
    }
    if count == 0 {
      return String(localized: "已静音")
    }
    return String(localized: "已开 \(count)/4")
  }

  @ObservationIgnored private var activated = false
  @ObservationIgnored private var activeDeviceID: String?
  @ObservationIgnored private var activeThreadID: String?
  @ObservationIgnored private var recentStarts = NotificationTurns()
  @ObservationIgnored private var trackedStatesByDevice: [String: [String: TrackedThreadState]] = [:]
  @ObservationIgnored private var questionAlerts = QuestionNotificationTracker()
  @ObservationIgnored private var seededDevices: Set<String> = []
  @ObservationIgnored private var registeredDeviceSignatures: [String: String] = [:]
  @ObservationIgnored private var syncedSettingsDevices: Set<String> = []
  @ObservationIgnored private var recentNotifications: [String: Date] = [:]
  @ObservationIgnored private var recentHaptics: [String: Date] = [:]
  @ObservationIgnored private var observerTokens: [NSObjectProtocol] = []

  private override init() {
    if let data = UserDefaults.standard.data(forKey: Self.cachedSettingsKey),
      let cached = try? JSONDecoder().decode(ModexPushSettings.self, from: data)
    {
      self.settings = cached
    } else {
      self.settings = .defaultValue
    }
    if UserDefaults.standard.object(forKey: Self.localEnabledKey) == nil {
      self.localNotificationsEnabled = true
    } else {
      self.localNotificationsEnabled = UserDefaults.standard.bool(forKey: Self.localEnabledKey)
    }
    self.resolvedAPNsEnvironment = Self.detectBundledAPNsEnvironment()
    super.init()
  }

  // MARK: - Runtime APNs Entitlement Inspection (Personal-Team Signing Safe)

  /// Checks `embedded.mobileprovision` at runtime for `Entitlements["aps-environment"]`.
  /// Returns `"sandbox"` or `"production"` only when the entitlement is genuinely present;
  /// returns `nil` on personal-team / unsigned / simulator builds so `registerForRemoteNotifications()`
  /// is never called without a matching provisioning entitlement.
  nonisolated static func detectBundledAPNsEnvironment() -> String? {
    guard
      let profileURL = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
      let data = try? Data(contentsOf: profileURL)
    else {
      return nil
    }
    return parseAPNsEnvironment(fromMobileProvisionData: data)
  }

  /// Ported from Multigravity's `PushNotificationManager.parseAPNsEnvironment(fromMobileProvisionData:)`.
  nonisolated static func parseAPNsEnvironment(fromMobileProvisionData data: Data) -> String? {
    guard !data.isEmpty, data.count <= 2 * 1024 * 1024 else { return nil }
    let startMarker = Data("<plist".utf8)
    let endMarker = Data("</plist>".utf8)
    guard let startRange = data.range(of: startMarker),
      let endRange = data.range(
        of: endMarker, options: .backwards, in: startRange.lowerBound..<data.endIndex)
    else {
      return nil
    }
    let plistData = Data(data[startRange.lowerBound..<endRange.upperBound])
    guard
      let plist = try? PropertyListSerialization.propertyList(
        from: plistData, options: [], format: nil) as? [String: Any],
      let entitlements = plist["Entitlements"] as? [String: Any],
      let raw = entitlements["aps-environment"] as? String
    else {
      return nil
    }
    switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "development":
      return "sandbox"
    case "production":
      return "production"
    default:
      return nil
    }
  }

  // MARK: - Launch Activation & Lifecycle

  func activateOnLaunch() {
    guard !activated else { return }
    activated = true

    let center = UNUserNotificationCenter.current()
    center.delegate = self
    registerNotificationCategories()

    let activeToken = NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        await self?.refreshAuthorizationStatus()
      }
    }
    observerTokens.append(activeToken)

    let snapshotToken = NotificationCenter.default.addObserver(
      forName: .modexSnapshotUpdated,
      object: nil,
      queue: .main
    ) { [weak self] note in
      guard let update = note.object as? ModexSnapshotUpdate else { return }
      Task { @MainActor in
        self?.handleSnapshotUpdate(update)
      }
    }
    observerTokens.append(snapshotToken)

    Task {
      await refreshAuthorizationStatus()
    }
  }

  private func registerNotificationCategories() {
    let openAction = UNNotificationAction(
      identifier: "MODEX_OPEN_THREAD",
      title: String(localized: "打开对话"),
      options: [.foreground]
    )
    let approval = UNNotificationCategory(
      identifier: NotificationEvent.approval.categoryIdentifier,
      actions: [openAction],
      intentIdentifiers: [],
      options: []
    )
    let question = UNNotificationCategory(
      identifier: NotificationEvent.question.categoryIdentifier,
      actions: [openAction],
      intentIdentifiers: [],
      options: []
    )
    let complete = UNNotificationCategory(
      identifier: NotificationEvent.completed.categoryIdentifier,
      actions: [openAction],
      intentIdentifiers: [],
      options: []
    )
    let error = UNNotificationCategory(
      identifier: NotificationEvent.error.categoryIdentifier,
      actions: [openAction],
      intentIdentifiers: [],
      options: []
    )
    UNUserNotificationCenter.current().setNotificationCategories([
      approval, question, complete, error,
    ])
  }

  func refreshAuthorizationStatus() async {
    let notifSettings = await UNUserNotificationCenter.current().notificationSettings()
    authorizationStatus = notifSettings.authorizationStatus
    if isSystemAuthorized && apnsEntitlementAvailable {
      UIApplication.shared.registerForRemoteNotifications()
    }
  }

  @discardableResult
  func requestAuthorization(for device: Device?) async -> Bool {
    do {
      let granted = try await UNUserNotificationCenter.current().requestAuthorization(
        options: [.alert, .badge, .sound]
      )
      await refreshAuthorizationStatus()
      if let device {
        await registerPushDevice(for: device, force: true)
      }
      return granted
    } catch {
      await refreshAuthorizationStatus()
      return false
    }
  }

  // MARK: - Snapshot Transition Detection & Local Notifications

  func recordStart(device: Device, threadID: String, turnID: String) {
    guard !device.isDemo, device.id == activeDeviceID,
      shouldDeliverLocalNotification(for: .completed, deviceID: device.id)
    else { return }
    // A new acknowledged turn is distinct even inside the previous alert's dedup window.
    let identifier = Self.notificationIdentifier(deviceID: device.id, threadID: threadID, event: .completed)
    recentNotifications[identifier] = nil
    recentStarts.record(
      threadID: threadID, turnID: turnID, deviceID: device.id, grantVersion: device.grantVersion)
  }

  func resetActiveHost() {
    recentStarts = NotificationTurns()
    activeDeviceID = nil
    activeThreadID = nil
  }

  func viewingThread(_ threadID: String?) {
    activeThreadID = threadID
  }

  func handleSnapshotUpdate(_ update: ModexSnapshotUpdate) {
    let deviceID = update.deviceID
    if deviceID == ModexDemoGateway.demoDeviceID {
      return
    }
    activeDeviceID = deviceID
    activeThreadID = update.activeThreadID
    recentStarts.reconcile(deviceID: deviceID, grantVersion: update.snapshot.grantVersion)

    var nextStates: [String: TrackedThreadState] = [:]
    var newQuestions: [String: [String]] = [:]
    let visibleChats = update.snapshot.chats.filter { !$0.localDraft && $0.isArchived != true }
    for chat in visibleChats {
      nextStates[chat.id] = Self.classifyState(chat)
      let ids = questionAlerts.observe(
        prefix: Self.notificationIdentifier(deviceID: deviceID, threadID: chat.id, event: .question),
        active: chat.active, pendingIDs: chat.pendingQuestionIDs)
      if !ids.isEmpty { newQuestions[chat.id] = ids }
    }

    // Seed baseline on first snapshot for each host without spamming historical alerts.
    if !seededDevices.contains(deviceID) {
      seededDevices.insert(deviceID)
      trackedStatesByDevice[deviceID] = nextStates
      bootstrapGatewaySyncIfNeeded(
        deviceID: deviceID,
        grantVersion: update.snapshot.grantVersion,
        isFullScope: update.snapshot.full
      )
      return
    }

    let previousStates = trackedStatesByDevice[deviceID] ?? [:]
    trackedStatesByDevice[deviceID] = nextStates

    let hosts = try? Keychain.read()
    let isMultiHost = (hosts?.devices.count ?? 1) > 1
    let isAppActive = UIApplication.shared.applicationState == .active

    for chat in visibleChats {
      let prev = previousStates[chat.id]
      let curr = nextStates[chat.id] ?? .idle

      // Auto-dismiss local approval banner when approval is resolved on desktop or phone.
      if prev == .approval && curr != .approval {
        UNUserNotificationCenter.current().removeDeliveredNotifications(
          withIdentifiers: [Self.notificationIdentifier(deviceID: deviceID, threadID: chat.id, event: .approval)]
        )
      }

      let event = Self.detectTransition(from: prev, to: curr, chat: chat)
      let isCurrentlyViewing =
        isAppActive && update.activeThreadID == chat.id && activeDeviceID == deviceID

      if let receipt = recentStarts.beginCheck(
        threadID: chat.id, idleWithoutEvent: curr == .idle && event == nil,
        unread: chat.unread == true,
        eligible: update.snapshot.permits(chat) && (chat.queuedCount ?? 0) == 0
          && !(isCurrentlyViewing && chat.unread == true))
      {
        if var device = hosts?.current, device.id == deviceID,
          shouldDeliverLocalNotification(for: .completed, deviceID: deviceID)
        {
          device.grantVersion = receipt.grantVersion
          verifyShortReply(receipt, chat: chat, device: device, isMultiHost: isMultiHost)
        } else {
          recentStarts.endCheck(receipt)
        }
      }

      var alerts: [(NotificationEvent, String)] = []
      if let event {
        alerts.append((event, Self.notificationIdentifier(deviceID: deviceID, threadID: chat.id, event: event)))
      }
      if let identifiers = newQuestions.removeValue(forKey: chat.id), settings.enabled,
        allowsEvent(.question)
      {
        for identifier in identifiers { alerts.append((.question, identifier)) }
      }

      for (event, identifier) in alerts {
        if isCurrentlyViewing {
          triggerForegroundHapticIfNeeded(identifier: identifier, event: event)
          continue
        }

        guard shouldDeliverLocalNotification(for: event, deviceID: deviceID) else { continue }
        scheduleLocalNotification(
          identifier: identifier,
          event: event,
          chat: chat,
          deviceID: deviceID,
          deviceName: update.deviceName,
          includeHostSubtitle: isMultiHost
        )
      }
    }
  }

  private func verifyShortReply(
    _ receipt: NotificationTurns.Receipt, chat: Snapshot.Chat, device: Device, isMultiHost: Bool
  ) {
    Task {
      defer { recentStarts.endCheck(receipt) }
      let path = API.path("outline", ["thread": chat.id])
      guard let page = try? await API.fetch(OutlinePage.self, device, path),
        let latest = page.items.first,
        recentStarts.confirm(
          receipt, latestTurnID: latest.id, status: latest.status, reply: latest.reply),
        activeDeviceID == device.id,
        UIApplication.shared.applicationState != .active || activeThreadID != chat.id,
        shouldDeliverLocalNotification(for: .completed, deviceID: device.id)
      else { return }
      scheduleLocalNotification(
        identifier: Self.notificationIdentifier(
          deviceID: device.id, threadID: chat.id, event: .completed),
        event: .completed, chat: chat, deviceID: device.id, deviceName: device.displayName,
        includeHostSubtitle: isMultiHost)
    }
  }

  private static func classifyState(_ chat: Snapshot.Chat) -> TrackedThreadState {
    let raw = (chat.state ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    switch raw {
    case "approval": return .approval
    case "question": return .question
    case "running": return .running
    case "error": return .error
    case "idle": return .idle
    default:
      return chat.active ? .running : .idle
    }
  }

  private static func detectTransition(
    from previous: TrackedThreadState?,
    to current: TrackedThreadState,
    chat: Snapshot.Chat
  ) -> NotificationEvent? {
    guard let previous else {
      // Newly discovered thread already asking for immediate user input.
      if current == .approval { return .approval }
      if current == .question { return .question }
      return nil
    }
    if previous != .approval && current == .approval { return .approval }
    if previous != .question && current == .question { return .question }
    if previous != .error && current == .error { return .error }
    if current == .idle {
      if previous == .running { return .completed }
      if (previous == .approval || previous == .question) && chat.unread == true {
        return .completed
      }
    }
    return nil
  }

  private func shouldDeliverLocalNotification(
    for event: NotificationEvent, deviceID: String
  ) -> Bool {
    guard isSystemAuthorized, localNotificationsEnabled, settings.enabled else { return false }
    if settings.muteAppPushWhenExternalActive,
      ModexExternalPushChannelsStore.shared.hasEnabledChannel(for: event, deviceID: deviceID)
    {
      return false
    }
    return allowsEvent(event)
  }

  private func allowsEvent(_ event: NotificationEvent) -> Bool {
    switch event {
    case .approval:
      guard settings.notifyApproval else { return false }
    case .question:
      guard settings.notifyQuestion else { return false }
    case .completed:
      guard settings.notifyCompleted else { return false }
    case .error:
      guard settings.notifyError else { return false }
    }
    if settings.quietHoursEnabled && isWithinQuietHours(now: Date()) {
      switch settings.quietHoursAllow {
      case "approvals":
        return event == .approval || event == .question
      case "high_risk_only":
        return event == .approval
      default:
        return false
      }
    }
    return true
  }

  private func isWithinQuietHours(now: Date) -> Bool {
    guard let startMinutes = Self.parseClockMinutes(settings.quietHoursStart),
      let endMinutes = Self.parseClockMinutes(settings.quietHoursEnd),
      startMinutes != endMinutes
    else { return false }

    var calendar = Calendar.current
    if !settings.quietHoursTZ.isEmpty, let tz = TimeZone(identifier: settings.quietHoursTZ) {
      calendar.timeZone = tz
    }
    let comps = calendar.dateComponents([.hour, .minute], from: now)
    let nowMinutes = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
    if startMinutes < endMinutes {
      return nowMinutes >= startMinutes && nowMinutes < endMinutes
    }
    return nowMinutes >= startMinutes || nowMinutes < endMinutes
  }

  private static func parseClockMinutes(_ clock: String) -> Int? {
    let parts = clock.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
    guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]),
      (0...23).contains(h), (0...59).contains(m)
    else { return nil }
    return h * 60 + m
  }

  private func scheduleLocalNotification(
    identifier: String,
    event: NotificationEvent,
    chat: Snapshot.Chat,
    deviceID: String,
    deviceName: String,
    includeHostSubtitle: Bool
  ) {
    let now = Date()
    if let last = recentNotifications[identifier], now.timeIntervalSince(last) < Self.dedupWindow {
      return
    }
    recentNotifications[identifier] = now
    pruneTimestampMap(&recentNotifications, now: now)

    let content = UNMutableNotificationContent()
    content.title = event.title
    if includeHostSubtitle && !deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      content.subtitle = deviceName
    }
    let cleanTitle = chat.title.trimmingCharacters(in: .whitespacesAndNewlines)
    content.body = cleanTitle.isEmpty ? String(localized: "对话状态已更新") : cleanTitle
    content.sound = .default
    content.categoryIdentifier = event.categoryIdentifier
    content.threadIdentifier = "\(deviceID):\(chat.id)"
    content.interruptionLevel = event.interruptionLevel
    content.userInfo = [
      "threadId": chat.id,
      "deviceId": deviceID,
      "event": event.rawValue,
    ]

    let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    UNUserNotificationCenter.current().add(request)
  }

  private func triggerForegroundHapticIfNeeded(identifier: String, event: NotificationEvent) {
    let now = Date()
    if let last = recentHaptics[identifier], now.timeIntervalSince(last) < Self.dedupWindow {
      return
    }
    recentHaptics[identifier] = now
    pruneTimestampMap(&recentHaptics, now: now)
    let generator = UINotificationFeedbackGenerator()
    generator.prepare()
    generator.notificationOccurred(event.hapticType)
  }

  private func pruneTimestampMap(_ map: inout [String: Date], now: Date) {
    guard map.count > 64 else { return }
    map = map.filter { now.timeIntervalSince($0.value) < 60 }
  }

  private static func notificationIdentifier(
    deviceID: String, threadID: String, event: NotificationEvent
  ) -> String {
    "modex.\(event.rawValue).\(deviceID).\(threadID)"
  }

  private func bootstrapGatewaySyncIfNeeded(
    deviceID: String, grantVersion: String?, isFullScope: Bool
  ) {
    guard var device = (try? Keychain.read())?.devices.first(where: { $0.id == deviceID }) else {
      return
    }
    device.grantVersion = grantVersion
    let targetDevice = device
    Task {
      await registerPushDevice(for: targetDevice, force: false)
      guard isFullScope else { return }
      if !syncedSettingsDevices.contains(deviceID) {
        await fetchPushSettings(for: targetDevice)
      }
      await ModexExternalPushChannelsStore.shared.refreshIfNeeded(for: targetDevice)
    }
  }

  // MARK: - Gateway REST Synchronization (/v1/push/register & /v1/push/settings)

  func registerPushDevice(for device: Device, apnsTokenHex: String? = nil, force: Bool = false) async {
    if device.isDemo { return }
    let effectiveEnabled = isSystemAuthorized && localNotificationsEnabled
    let provider: String
    if let apnsEnv = resolvedAPNsEnvironment, let token = apnsTokenHex, !token.isEmpty {
      provider = "apns"
      _ = apnsEnv
    } else {
      provider = "local"
    }

    let lang = currentLanguageCode()
    let signature = "\(provider)|\(effectiveEnabled)|\(resolvedAPNsEnvironment ?? "none")|\(apnsTokenHex ?? "")|\(lang)"
    if !force && registeredDeviceSignatures[device.id] == signature {
      return
    }

    var payload: [String: Any] = [
      "platform": "ios",
      "provider": provider,
      "token_type": "alert",
      "notifications_enabled": effectiveEnabled,
      "lang": lang,
    ]
    if provider == "apns", let token = apnsTokenHex, let env = resolvedAPNsEnvironment {
      payload["token"] = token
      payload["apns_env"] = env
    }

    guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return }
    do {
      let data = try await API.request(device, path: "push/register", method: "POST", body: body)
      registeredDeviceSignatures[device.id] = signature
      if let decoded = try? JSONDecoder().decode(PushRegisterResponse.self, from: data) {
        if let mode = decoded.deliveryMode, !mode.isEmpty {
          deliveryMode = mode
        }
        if let ready = decoded.apnsReady {
          gatewayAPNsReady = ready
        }
      }
    } catch {
      // Best-effort sync; legacy gateways without /v1/push/register continue with local notifications.
    }
  }

  func fetchPushSettings(for device: Device) async {
    if isLoadingSettings && lastSettingsDeviceID == device.id { return }
    isLoadingSettings = true
    settingsSyncError = nil
    defer { isLoadingSettings = false }

    do {
      let data = try await API.request(device, path: "push/settings", method: "GET")
      let decoded = try JSONDecoder().decode(ModexPushSettings.self, from: data)
      settings = decoded
      settingsSupported = true
      settingsSyncError = nil
      lastSettingsDeviceID = device.id
      syncedSettingsDevices.insert(device.id)
      if !device.isDemo {
        persistCachedSettings(decoded)
      }
    } catch LinkFailure.rejected, LinkFailure.denied {
      settingsSupported = false
      settingsSyncError = nil
      lastSettingsDeviceID = device.id
    } catch {
      settingsSyncError = error.localizedDescription
    }
  }

  func updatePushSettings(
    for device: Device,
    patch: [String: Any],
    optimistic: (inout ModexPushSettings) -> Void
  ) async {
    let previous = settings
    optimistic(&settings)
    if !device.isDemo {
      persistCachedSettings(settings)
    }
    settingsSyncError = nil

    guard settingsSupported else { return }
    guard let body = try? JSONSerialization.data(withJSONObject: patch) else { return }
    isSavingSettings = true
    defer { isSavingSettings = false }

    do {
      let data = try await API.request(device, path: "push/settings", method: "PUT", body: body)
      if let decoded = try? JSONDecoder().decode(ModexPushSettings.self, from: data) {
        settings = decoded
        if !device.isDemo {
          persistCachedSettings(decoded)
        }
      }
      settingsSupported = true
      settingsSyncError = nil
    } catch LinkFailure.rejected {
      settingsSupported = false
      settingsSyncError = nil
    } catch {
      settings = previous
      if !device.isDemo {
        persistCachedSettings(previous)
      }
      settingsSyncError = error.localizedDescription
      UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
  }

  func sendTestPush(for device: Device) async -> Result<Void, Error> {
    do {
      _ = try await API.request(
        device, path: "push/test", method: "POST", body: Data("{}".utf8), timeout: 20)
      return .success(())
    } catch {
      return .failure(error)
    }
  }

  private func persistCachedSettings(_ value: ModexPushSettings) {
    if let data = try? JSONEncoder().encode(value) {
      UserDefaults.standard.set(data, forKey: Self.cachedSettingsKey)
    }
  }

  private func currentLanguageCode() -> String {
    let raw = (Bundle.main.preferredLocalizations.first ?? Locale.preferredLanguages.first ?? "zh")
      .replacingOccurrences(of: "_", with: "-")
      .lowercased()
    if raw.hasPrefix("zh-hant") || raw.hasPrefix("zh-tw") || raw.hasPrefix("zh-hk") {
      return "zh-Hant"
    }
    if raw.hasPrefix("zh") { return "zh" }
    if raw.hasPrefix("ja") { return "ja" }
    return "en"
  }

  // MARK: - UNUserNotificationCenterDelegate

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    let target = NotificationTarget(notification.request.content.userInfo)
    DispatchQueue.main.async {
      if let target, UIApplication.shared.applicationState == .active,
        target.threadID == self.activeThreadID,
        target.deviceID == nil || target.deviceID == self.activeDeviceID
      {
        completionHandler([])
      } else {
        completionHandler([.banner, .list, .sound])
      }
    }
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let open = response.actionIdentifier == UNNotificationDefaultActionIdentifier
      || response.actionIdentifier == "MODEX_OPEN_THREAD"
    let target = open ? NotificationTarget(response.notification.request.content.userInfo) : nil
    // UIKit can update its restoration snapshot inside the completion handler. An async
    // delegate may finish off-main even if the navigation itself used MainActor.run.
    DispatchQueue.main.async {
      if let target { self.pendingNotification = target }
      completionHandler()
    }
  }
}
