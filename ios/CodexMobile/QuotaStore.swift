import SwiftUI

enum QuotaWindowPreference: String, CaseIterable, Identifiable {
  case auto = "auto"
  case fiveHour = "5h"
  case weekly = "weekly"

  var id: String { rawValue }

  var title: String {
    switch self {
    case .auto: return String(localized: "自动最紧")
    case .fiveHour: return String(localized: "5小时")
    case .weekly: return String(localized: "每周")
    }
  }

  var shortLabel: String {
    switch self {
    case .auto: return String(localized: "顶栏：自动最紧")
    case .fiveHour: return String(localized: "顶栏：5小时")
    case .weekly: return String(localized: "顶栏：每周")
    }
  }

  var iconName: String {
    switch self {
    case .auto: return "sparkles"
    case .fiveHour: return "clock"
    case .weekly: return "calendar"
    }
  }
}

struct Quotas: Decodable {
  struct Pool: Decodable, Identifiable {
    let number: Int
    let primary, secondary: Limit?
    let spendLimited: Bool?
    var id: Int { number }
  }
  struct ResetCredit: Decodable, Identifiable, Equatable {
    let index: Int
    let expiresAt: Int?
    let resetType: String?
    var id: Int { index }

    var expireDate: Date? {
      guard let expiresAt, expiresAt > 0 else { return nil }
      let seconds = expiresAt > 10_000_000_000 ? Double(expiresAt) / 1000.0 : Double(expiresAt)
      return Date(timeIntervalSince1970: seconds)
    }

    func isExpiringSoon(at now: Date = Date()) -> Bool {
      guard let expireDate else { return false }
      let delta = expireDate.timeIntervalSince(now)
      return delta > 0 && delta <= 7 * 86400
    }

    private static let expireDateFormatter: DateFormatter = {
      let df = DateFormatter()
      df.locale = Locale(identifier: "en_US_POSIX")
      df.dateFormat = "MM/dd"
      return df
    }()

    func formattedExpireLabel(at now: Date = Date()) -> String? {
      guard let expireDate else { return nil }
      let delta = expireDate.timeIntervalSince(now)
      if delta <= 0 { return String(localized: "即将过期") }
      let days = Int(ceil(delta / 86400.0))
      if days <= 1 { return String(localized: "24小时内过期") }
      if days <= 7 { return String(localized: "\(days)天后过期") }
      let formatter = Self.expireDateFormatter
      formatter.timeZone = .current
      return String(localized: "\(formatter.string(from: expireDate)) 过期")
    }

    var resolvedTitle: String {
      switch resetType {
      case "codexRateLimits": return String(localized: "Codex 额度重置券")
      default: return String(localized: "额度重置券")
      }
    }
  }
  struct Limit: Decodable {
    struct PaceInfo {
      let expectedRemainingPercent: Double
      let isOverPacing: Bool
    }
    let usedPercent, windowDurationMins, resetsAt: Int
    var remaining: Int { min(100, max(0, 100 - usedPercent)) }
    var tint: Color { remaining < 20 ? .red : remaining < 50 ? .orange : .green }
    var interval: String {
      let minutes = windowDurationMins
      if minutes <= 0 { return String(localized: "当前周期") }
      if minutes.isMultiple(of: 1440) { return String(localized: "\(minutes / 1440)天") }
      if minutes.isMultiple(of: 60) { return String(localized: "\(minutes / 60)小时") }
      return String(localized: "\(minutes)分钟")
    }
    var reset: Date? { resetsAt > 0 ? Date(timeIntervalSince1970: Double(resetsAt)) : nil }
    func pace(at now: Date) -> PaceInfo? {
      guard windowDurationMins >= 60, let reset else { return nil }
      let totalSecs = Double(windowDurationMins) * 60.0
      let remainingSecs = reset.timeIntervalSince(now)
      guard remainingSecs > 0, remainingSecs <= totalSecs else { return nil }
      let expectedRemaining = min(100, max(0, (remainingSecs / totalSecs) * 100.0))
      return PaceInfo(
        expectedRemainingPercent: expectedRemaining,
        isOverPacing: Double(remaining) + 5.0 < expectedRemaining
      )
    }
    private static let clockFormatter: DateFormatter = {
      let df = DateFormatter()
      df.locale = Locale(identifier: "en_US_POSIX")
      df.dateFormat = "MM/dd HH:mm"
      return df
    }()
    func compactResetText(at now: Date, includeClock: Bool = true) -> String? {
      guard let reset else { return nil }
      let secs = Int(reset.timeIntervalSince(now))
      if secs <= 0 { return String(localized: "等待更新") }
      let days = secs / 86400
      let hours = (secs % 86400) / 3600
      let mins = (secs % 3600) / 60
      let countdown: String
      if days > 0 {
        countdown =
          hours > 0 ? String(localized: "\(days)天\(hours)时") : String(localized: "\(days)天")
      } else if hours > 0 {
        countdown =
          mins > 0 ? String(localized: "\(hours)时\(mins)分") : String(localized: "\(hours)小时")
      } else {
        countdown = String(localized: "\(max(1, mins))分钟")
      }
      if includeClock {
        let formatter = Self.clockFormatter
        formatter.timeZone = .current
        return "\(countdown) (\(formatter.string(from: reset)))"
      }
      return countdown
    }
  }
  let primary, secondary: Limit?
  let plan: String?
  let resets, updated: Int?
  let resetCredits: [ResetCredit]?
  let additional: [Pool]?
  let partial, spendLimited, ordinaryAllowed: Bool?
  var firstWindow: Limit? { primary ?? secondary }
  var earliestExpiringResetCredit: ResetCredit? {
    guard let credits = resetCredits, !credits.isEmpty else { return nil }
    return credits.min { lhs, rhs in
      switch (lhs.expiresAt, rhs.expiresAt) {
      case (let a?, let b?): return a < b
      case (_?, nil): return true
      case (nil, _?): return false
      case (nil, nil): return lhs.index < rhs.index
      }
    }
  }
  var hasQuotaToSpare: Bool {
    let windows = [primary, secondary].compactMap { $0 }
    guard !windows.isEmpty else { return false }
    return windows.allSatisfy { $0.remaining >= 20 }
  }
  func window(for preferenceRaw: String) -> Limit? {
    let preference = QuotaWindowPreference(rawValue: preferenceRaw) ?? .auto
    let available = [primary, secondary].compactMap { $0 }
    guard !available.isEmpty else { return nil }
    switch preference {
    case .auto:
      return available.min { a, b in
        if a.remaining != b.remaining { return a.remaining < b.remaining }
        return a.windowDurationMins < b.windowDurationMins
      }
    case .fiveHour:
      return available.first(where: { $0.windowDurationMins > 0 && $0.windowDurationMins < 1440 })
        ?? primary ?? secondary
    case .weekly:
      return available.first(where: { $0.windowDurationMins >= 1440 })
        ?? secondary ?? primary
    }
  }
  var planLabel: String? {
    guard let plan, !plan.isEmpty else { return nil }
    switch plan {
    case "api": return "API"
    case "prolite": return "Pro Lite"
    case "promax": return "Pro Max"
    case "hc_consumption": return "HC"
    default: return plan.replacingOccurrences(of: "_", with: " ").capitalized
    }
  }
}

struct NativeSessionAccount: Decodable, Identifiable, Equatable {
  let number: Int
  let label: String?
  let workspace: String?
  let kind: String?
  let current: Bool
  let switchHandle: String?

  var id: String {
    "native-\(number)-\(label ?? "")-\(workspace ?? "")"
  }

  var displayKindLabel: String? {
    switch kind {
    case "personal": return String(localized: "个人")
    case "workspace": return String(localized: "工作区")
    default: return nil
    }
  }
}

struct NativeSessionsReport: Decodable, Equatable {
  let supported: Bool
  let sessions: [NativeSessionAccount]
}

struct CockpitReport: Decodable {
  struct Account: Decodable, Identifiable {
    let number: Int
    let label: String?
    let status: String
    let switchHandle: String?
    let quotas: Quotas
    var id: Int { number }
    enum CodingKeys: String, CodingKey { case number, label, status, switchHandle }
    init(from decoder: Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      number = try values.decode(Int.self, forKey: .number)
      label = try values.decodeIfPresent(String.self, forKey: .label)
      status = try values.decode(String.self, forKey: .status)
      switchHandle = try values.decodeIfPresent(String.self, forKey: .switchHandle)
      quotas = try Quotas(from: decoder)
    }
  }
  let status: String
  let currentLabel: String?
  let backups: [Account]
  let partial: Bool?
  let refreshAfter: Int?
}

@MainActor
final class QuotaStore: ObservableObject {
  @Published private(set) var current: Quotas?
  @Published private(set) var refreshed: Date?
  @Published private(set) var loading = false
  @Published private(set) var error: String?

  @Published private(set) var sessionsReport: NativeSessionsReport?
  @Published private(set) var sessionsLoading = false

  @Published private(set) var cockpit: CockpitReport?
  @Published private(set) var cockpitLoading = false
  @Published private(set) var cockpitRefreshingLive = false
  @Published private(set) var cockpitFailed = false

  private var version = 0
  private var sessionsVersion = 0
  private var cockpitVersion = 0

  func clear() {
    version += 1
    sessionsVersion += 1
    cockpitVersion += 1
    current = nil
    refreshed = nil
    error = nil
    loading = false
    sessionsReport = nil
    sessionsLoading = false
    cockpit = nil
    cockpitLoading = false
    cockpitRefreshingLive = false
    cockpitFailed = false
  }

  func clearCockpit() {
    cockpitVersion += 1
    cockpit = nil
    cockpitLoading = false
    cockpitRefreshingLive = false
    cockpitFailed = false
  }

  func clearSessions() {
    sessionsVersion += 1
    sessionsReport = nil
    sessionsLoading = false
  }

  func refresh(_ device: Device) async {
    guard !loading else { return }
    version += 1
    let ticket = version
    loading = true
    defer { if ticket == version { loading = false } }
    do {
      let data = try await API.fetch(Quotas.self, device, "library?kind=limits")
      guard version == ticket, !Task.isCancelled else { return }
      current = data
      refreshed = Date()
      error = nil
    } catch {
      guard version == ticket, !Task.isCancelled else { return }
      current = nil
      refreshed = nil
      self.error = String(localized: "暂时无法读取当前配额，请检查电脑上的 Codex 登录状态。")
    }
  }

  func loadSessions(_ device: Device) async {
    guard !sessionsLoading else { return }
    sessionsVersion += 1
    let ticket = sessionsVersion
    sessionsLoading = true
    defer { if ticket == sessionsVersion { sessionsLoading = false } }
    do {
      let report = try await API.fetch(
        NativeSessionsReport.self, device, "library?kind=sessions")
      guard sessionsVersion == ticket, !Task.isCancelled else { return }
      sessionsReport = report
    } catch {
      guard sessionsVersion == ticket, !Task.isCancelled else { return }
      // Gracefully degrade on older gateways or when native session switching is unavailable.
      sessionsReport = NativeSessionsReport(supported: false, sessions: [])
    }
  }

  @discardableResult
  func loadCockpit(_ device: Device, liveRefresh: Bool = false) async -> CockpitReport? {
    guard !cockpitLoading else { return cockpit }
    cockpitVersion += 1
    let ticket = cockpitVersion
    cockpitLoading = true
    cockpitRefreshingLive = liveRefresh
    defer {
      if ticket == cockpitVersion {
        cockpitLoading = false
        cockpitRefreshingLive = false
      }
    }
    do {
      let response: CockpitReport
      if liveRefresh {
        let (data, _) = try await API.call(
          device,
          path: "library?kind=cockpit&refresh=1",
          timeout: 35,
          grantVersion: device.grantVersion
        )
        response = try JSONDecoder().decode(CockpitReport.self, from: data)
      } else {
        response = try await API.fetch(CockpitReport.self, device, "library?kind=cockpit")
      }
      guard cockpitVersion == ticket, !Task.isCancelled else { return nil }
      cockpit = response
      cockpitFailed = false
      return response
    } catch {
      guard cockpitVersion == ticket, !Task.isCancelled else { return nil }
      if !liveRefresh {
        cockpit = nil
        cockpitFailed = true
      }
      return nil
    }
  }

  func consumeResetCredit(_ device: Device) async throws -> String {
    let receipt = try await API.mutate(device, Mutation(kind: "consumeResetCredit"))
    await refresh(device)
    return receipt.outcome ?? "reset"
  }

  func switchAccount(
    _ device: Device, handle: String, isCockpit: Bool
  ) async throws -> Receipt {
    let mutation = Mutation(kind: "switchAccount", entry: handle)
    if isCockpit {
      // Cockpit CLI switch restarts Codex Desktop (up to 20s CLI + 15s reconnect poll).
      let body = try JSONEncoder().encode(mutation)
      let (data, _) = try await API.call(
        device,
        path: "action",
        method: "POST",
        body: body,
        timeout: 45,
        grantVersion: device.grantVersion
      )
      guard let receipt = try? JSONDecoder().decode(Receipt.self, from: data) else {
        throw LinkFailure.unknown
      }
      return receipt
    }
    return try await API.mutate(device, mutation)
  }
}

/// Multigravity-aligned 6pt capsule quota bar with optional linear pace needle.
struct QuotaProgressBar: View {
  let remainingPercent: Int
  let tint: Color
  let pace: Quotas.Limit.PaceInfo?
  var height: CGFloat = 6

  var body: some View {
    let clamped = min(100, max(0, Double(remainingPercent)))
    GeometryReader { geo in
      ZStack(alignment: .leading) {
        Capsule()
          .fill(Color.primary.opacity(0.08))
        Capsule()
          .fill(tint)
          .frame(width: max(0, min(geo.size.width, geo.size.width * CGFloat(clamped / 100.0))))
        if let pace {
          let expectedFrac = CGFloat(pace.expectedRemainingPercent / 100.0)
          let needleOffset = max(0, min(geo.size.width - 1.5, geo.size.width * expectedFrac - 0.75))
          let needleColor = pace.isOverPacing ? Color.orange : Color.white.opacity(0.92)
          RoundedRectangle(cornerRadius: 0.75, style: .continuous)
            .fill(needleColor)
            .frame(width: 1.5, height: height + 3)
            .shadow(color: Color.black.opacity(0.35), radius: 1, x: 0, y: 0.5)
            .offset(x: needleOffset, y: -1.5)
        }
      }
    }
    .frame(height: height)
    .frame(minWidth: 28)
  }
}

enum CompactRelativeTime {
  private static let shortDateFormatter: DateFormatter = {
    let df = DateFormatter()
    df.locale = Locale(identifier: "en_US_POSIX")
    df.dateFormat = "MM/dd"
    return df
  }()

  static func string(for timestamp: Int, now: Date = Date()) -> String {
    guard timestamp > 0 else { return "" }
    let date = Date(timeIntervalSince1970: Double(timestamp))
    let delta = Int(now.timeIntervalSince(date))
    if delta < 60 { return String(localized: "刚刚") }
    if delta < 3600 { return String(localized: "\(delta / 60)分钟前") }
    if delta < 86400 { return String(localized: "\(delta / 3600)小时前") }
    if delta < 86400 * 30 { return String(localized: "\(delta / 86400)天前") }
    let formatter = shortDateFormatter
    formatter.timeZone = .current
    return formatter.string(from: date)
  }
}
