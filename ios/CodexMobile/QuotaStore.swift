import SwiftUI

enum QuotaWindowPreference: String, CaseIterable, Identifiable {
  case auto = "auto"
  case fiveHour = "5h"
  case weekly = "weekly"

  var id: String { rawValue }

  var title: String {
    switch self {
    case .auto: return "自动最紧"
    case .fiveHour: return "5小时"
    case .weekly: return "每周"
    }
  }

  var shortLabel: String {
    switch self {
    case .auto: return "顶栏：自动最紧"
    case .fiveHour: return "顶栏：5小时"
    case .weekly: return "顶栏：每周"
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
      if minutes <= 0 { return "当前周期" }
      if minutes.isMultiple(of: 1440) { return "\(minutes / 1440)天" }
      if minutes.isMultiple(of: 60) { return "\(minutes / 60)小时" }
      return "\(minutes)分钟"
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
      if secs <= 0 { return "等待更新" }
      let days = secs / 86400
      let hours = (secs % 86400) / 3600
      let mins = (secs % 3600) / 60
      let countdown: String
      if days > 0 {
        countdown = hours > 0 ? "\(days)天\(hours)时" : "\(days)天"
      } else if hours > 0 {
        countdown = mins > 0 ? "\(hours)时\(mins)分" : "\(hours)小时"
      } else {
        countdown = "\(max(1, mins))分钟"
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
  let additional: [Pool]?
  let partial, spendLimited, ordinaryAllowed: Bool?
  var firstWindow: Limit? { primary ?? secondary }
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
    case "prolite": return "Pro Lite"
    case "promax": return "Pro Max"
    case "hc_consumption": return "HC"
    default: return plan.replacingOccurrences(of: "_", with: " ").capitalized
    }
  }
}

struct CockpitReport: Decodable {
  struct Account: Decodable, Identifiable {
    let number: Int
    let label: String?
    let status: String
    let quotas: Quotas
    var id: Int { number }
    enum CodingKeys: String, CodingKey { case number, label, status }
    init(from decoder: Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      number = try values.decode(Int.self, forKey: .number)
      label = try values.decodeIfPresent(String.self, forKey: .label)
      status = try values.decode(String.self, forKey: .status)
      quotas = try Quotas(from: decoder)
    }
  }
  let status: String
  let currentLabel: String?
  let backups: [Account]
  let partial: Bool?
}

@MainActor
final class QuotaStore: ObservableObject {
  @Published private(set) var current: Quotas?
  @Published private(set) var refreshed: Date?
  @Published private(set) var loading = false
  @Published private(set) var error: String?
  private var version = 0
  func clear() {
    version += 1
    current = nil
    refreshed = nil
    error = nil
    loading = false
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
      self.error = "暂时无法读取当前配额，请检查电脑上的 Codex 登录状态。"
    }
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
    if delta < 60 { return "刚刚" }
    if delta < 3600 { return "\(delta / 60)分钟前" }
    if delta < 86400 { return "\(delta / 3600)小时前" }
    if delta < 86400 * 30 { return "\(delta / 86400)天前" }
    let formatter = shortDateFormatter
    formatter.timeZone = .current
    return formatter.string(from: date)
  }
}
