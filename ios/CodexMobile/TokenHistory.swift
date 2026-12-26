// Adapted from Multigravity's token history tab. See ../Multigravity-LICENSE.txt.
import SwiftUI

struct DailyTokenRecord: Decodable, Identifiable {
  let date: String
  let total: Int64
  var id: String { date }
  enum CodingKeys: String, CodingKey {
    case date = "startDate"
    case total = "tokens"
  }
}
struct TokenHistory: Decodable {
  struct Summary: Decodable {
    let lifetimeTokens, peakDailyTokens, currentStreakDays, longestStreakDays,
      longestRunningTurnSec: Int64?
  }
  let summary: Summary
  let dailyUsageBuckets: [DailyTokenRecord]
  var thisWeek: [DailyTokenRecord] {
    TokenHistoryChartData.buildDailyBars(matrix: dailyUsageBuckets, days: 7).slots.compactMap(
      \.record)
  }
  var thisWeekTotal: Int64? {
    let records = thisWeek
    return records.isEmpty ? nil : records.reduce(0) { $0 + $1.total }
  }

  static func compact(_ n: Int64) -> String {
    for (size, unit) in [(1e12, "T"), (1e9, "B"), (1e6, "M"), (1e3, "K")] {
      if Double(n) >= size { return String(format: "%.2f", Double(n) / size) + unit }
    }
    return n.formatted()
  }
}

struct TokenHistoryPage: View {
  let device: Device
  @Binding var report: TokenHistory?
  @Binding var date: String?
  @State private var error: String?
  @State private var loading = false
  @State private var sharing: TokenExportKind?
  @AppStorage("tokenHistoryChart") private var saved = ""
  @State private var chart: TokenHistoryChartType = .dailyBars

  var body: some View {
    ScrollView {
      VStack(spacing: 14) {
        if let error {
          Label(error, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(
            .orange)
          Button("重新加载") { Task { await load() } }.disabled(loading)
        }
        if let report {
          content(report)
        } else if loading {
          ProgressView("正在读取账号 Token 历史…").font(.footnote).padding(.top, 64)
        }
      }.padding(16)
    }.refreshable { await load() }
      .task {
        if let report {
          selectChart(report)
        } else {
          await load()
        }
      }
      .toolbar {
        if let report, report.summary.lifetimeTokens != nil || !report.dailyUsageBuckets.isEmpty {
          ToolbarItem(placement: .topBarLeading) {
            Button("分享 Token 海报", systemImage: "sparkles.rectangle.stack") {
              sharing = .poster
            }.disabled(loading).accessibilityIdentifier("usage.poster")
          }
          ToolbarItem(placement: .topBarTrailing) {
            Button("分享 Token 报告", systemImage: "square.and.arrow.up") {
              sharing = .report
            }.disabled(loading).accessibilityIdentifier("usage.report")
          }
        }
      }
      .sheet(item: $sharing) { kind in
        if let report {
          TokenExportSheet(kind: kind, history: report, date: date, chart: chart).modexPage()
        }
      }
  }

  private func selectChart(_ data: TokenHistory) {
    chart = .resolveDefault(
      savedRawValue: saved, activeDays: data.dailyUsageBuckets.filter { $0.total > 0 }.count)
  }

  @MainActor private func load() async {
    guard !loading else { return }
    error = nil
    loading = true
    defer { loading = false }
    do {
      let data = try await API.fetch(TokenHistory.self, device, "library?kind=usage")
      guard !Task.isCancelled else { return }
      report = data
      if !data.dailyUsageBuckets.contains(where: { $0.date == date }) {
        date =
          data.dailyUsageBuckets.last(where: { $0.total > 0 })?.date
          ?? data.dailyUsageBuckets.last?.date
      }
      selectChart(data)
    } catch {
      if !Task.isCancelled {
        report = nil
        self.error = String(localized: "无法读取账号用量，请检查电脑端 Codex 登录状态与 Modex 网关。")
      }
    }
  }

  @ViewBuilder private func content(_ data: TokenHistory) -> some View {
    let matrix = data.dailyUsageBuckets
    let s = data.summary
    let latest = TokenHistoryChartData.buildDailyBars(matrix: matrix, days: 7).slots
    let week = latest.compactMap(\.record)
    let today = latest.last?.record
    LazyVGrid(
      columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8
    ) {
      metric(
        today.map {
          Calendar.current.isDateInToday(
            TokenHistoryChartData.dayFormatter.date(from: $0.date) ?? .distantPast)
            ? String(localized: "今日消耗") : String(localized: "最新单日")
        } ?? String(localized: "今日消耗"), today?.total,
        s.currentStreakDays.map { String(localized: "连续活跃 \($0) 天") } ?? String(localized: "按上报日期"))
      metric(String(localized: "近 7 日"), data.thisWeekTotal, String(localized: "\(week.count) 天有记录"))
      metric(String(localized: "累计总 Token"), s.lifetimeTokens, String(localized: "账号累计用量"))
      metric(
        String(localized: "单日峰值"), s.peakDailyTokens,
        s.longestStreakDays.map { String(localized: "最长连续 \($0) 天") } ?? String(localized: "历史最高"))
    }
    if let longest = s.longestRunningTurnSec {
      HStack(spacing: 10) {
        Image(systemName: "clock.fill").foregroundStyle(Color.indigo)
          .frame(width: 30, height: 30).background(
            Color.indigo.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        Text("最长单轮运行时间").font(.system(size: 12.5, weight: .semibold))
        Spacer()
        Text(Duration.seconds(longest).formatted(.time(pattern: .hourMinuteSecond)))
          .font(.system(size: 13, weight: .semibold, design: .monospaced))
      }.padding(12).background(Color.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }
    if matrix.isEmpty {
      Text("暂无每日用量记录").font(.subheadline).foregroundStyle(.secondary).padding()
    } else {
      HStack {
        Text("记录中有 \(matrix.filter { $0.total > 0 }.count) 个活跃日")
        Spacer()
        Text(chart.statusBarLabel)
      }.font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        .padding(11).background(
          Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
      TokenHistoryChartCarouselCard(
        matrix: matrix, selectedDate: date, selectedChart: $chart, onSelectDate: { date = $0 },
        onUserSelectChart: { saved = $0.rawValue }
      )
      .onChange(of: chart) { _, value in saved = value.rawValue }
      if let day = matrix.first(where: { $0.date == date }) {
        HStack(spacing: 8) {
          Text("\(day.date) 用量明细").font(.system(size: 13, weight: .semibold))
          Spacer()
          Text(day.total.formatted()).font(.system(size: 13, weight: .bold, design: .monospaced))
            .foregroundStyle(Color.blue)
        }.padding(14).background(
          Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12)
        )
        .accessibilityElement(children: .combine).accessibilityIdentifier("usage.selected")
      }
      Text("按 Codex 返回的日期统计。横滑切换图表，轻点查看当天用量。缺少记录的日期不计入合计。")
        .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func metric(_ name: String, _ value: Int64?, _ detail: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(name).font(.system(size: 11)).foregroundStyle(.secondary)
      Text(value.map(TokenHistory.compact) ?? "—")
        .font(.system(size: 19, weight: .bold, design: .monospaced)).lineLimit(1)
        .minimumScaleFactor(0.7)
      Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
    }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
      .background(
        Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12)
      )
      .accessibilityElement(children: .combine)
  }
}
