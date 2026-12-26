// Charts adapted from Multigravity. See ../Multigravity-LICENSE.txt.
import SwiftUI

enum TokenHistoryChartType: String, CaseIterable, Identifiable, Sendable {
  case dailyBars = "daily_bars"
  case heatmap = "heatmap"

  var id: String { rawValue }

  var statusBarLabel: String {
    switch self {
    case .dailyBars:
      return String(localized: "近 14 日趋势")
    case .heatmap:
      return String(localized: "近 20 周热力图")
    }
  }

  static func resolveDefault(savedRawValue: String, activeDays: Int) -> TokenHistoryChartType {
    if let saved = TokenHistoryChartType(rawValue: savedRawValue) {
      return saved
    }
    return activeDays < 28 ? .dailyBars : .heatmap
  }
}

struct TokenHistoryChartPalette {
  let primaryText: Color
  let secondaryText: Color
  let accent: Color
  let emptyCell: Color
  let gridLine: Color
  let isDark: Bool

  static func app(colorScheme: ColorScheme) -> TokenHistoryChartPalette {
    let isDark = colorScheme == .dark
    return TokenHistoryChartPalette(
      primaryText: .primary,
      secondaryText: .secondary,
      accent: .blue,
      emptyCell: Color.secondary.opacity(isDark ? 0.16 : 0.13),
      gridLine: Color.primary.opacity(isDark ? 0.08 : 0.07),
      isDark: isDark
    )
  }

  func heatColor(level: Int) -> Color {
    switch level {
    case 0:
      return emptyCell
    case 1:
      return Color(red: 0.61, green: 0.91, blue: 0.66).opacity(0.7)
    case 2:
      return Color(red: 0.25, green: 0.77, blue: 0.39).opacity(0.85)
    case 3:
      return Color(red: 0.19, green: 0.63, blue: 0.31)
    default:
      return Color(red: 0.13, green: 0.43, blue: 0.22)
    }
  }

}

enum TokenHistoryChartData {
  struct DailyBarSlot: Identifiable {
    let id: String
    let date: String
    let shortLabel: String
    let total: Int64
    let record: DailyTokenRecord?
  }

  struct DailyBarsSeries {
    let slots: [DailyBarSlot]
    let maxTotal: Int64
    let activeAverage: Int64
  }

  struct HeatmapCell: Identifiable {
    let id: String
    let date: String
    let record: DailyTokenRecord?
    let level: Int
    let isFuture: Bool
  }

  static let dayFormatter: DateFormatter = {
    let df = DateFormatter()
    df.locale = Locale(identifier: "en_US_POSIX")
    df.calendar = Calendar(identifier: .gregorian)
    df.dateFormat = "yyyy-MM-dd"
    return df
  }()

  private static let shortDayFormatter: DateFormatter = {
    let df = DateFormatter()
    df.locale = Locale(identifier: "en_US_POSIX")
    df.calendar = Calendar(identifier: .gregorian)
    df.dateFormat = "MM/dd"
    return df
  }()

  private static func resolveAnchorDate(matrix: [DailyTokenRecord]) -> Date {
    let cal = Calendar(identifier: .gregorian)
    let today = cal.startOfDay(for: Date())
    if let lastKey = matrix.last?.date, let parsed = dayFormatter.date(from: lastKey) {
      let lastDay = cal.startOfDay(for: parsed)
      return max(today, lastDay)
    }
    return today
  }

  static func buildDailyBars(matrix: [DailyTokenRecord], days: Int = 14) -> DailyBarsSeries {
    let cal = Calendar(identifier: .gregorian)
    let anchor = resolveAnchorDate(matrix: matrix)
    let byDate = Dictionary(matrix.map { ($0.date, $0) }, uniquingKeysWith: { _, b in b })

    var slots: [DailyBarSlot] = []
    slots.reserveCapacity(days)
    var maxTotal: Int64 = 0
    var activeSum: Int64 = 0
    var activeCount: Int64 = 0

    for offset in stride(from: -(days - 1), through: 0, by: 1) {
      guard let d = cal.date(byAdding: .day, value: offset, to: anchor) else { continue }
      let key = dayFormatter.string(from: d)
      let shortLabel = shortDayFormatter.string(from: d)
      let rec = byDate[key]
      let total = rec?.total ?? 0
      if total > maxTotal { maxTotal = total }
      if total > 0 {
        activeSum += total
        activeCount += 1
      }
      slots.append(
        DailyBarSlot(
          id: key,
          date: key,
          shortLabel: shortLabel,
          total: total,
          record: rec
        ))
    }

    let avg = activeCount > 0 ? activeSum / activeCount : 0
    return DailyBarsSeries(slots: slots, maxTotal: maxTotal, activeAverage: avg)
  }
  static func buildFixedHeatmapWeeks(
    matrix: [DailyTokenRecord],
    weekCount: Int = 20
  ) -> [[HeatmapCell]] {
    let cal = Calendar(identifier: .gregorian)
    let anchor = resolveAnchorDate(matrix: matrix)
    let weekday = cal.component(.weekday, from: anchor)  // 1 = Sun ... 7 = Sat
    guard let currentWeekSunday = cal.date(byAdding: .day, value: -(weekday - 1), to: anchor),
      let startSunday = cal.date(
        byAdding: .day, value: -((weekCount - 1) * 7), to: currentWeekSunday)
    else {
      return []
    }

    let byDate = Dictionary(matrix.map { ($0.date, $0) }, uniquingKeysWith: { _, b in b })
    let maxTotal = max(Int64(1), matrix.map(\.total).max() ?? 1)

    var weeks: [[HeatmapCell]] = []
    weeks.reserveCapacity(weekCount)

    for w in 0..<weekCount {
      var col: [HeatmapCell] = []
      col.reserveCapacity(7)
      for d in 0..<7 {
        guard let day = cal.date(byAdding: .day, value: w * 7 + d, to: startSunday) else {
          continue
        }
        let key = dayFormatter.string(from: day)
        if day > anchor {
          col.append(HeatmapCell(id: key, date: key, record: nil, level: 0, isFuture: true))
        } else {
          let rec = byDate[key]
          let total = rec?.total ?? 0
          let ratio = Double(total) / Double(maxTotal)
          let level: Int = {
            if total <= 0 { return 0 }
            if ratio < 0.2 { return 1 }
            if ratio < 0.45 { return 2 }
            if ratio < 0.75 { return 3 }
            return 4
          }()
          col.append(HeatmapCell(id: key, date: key, record: rec, level: level, isFuture: false))
        }
      }
      weeks.append(col)
    }
    return weeks
  }
}
struct TokenDailyBarsChartView: View {
  let matrix: [DailyTokenRecord]
  let selectedDate: String?
  let palette: TokenHistoryChartPalette
  let animateUpdates: Bool
  let onSelectDate: ((String) -> Void)?

  static let contentHeight: CGFloat = 112
  private let plotHeight: CGFloat = 92

  init(
    matrix: [DailyTokenRecord],
    selectedDate: String?,
    palette: TokenHistoryChartPalette,
    animateUpdates: Bool = false,
    onSelectDate: ((String) -> Void)? = nil
  ) {
    self.matrix = matrix
    self.selectedDate = selectedDate
    self.palette = palette
    self.animateUpdates = animateUpdates
    self.onSelectDate = onSelectDate
  }

  var body: some View {
    let series = TokenHistoryChartData.buildDailyBars(matrix: matrix, days: 14)

    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("近 14 日趋势")
          .font(.system(size: 12, weight: .semibold))
          .foregroundColor(palette.primaryText)
        Spacer()
        if series.maxTotal > 0 {
          let formattedPeak = TokenHistory.compact(series.maxTotal)
          Text("峰值 \(formattedPeak)").font(
            .system(size: 10.5, weight: .medium, design: .monospaced)
          ).foregroundColor(palette.secondaryText)
        } else {
          Text("暂无用量")
            .font(.system(size: 10.5))
            .foregroundColor(palette.secondaryText)
        }
      }

      VStack(spacing: 6) {
        ZStack(alignment: .bottom) {
          // Subtle horizontal guide lines
          VStack(spacing: 0) {
            Rectangle()
              .fill(palette.gridLine)
              .frame(height: 0.5)
            Spacer()
            Rectangle()
              .fill(palette.gridLine)
              .frame(height: 0.5)
            Spacer()
            Rectangle()
              .fill(palette.gridLine)
              .frame(height: 0.5)
          }
          .frame(height: plotHeight)

          // Active-day average reference line
          if series.maxTotal > 0, series.activeAverage > 0, series.activeAverage < series.maxTotal {
            let avgRatio = CGFloat(Double(series.activeAverage) / Double(series.maxTotal))
            let yOffset = max(4, min(plotHeight - 4, plotHeight * avgRatio))
            HStack(spacing: 3) {
              ForEach(0..<24, id: \.self) { _ in
                Capsule()
                  .fill(palette.secondaryText.opacity(0.24))
                  .frame(height: 1)
              }
            }
            .offset(y: -yOffset)
          }

          // 14 vertical bars
          HStack(alignment: .bottom, spacing: 5) {
            ForEach(series.slots) { slot in
              let isSelected = slot.date == selectedDate && slot.record != nil
              let barHeight: CGFloat = {
                guard series.maxTotal > 0, slot.total > 0 else { return 3 }
                let ratio = CGFloat(Double(slot.total) / Double(series.maxTotal))
                return max(6, min(plotHeight, plotHeight * ratio))
              }()

              VStack(spacing: 0) {
                Spacer(minLength: 0)
                UnevenRoundedRectangle(
                  topLeadingRadius: 3.5,
                  bottomLeadingRadius: 1.5,
                  bottomTrailingRadius: 1.5,
                  topTrailingRadius: 3.5,
                  style: .continuous
                )
                .fill(barFill(total: slot.total, isSelected: isSelected))
                .frame(height: barHeight)
                .animation(
                  animateUpdates ? .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.52) : nil,
                  value: barHeight
                )
              }
              .frame(maxWidth: .infinity)
              .frame(height: plotHeight)
              .contentShape(Rectangle())
              .accessibilityElement(children: .ignore)
              .accessibilityLabel(slot.date)
              .accessibilityIdentifier("usage.day." + slot.date)
              .accessibilityValue(slot.record == nil ? String(localized: "没有记录") : slot.total.formatted())
              .onTapGesture {
                guard let rec = slot.record, let onSelectDate else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onSelectDate(rec.date)
              }
            }
          }
        }
        .frame(height: plotHeight)

        // Crisp 3-anchor X-axis labels (start / mid / end)
        HStack {
          Text(series.slots.first?.shortLabel ?? "")
          Spacer()
          if series.slots.count > 7 {
            Text(series.slots[series.slots.count / 2].shortLabel)
          }
          Spacer()
          Text(series.slots.last?.shortLabel ?? "")
        }
        .font(.system(size: 9.5, design: .monospaced))
        .foregroundColor(palette.secondaryText.opacity(0.85))
        .frame(height: 14)
      }
      .frame(height: Self.contentHeight)
    }
  }

  private func barFill(total: Int64, isSelected: Bool) -> AnyShapeStyle {
    if isSelected { return AnyShapeStyle(palette.accent) }
    if total <= 0 { return AnyShapeStyle(palette.emptyCell) }
    return AnyShapeStyle(
      LinearGradient(
        colors: [
          Color(red: 0.25, green: 0.77, blue: 0.39),
          Color(red: 0.19, green: 0.63, blue: 0.31),
        ],
        startPoint: .top,
        endPoint: .bottom
      )
    )
  }
}

struct TokenHeatmapGridChartView: View {
  let matrix: [DailyTokenRecord]
  let selectedDate: String?
  let palette: TokenHistoryChartPalette
  let fixedWidth: CGFloat?
  let onSelectDate: ((String) -> Void)?

  static let contentHeight: CGFloat = 112
  private let cellSpacing: CGFloat = 3

  init(
    matrix: [DailyTokenRecord],
    selectedDate: String?,
    palette: TokenHistoryChartPalette,
    fixedWidth: CGFloat? = nil,
    onSelectDate: ((String) -> Void)? = nil
  ) {
    self.matrix = matrix
    self.selectedDate = selectedDate
    self.palette = palette
    self.fixedWidth = fixedWidth
    self.onSelectDate = onSelectDate
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("每日活跃密度")
          .font(.system(size: 12, weight: .semibold))
          .foregroundColor(palette.primaryText)
        Spacer()
        HStack(spacing: 3) {
          Text("少").font(.system(size: 10)).foregroundColor(palette.secondaryText)
          ForEach(0..<5, id: \.self) { lvl in
            RoundedRectangle(cornerRadius: 2)
              .fill(palette.heatColor(level: lvl))
              .frame(width: 8.5, height: 8.5)
          }
          Text("多").font(.system(size: 10)).foregroundColor(palette.secondaryText)
        }
      }

      if let fixedWidth {
        heatmapGrid(availableWidth: fixedWidth)
          .frame(maxWidth: .infinity)
          .frame(height: Self.contentHeight, alignment: .center)
      } else {
        GeometryReader { geo in
          heatmapGrid(availableWidth: geo.size.width)
            .frame(width: geo.size.width, height: Self.contentHeight, alignment: .center)
        }
        .frame(height: Self.contentHeight)
      }
    }
  }

  @ViewBuilder
  private func heatmapGrid(availableWidth: CGFloat) -> some View {
    let weekCount = 20
    let rawCell = floor(
      (availableWidth - cellSpacing * CGFloat(weekCount - 1)) / CGFloat(weekCount))
    let cellSize = max(6, min(13.5, rawCell))
    let weeks = TokenHistoryChartData.buildFixedHeatmapWeeks(matrix: matrix, weekCount: weekCount)

    HStack(spacing: cellSpacing) {
      ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
        VStack(spacing: cellSpacing) {
          ForEach(week) { cell in
            if cell.isFuture {
              Color.clear.frame(width: cellSize, height: cellSize)
            } else {
              let isSel = (cell.date == selectedDate)
              RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(palette.heatColor(level: cell.level))
                .frame(width: cellSize, height: cellSize)
                .overlay(
                  RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .stroke(isSel ? palette.accent : Color.clear, lineWidth: 1.5)
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(cell.date)
                .accessibilityValue(cell.record?.total.formatted() ?? String(localized: "没有记录"))
                .onTapGesture {
                  guard let rec = cell.record, let onSelectDate else { return }
                  UIImpactFeedbackGenerator(style: .light).impactOccurred()
                  onSelectDate(rec.date)
                }
            }
          }
        }
      }
    }
  }
}

struct TokenHistoryChartCarouselCard: View {
  let matrix: [DailyTokenRecord]
  let selectedDate: String?
  @Binding var selectedChart: TokenHistoryChartType
  let onSelectDate: (String) -> Void
  let onUserSelectChart: (TokenHistoryChartType) -> Void

  @Environment(\.colorScheme) private var colorScheme

  init(
    matrix: [DailyTokenRecord],
    selectedDate: String?,
    selectedChart: Binding<TokenHistoryChartType>,
    onSelectDate: @escaping (String) -> Void,
    onUserSelectChart: @escaping (TokenHistoryChartType) -> Void
  ) {
    self.matrix = matrix
    self.selectedDate = selectedDate
    self._selectedChart = selectedChart
    self.onSelectDate = onSelectDate
    self.onUserSelectChart = onUserSelectChart
  }

  var body: some View {
    let palette = TokenHistoryChartPalette.app(colorScheme: colorScheme)

    VStack(spacing: 8) {
      TabView(selection: $selectedChart) {
        TokenDailyBarsChartView(
          matrix: matrix,
          selectedDate: selectedDate,
          palette: palette,
          animateUpdates: true,
          onSelectDate: onSelectDate
        )
        .padding(.horizontal, 12)
        .tag(TokenHistoryChartType.dailyBars)

        TokenHeatmapGridChartView(
          matrix: matrix,
          selectedDate: selectedDate,
          palette: palette,
          fixedWidth: nil,
          onSelectDate: onSelectDate
        )
        .padding(.horizontal, 12)
        .tag(TokenHistoryChartType.heatmap)
      }
      .tabViewStyle(.page(indexDisplayMode: .never)).accessibilityIdentifier("usage.charts")
      .frame(height: 140)

      // 图表分页指示器（支持点击切换，也可直观提示可左右滑动）
      HStack(spacing: 6) {
        ForEach(TokenHistoryChartType.allCases) { chart in
          let isActive = (chart == selectedChart)
          Capsule()
            .fill(isActive ? Color.primary.opacity(0.65) : Color.secondary.opacity(0.28))
            .frame(width: isActive ? 16 : 5, height: 5)
            .animation(.snappy(duration: 0.22), value: selectedChart)
            .contentShape(Rectangle().inset(by: -6))
            .accessibilityElement(children: .ignore).accessibilityLabel(chart.statusBarLabel)
            .accessibilityIdentifier("usage." + chart.rawValue)
            .onTapGesture {
              guard chart != selectedChart else { return }
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              withAnimation(.snappy(duration: 0.25)) {
                selectedChart = chart
              }
              onUserSelectChart(chart)
            }
        }
      }
      .padding(.bottom, 2)
    }
    .padding(.vertical, 12)
    .background(Color(uiColor: .secondarySystemGroupedBackground))
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
  }
}
