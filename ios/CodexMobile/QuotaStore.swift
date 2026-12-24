import SwiftUI

struct Quotas: Decodable {
  struct Pool: Decodable, Identifiable {
    let number: Int
    let primary, secondary: Limit?
    let spendLimited: Bool?
    var id: Int { number }
  }
  struct Limit: Decodable {
    let usedPercent, windowDurationMins, resetsAt: Int
    var remaining: Int { min(100, max(0, 100 - usedPercent)) }
    var tint: Color { remaining <= 10 ? .red : remaining <= 30 ? .orange : .green }
    var interval: String {
      let minutes = windowDurationMins
      if minutes <= 0 { return "当前周期" }
      if minutes.isMultiple(of: 1440) { return "\(minutes / 1440) 天" }
      if minutes.isMultiple(of: 60) { return "\(minutes / 60) 小时" }
      return "\(minutes) 分钟"
    }
    var reset: Date? { resetsAt > 0 ? Date(timeIntervalSince1970: Double(resetsAt)) : nil }
  }
  let primary, secondary: Limit?
  let plan: String?
  let resets, updated: Int?
  let additional: [Pool]?
  let partial, spendLimited, ordinaryAllowed: Bool?
  var firstWindow: Limit? { primary ?? secondary }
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
