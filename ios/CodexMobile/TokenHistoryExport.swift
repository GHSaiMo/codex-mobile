// Report and poster interactions adapted from Multigravity's TokenHistoryShareCardView
// and TokenPosterShareSheet. See ../Multigravity-LICENSE.txt.
import Photos
import SwiftUI

enum TokenExportKind: String, Identifiable {
  case report, poster
  var id: Self { self }
  var title: String {
    self == .poster ? String(localized: "分享 Token 海报") : String(localized: "分享 Token 报告")
  }
}

private enum TokenTheme: String, CaseIterable, Identifiable {
  case dusk
  case day
  case night
  var id: Self { self }
  var title: String {
    switch self {
    case .dusk: return String(localized: "暮云")
    case .day: return String(localized: "晴空")
    case .night: return String(localized: "极夜")
    }
  }
  var scheme: ColorScheme { self == .day ? .light : .dark }
  var accent: Color {
    switch self {
    case .dusk: Color(red: 0.96, green: 0.74, blue: 0.34)
    case .day: Color(red: 0.16, green: 0.26, blue: 0.83)
    case .night: Color(red: 0.32, green: 0.92, blue: 0.85)
    }
  }
  var sky: [Color] {
    switch self {
    case .dusk:
      [
        Color(red: 0.06, green: 0.10, blue: 0.25),
        Color(red: 0.12, green: 0.31, blue: 0.52),
        Color(red: 0.86, green: 0.57, blue: 0.24),
      ]
    case .day:
      [
        Color(red: 0.97, green: 0.99, blue: 1),
        Color(red: 0.76, green: 0.87, blue: 1), Color(red: 0.48, green: 0.66, blue: 1),
      ]
    case .night:
      [
        Color(red: 0.014, green: 0.058, blue: 0.11),
        Color(red: 0.03, green: 0.18, blue: 0.29), Color(red: 0.17, green: 0.75, blue: 0.78),
      ]
    }
  }
}

// No host, pairing, email or raw account object is an input to this view.
struct TokenExportSheet: View {
  let kind: TokenExportKind
  let history: TokenHistory
  let date: String?
  let chart: TokenHistoryChartType
  @AppStorage("usage.exportTheme") private var theme: TokenTheme = .dusk
  @State private var saving = false
  @State private var saveError: String?

  var body: some View {
    NavigationStack {
      Group {
        if kind == .poster {
          GeometryReader { geo in
            let scale = max(
              0.1, min((geo.size.width - 32) / 380, (geo.size.height - 20) / 475, 1.08))
            TabView(selection: $theme) {
              ForEach(TokenTheme.allCases) { option in
                card(option).clipShape(RoundedRectangle(cornerRadius: 20))
                  .shadow(color: .black.opacity(0.18), radius: 14, y: 7)
                  .scaleEffect(scale).frame(width: 380 * scale, height: 475 * scale)
                  .tag(option)
              }
            }.tabViewStyle(.page(indexDisplayMode: .never))
          }
        } else {
          ScrollView {
            if let preview = rendered(scale: 2) {
              Image(uiImage: preview).resizable().scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 18)
                .accessibilityLabel("Modex 用量报告预览")
            } else {
              ContentUnavailableView("无法生成报告", systemImage: "photo.badge.exclamationmark")
            }
          }
        }
      }
      .background(Color(uiColor: .systemGroupedBackground))
      .navigationTitle(kind.title).navigationBarTitleDisplayMode(.inline)
      .safeAreaInset(edge: .bottom) { themes }
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button {
            Task { await save() }
          } label: {
            if saving {
              ProgressView().controlSize(.small)
            } else {
              Image(systemName: "square.and.arrow.down")
            }
          }.accessibilityLabel("保存到相册").accessibilityIdentifier("usage.save").disabled(saving)
        }
        ToolbarItem(placement: .topBarTrailing) {
          ShareDocumentButton(name: kind == .poster ? "Modex-Poster.png" : "Modex-Report.png") {
            rendered(scale: 3)?.pngData()
          }.disabled(saving)
        }
      }
      .alert(
        "无法保存图片",
        isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })
      ) {
        Button("好", role: .cancel) {}
      } message: {
        Text(saveError ?? "")
      }
    }
  }

  @ViewBuilder private var themes: some View {
    if kind == .poster {
      HStack(spacing: 3) {
        ForEach(TokenTheme.allCases) { option in
          Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.snappy) { theme = option }
          } label: {
            HStack(spacing: 5) {
              Circle().fill(option.accent).frame(width: 7, height: 7)
              Text(option.title).font(
                .system(size: 13, weight: option == theme ? .semibold : .medium))
            }.padding(.horizontal, 13).frame(height: 36)
              .background(Color.primary.opacity(option == theme ? 0.1 : 0), in: Capsule())
          }.buttonStyle(.plain).accessibilityAddTraits(option == theme ? .isSelected : [])
        }
      }.padding(4).mgyGlassCapsule().padding(.bottom, 10)
    } else {
      HStack {
        Menu {
          Picker("报告配色", selection: $theme) {
            ForEach(TokenTheme.allCases) { Text($0.title).tag($0) }
          }
        } label: {
          HStack(spacing: 7) {
            HStack(spacing: -3) {
              ForEach(0..<3, id: \.self) { index in
                Circle().fill(theme.sky[index]).frame(width: 13, height: 13).overlay(
                  Circle().stroke(Color.secondary.opacity(0.25)))
              }
            }
            Text(theme.title).font(.subheadline.weight(.semibold))
            Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold))
          }.padding(.horizontal, 14).frame(height: 44)
        }.buttonStyle(.plain).mgyGlassCapsule().accessibilityIdentifier("usage.theme")
          .onChange(of: theme) { _, _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
          }
        Spacer()
      }.padding(.horizontal, 16).padding(.bottom, 8)
    }
  }

  private func card(_ option: TokenTheme) -> some View {
    TokenExportCard(kind: kind, history: history, date: date, chart: chart, theme: option)
      .environment(\.colorScheme, option.scheme)
      .environment(\.dynamicTypeSize, .medium)
  }
  @MainActor private func rendered(scale: CGFloat) -> UIImage? {
    let renderer = ImageRenderer(content: card(theme))
    renderer.scale = scale
    renderer.isOpaque = true
    return renderer.uiImage
  }

  @MainActor private func save() async {
    guard !saving else { return }
    saving = true
    defer { saving = false }
    guard let png = rendered(scale: 3)?.pngData() else {
      saveError = String(localized: "无法生成图片，请稍后重试。")
      return
    }
    let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
    guard !Task.isCancelled else { return }
    guard status == .authorized || status == .limited else {
      saveError = String(localized: "请在系统设置中允许 Modex 添加照片，或点右上角分享以保存到文件。")
      return
    }
    do {
      try await PHPhotoLibrary.shared().performChanges {
        PHAssetCreationRequest.forAsset().addResource(with: .photo, data: png, options: nil)
      }
      CopiedHUD.show(String(localized: "已保存到相册"))
    } catch {
      saveError = String(localized: "未能保存到相册，请检查可用空间。")
    }
  }
}

private struct TokenExportCard: View {
  let kind: TokenExportKind
  let history: TokenHistory
  let date: String?
  let chart: TokenHistoryChartType
  let theme: TokenTheme
  var selected: DailyTokenRecord? {
    history.dailyUsageBuckets.first { $0.date == date } ?? history.dailyUsageBuckets.last
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(spacing: 8) {
        Image("AppLogo").resizable().frame(width: 30, height: 30).clipShape(
          RoundedRectangle(cornerRadius: 8))
        Text("Modex").font(.system(size: 18, weight: .heavy))
        Spacer()
        Text(kind == .poster ? "CODEX  /  ACTIVITY" : "CODEX  /  TOKEN REPORT")
          .font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(theme.accent)
      }
      hero
      HStack(spacing: 10) {
        metric("近 7 日", history.thisWeekTotal.map(TokenHistory.compact))
        metric("单日峰值", history.summary.peakDailyTokens.map(TokenHistory.compact))
        metric(
          "记录中活跃日",
          history.dailyUsageBuckets.isEmpty
            ? nil : String(localized: "\(history.dailyUsageBuckets.filter { $0.total > 0 }.count) 天"))
      }
      if kind == .poster {
        Spacer(minLength: 0)
      } else {
        if !history.dailyUsageBuckets.isEmpty {
          graph
          if let selected {
            HStack {
              Text("\(selected.date) 用量").font(.system(size: 13, weight: .medium))
              Spacer()
              Text(selected.total.formatted()).lineLimit(1).minimumScaleFactor(0.6)
                .font(.system(size: 16, weight: .bold, design: .monospaced)).foregroundStyle(
                  theme.accent)
            }
          }
        }
        if let streak = history.summary.currentStreakDays {
          Label("连续活跃 \(streak) 天", systemImage: "flame.fill").font(
            .system(size: 13, weight: .semibold))
        }
        Divider()
      }
      HStack {
        if let first = history.dailyUsageBuckets.first, let last = history.dailyUsageBuckets.last {
          Text("记录  \(first.date) – \(last.date)")
        }
        Spacer()
        Text("modex.page").bold()
      }.font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundStyle(
        .primary.opacity(0.8))
    }.padding(24).frame(width: 380, height: kind == .poster ? 475 : nil)
      .background {
        LinearGradient(
          colors: theme.sky, startPoint: .top,
          endPoint: kind == .poster ? UnitPoint(x: 0.5, y: 0.8) : UnitPoint(x: 1, y: 2))
        if kind == .poster { CloudLandscape(theme: theme) }
      }.clipped()
  }

  private var hero: some View {
    VStack(alignment: .leading, spacing: 2) {
      Group {
        if history.summary.lifetimeTokens == nil {
          Text("\(selected?.date ?? "") 用量")
        } else {
          Text("累计总 Token")
        }
      }
      .font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
      if let total = history.summary.lifetimeTokens ?? selected?.total {
        Text(TokenHistory.compact(total)).font(.system(size: 55, weight: .heavy, design: .rounded))
          .lineLimit(1).minimumScaleFactor(0.58)
      }
    }
  }
  private func metric(_ title: LocalizedStringKey, _ value: String?) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(value ?? "—").font(.system(size: 16, weight: .bold, design: .rounded)).lineLimit(1)
        .minimumScaleFactor(0.65)
      Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
  private var graph: some View {
    let palette = TokenHistoryChartPalette(
      primaryText: .primary, secondaryText: .secondary, accent: theme.accent,
      emptyCell: .secondary.opacity(0.12), gridLine: .secondary.opacity(0.2),
      isDark: theme.scheme == .dark)
    return Group {
      if chart == .heatmap {
        TokenHeatmapGridChartView(
          matrix: history.dailyUsageBuckets, selectedDate: date, palette: palette, fixedWidth: 304)
      } else {
        TokenDailyBarsChartView(
          matrix: history.dailyUsageBuckets, selectedDate: date, palette: palette)
      }
    }.padding(14).background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
  }
}

// Decorative clouds stay independent of the account data.
private struct CloudLandscape: View {
  let theme: TokenTheme
  var body: some View {
    Canvas { context, size in
      let width = size.width
      let height = size.height
      let center = CGPoint(x: width * 0.69, y: height * 0.66)
      let glow = Path(
        ellipseIn: CGRect(x: center.x - 138, y: center.y - 138, width: 276, height: 276))
      context.fill(
        glow,
        with: .radialGradient(
          Gradient(colors: [.white.opacity(0.54), .clear]), center: center, startRadius: 0,
          endRadius: 138))
      context.fill(
        Path(ellipseIn: CGRect(x: center.x - 40, y: center.y - 40, width: 80, height: 80)),
        with: .color(.white.opacity(0.9)))
      for layer in 0..<4 {
        let y = height * 0.67 + CGFloat(layer) * 32
        var bank = Path()
        bank.move(to: CGPoint(x: -60, y: height))
        bank.addLine(to: CGPoint(x: -60, y: y))
        for i in 0..<7 {
          let x = -60 + CGFloat(i) * 80
          let crest = y - (i % 3 == layer % 3 ? 68 : 28)
          bank.addCurve(
            to: CGPoint(x: x + 80, y: y),
            control1: CGPoint(x: x + 10, y: crest), control2: CGPoint(x: x + 66, y: crest - 4))
        }
        bank.addLine(to: CGPoint(x: width + 120, y: height))
        bank.closeSubpath()
        let tone = theme.sky[1 - layer / 2]
        context.fill(
          bank,
          with: .linearGradient(
            Gradient(colors: [tone.opacity(0.7), tone]), startPoint: CGPoint(x: 0, y: y - 50),
            endPoint: CGPoint(x: 0, y: y + 48)))
      }
    }
  }
}
