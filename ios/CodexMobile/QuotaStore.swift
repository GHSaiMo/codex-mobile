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
  let email: String?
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
    switch plan.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "api", "api_key", "apikey", "official_api": return "API"
    case "pro", "pro_200", "pro-200", "pro_20x", "pro-20x", "codex_pro_20x", "codex-pro-20x", "chatgptpro":
      return "PRO 200"
    case "prolite", "pro_lite", "pro-lite", "pro_100", "pro-100", "pro_5x", "pro-5x", "codex_pro_5x", "codex-pro-5x", "chatgptprolite":
      return "PRO 100"
    case "promax", "pro_max", "pro-max", "pro_500", "pro-500", "chatgptpromax":
      return "PRO 500"
    case "plus": return "PLUS"
    case "free": return "FREE"
    case "team": return "TEAM"
    case "business": return "BUSINESS"
    case "enterprise": return "ENTERPRISE"
    case "go": return "GO"
    case "edu": return "EDU"
    case "edu_plus": return "EDU PLUS"
    case "edu_pro": return "EDU PRO"
    case "hc_consumption": return "HC"
    default: return plan.replacingOccurrences(of: "_", with: " ").uppercased()
    }
  }
}

/// Four-point star sparkle shape matching Cockpit Tools' `codex-pro-500::after` ornament.
private struct FourPointSparkleShape: Shape {
  func path(in rect: CGRect) -> Path {
    let w = rect.width
    let h = rect.height
    var p = Path()
    p.move(to: CGPoint(x: w * 0.50, y: 0))
    p.addLine(to: CGPoint(x: w * 0.62, y: h * 0.38))
    p.addLine(to: CGPoint(x: w, y: h * 0.50))
    p.addLine(to: CGPoint(x: w * 0.62, y: h * 0.62))
    p.addLine(to: CGPoint(x: w * 0.50, y: h))
    p.addLine(to: CGPoint(x: w * 0.38, y: h * 0.62))
    p.addLine(to: CGPoint(x: 0, y: h * 0.50))
    p.addLine(to: CGPoint(x: w * 0.38, y: h * 0.38))
    p.closeSubpath()
    return p
  }
}

/// Cockpit Tools-aligned Codex subscription pill badge (`PRO 200`, `PRO 100`, `PRO 500`, `PLUS`,
/// `TEAM`, `BUSINESS`, `ENTERPRISE`, `API`, `FREE`, etc.).
struct CodexPlanBadgeView: View {
  let plan: String?
  let label: String
  @Environment(\.colorScheme) private var colorScheme

  private enum Variant {
    case pro200
    case pro100
    case pro500
    case plus
    case api
    case team
    case business
    case enterprise
    case go
    case edu
    case free
  }

  private var variant: Variant {
    let normalized = (plan ?? label)
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
      .replacingOccurrences(of: "_", with: "-")
      .replacingOccurrences(of: " ", with: "-")
    switch normalized {
    case "prolite", "pro-lite", "pro-100", "pro-5x", "codex-pro-5x", "chatgptprolite":
      return .pro100
    case "promax", "pro-max", "pro-500", "chatgptpromax":
      return .pro500
    case "pro", "pro-200", "pro-20x", "codex-pro-20x", "chatgptpro":
      return .pro200
    case "plus":
      return .plus
    case "api", "api-key", "apikey", "official-api":
      return .api
    case "team", "teams":
      return .team
    case "business":
      return .business
    case "enterprise":
      return .enterprise
    case "go":
      return .go
    case "edu", "edu-plus", "edu-pro":
      return .edu
    default:
      return .free
    }
  }

  private var isDark: Bool { colorScheme == .dark }

  private var textColor: Color {
    switch variant {
    case .pro200:
      return Color(red: 90 / 255, green: 55 / 255, blue: 0 / 255)
    case .pro100:
      return Color(red: 36 / 255, green: 50 / 255, blue: 71 / 255)
    case .pro500:
      return Color(red: 248 / 255, green: 230 / 255, blue: 191 / 255)
    case .plus:
      return Color(red: 6 / 255, green: 78 / 255, blue: 59 / 255)
    case .api:
      return Color(red: 232 / 255, green: 247 / 255, blue: 255 / 255)
    case .team:
      return isDark
        ? Color(red: 199 / 255, green: 210 / 255, blue: 254 / 255)
        : Color(red: 67 / 255, green: 56 / 255, blue: 202 / 255)
    case .business:
      return isDark
        ? Color(red: 147 / 255, green: 197 / 255, blue: 253 / 255)
        : Color(red: 29 / 255, green: 78 / 255, blue: 216 / 255)
    case .enterprise:
      return isDark
        ? Color(red: 252 / 255, green: 211 / 255, blue: 77 / 255)
        : Color(red: 180 / 255, green: 83 / 255, blue: 9 / 255)
    case .go:
      return isDark
        ? Color(red: 125 / 255, green: 211 / 255, blue: 252 / 255)
        : Color(red: 3 / 255, green: 105 / 255, blue: 161 / 255)
    case .edu:
      return isDark
        ? Color(red: 94 / 255, green: 234 / 255, blue: 212 / 255)
        : Color(red: 15 / 255, green: 118 / 255, blue: 110 / 255)
    case .free:
      return isDark
        ? Color(red: 203 / 255, green: 213 / 255, blue: 225 / 255)
        : Color(red: 71 / 255, green: 85 / 255, blue: 105 / 255)
    }
  }

  private var borderColor: Color {
    switch variant {
    case .pro200:
      return isDark
        ? Color(red: 217 / 255, green: 171 / 255, blue: 78 / 255).opacity(0.48)
        : Color(red: 180 / 255, green: 116 / 255, blue: 11 / 255).opacity(0.36)
    case .pro100:
      return isDark
        ? Color(red: 180 / 255, green: 200 / 255, blue: 224 / 255).opacity(0.42)
        : Color(red: 100 / 255, green: 116 / 255, blue: 139 / 255).opacity(0.36)
    case .pro500:
      return Color(red: 199 / 255, green: 173 / 255, blue: 119 / 255).opacity(0.68)
    case .plus:
      return isDark
        ? Color(red: 45 / 255, green: 212 / 255, blue: 191 / 255).opacity(0.44)
        : Color(red: 16 / 255, green: 185 / 255, blue: 129 / 255).opacity(0.40)
    case .api:
      return Color(red: 125 / 255, green: 178 / 255, blue: 201 / 255).opacity(0.72)
    case .team:
      return Color(red: 99 / 255, green: 102 / 255, blue: 241 / 255).opacity(isDark ? 0.40 : 0.34)
    case .business:
      return Color(red: 59 / 255, green: 130 / 255, blue: 246 / 255).opacity(isDark ? 0.38 : 0.30)
    case .enterprise:
      return Color(red: 245 / 255, green: 158 / 255, blue: 11 / 255).opacity(isDark ? 0.40 : 0.36)
    case .go:
      return Color(red: 14 / 255, green: 165 / 255, blue: 233 / 255).opacity(isDark ? 0.38 : 0.32)
    case .edu:
      return Color(red: 20 / 255, green: 184 / 255, blue: 166 / 255).opacity(isDark ? 0.38 : 0.32)
    case .free:
      return Color(red: 148 / 255, green: 163 / 255, blue: 184 / 255).opacity(isDark ? 0.34 : 0.38)
    }
  }

  private var shadowColor: Color {
    switch variant {
    case .pro200:
      return Color(red: 180 / 255, green: 116 / 255, blue: 11 / 255).opacity(isDark ? 0.22 : 0.14)
    case .pro100:
      return Color(red: 71 / 255, green: 85 / 255, blue: 105 / 255).opacity(isDark ? 0.22 : 0.14)
    case .pro500:
      return Color(red: 45 / 255, green: 42 / 255, blue: 82 / 255).opacity(0.24)
    case .plus:
      return Color(red: 5 / 255, green: 150 / 255, blue: 105 / 255).opacity(isDark ? 0.20 : 0.14)
    case .api:
      return Color(red: 30 / 255, green: 66 / 255, blue: 91 / 255).opacity(0.22)
    default:
      return .clear
    }
  }

  private var isMetallic: Bool {
    switch variant {
    case .pro200, .pro100, .pro500, .plus, .api: return true
    default: return false
    }
  }

  @ViewBuilder
  private var backgroundFill: some View {
    switch variant {
    case .pro200:
      LinearGradient(
        stops: [
          .init(color: Color(red: 255 / 255, green: 244 / 255, blue: 212 / 255), location: 0.0),
          .init(color: Color(red: 239 / 255, green: 211 / 255, blue: 148 / 255), location: 0.42),
          .init(color: Color(red: 212 / 255, green: 170 / 255, blue: 84 / 255), location: 1.0),
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
      )
    case .pro100:
      LinearGradient(
        stops: [
          .init(color: Color(red: 248 / 255, green: 250 / 255, blue: 252 / 255), location: 0.0),
          .init(color: Color(red: 219 / 255, green: 234 / 255, blue: 254 / 255), location: 0.45),
          .init(color: Color(red: 168 / 255, green: 183 / 255, blue: 202 / 255), location: 1.0),
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
      )
    case .pro500:
      LinearGradient(
        colors: [
          Color(red: 69 / 255, green: 67 / 255, blue: 114 / 255),
          Color(red: 91 / 255, green: 84 / 255, blue: 134 / 255),
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
      )
    case .plus:
      LinearGradient(
        stops: [
          .init(color: Color(red: 236 / 255, green: 253 / 255, blue: 245 / 255), location: 0.0),
          .init(color: Color(red: 167 / 255, green: 243 / 255, blue: 208 / 255), location: 0.52),
          .init(color: Color(red: 94 / 255, green: 234 / 255, blue: 212 / 255), location: 1.0),
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
      )
    case .api:
      LinearGradient(
        stops: [
          .init(color: Color(red: 19 / 255, green: 35 / 255, blue: 52 / 255), location: 0.0),
          .init(color: Color(red: 49 / 255, green: 75 / 255, blue: 97 / 255), location: 0.48),
          .init(color: Color(red: 20 / 255, green: 37 / 255, blue: 54 / 255), location: 1.0),
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
      )
    case .team:
      Color(red: 99 / 255, green: 102 / 255, blue: 241 / 255).opacity(isDark ? 0.18 : 0.14)
    case .business:
      Color(red: 59 / 255, green: 130 / 255, blue: 246 / 255).opacity(isDark ? 0.20 : 0.14)
    case .enterprise:
      Color(red: 245 / 255, green: 158 / 255, blue: 11 / 255).opacity(isDark ? 0.20 : 0.18)
    case .go:
      Color(red: 14 / 255, green: 165 / 255, blue: 233 / 255).opacity(isDark ? 0.18 : 0.14)
    case .edu:
      Color(red: 20 / 255, green: 184 / 255, blue: 166 / 255).opacity(isDark ? 0.18 : 0.14)
    case .free:
      Color(red: 148 / 255, green: 163 / 255, blue: 184 / 255).opacity(isDark ? 0.18 : 0.20)
    }
  }

  var body: some View {
    Text(label.uppercased())
      .font(.system(size: 10, weight: isMetallic ? .heavy : .bold))
      .tracking(0.45)
      .foregroundStyle(textColor)
      .lineLimit(1)
      .padding(.leading, 8)
      .padding(.trailing, variant == .pro500 ? 10.5 : 8)
      .padding(.vertical, 3.5)
      .background {
        backgroundFill.clipShape(Capsule())
      }
      .overlay {
        if isMetallic {
          Capsule()
            .stroke(
              LinearGradient(
                colors: [
                  Color.white.opacity(variant == .pro500 ? 0.22 : 0.50),
                  Color.clear,
                ],
                startPoint: .top,
                endPoint: .bottom
              ),
              lineWidth: 0.75
            )
            .padding(0.5)
        }
      }
      .overlay(alignment: .topTrailing) {
        if variant == .pro500 {
          FourPointSparkleShape()
            .fill(
              LinearGradient(
                colors: [
                  Color.white,
                  Color(red: 255 / 255, green: 242 / 255, blue: 208 / 255),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
              )
            )
            .frame(width: 5.5, height: 5.5)
            .opacity(0.90)
            .offset(x: -3, y: 2)
        }
      }
      .overlay(
        Capsule()
          .stroke(borderColor, lineWidth: 0.8)
      )
      .shadow(color: shadowColor, radius: 2.5, x: 0, y: 1)
      .fixedSize()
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
