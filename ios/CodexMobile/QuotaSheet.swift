// Adapted from Multigravity's AccountQuotaSheet. See ../Multigravity-LICENSE.txt.
import SwiftUI

struct QuotaSheet: View {
  let device: Device
  let snapshot: Snapshot?
  let online: Bool
  @ObservedObject var store: QuotaStore
  let reconnect: () async -> Void
  @State private var history = false
  @State private var historyReport: TokenHistory?
  @State private var historyDate: String?
  @State private var cockpit: CockpitReport?
  @State private var loading = false
  @State private var failed = false
  @State private var guideExpanded = false
  @AppStorage("quota.hideLabels") private var hideLabels = false
  @AppStorage("home.quotaWindow") private var quotaWindow = QuotaWindowPreference.auto.rawValue
  @AppStorage("home.paceCursor") private var paceCursor = true

  private var windowPreference: QuotaWindowPreference {
    QuotaWindowPreference(rawValue: quotaWindow) ?? .auto
  }

  private var permitted: Bool { online && snapshot?.full == true }
  private var showBackups: Bool { permitted && snapshot?.cockpitQuotas == true }
  private var showHistory: Bool { permitted && snapshot?.usageHistory == true }
  private var namesAvailable: Bool {
    showBackups
      && (cockpit?.currentLabel != nil || cockpit?.backups.contains { $0.label != nil } == true)
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        if showHistory {
          Picker("用量", selection: $history) {
            Text("实时配额").tag(false)
            Text("Token 历史").tag(true)
          }.pickerStyle(.segmented).padding(.horizontal, 16).padding(.vertical, 10)
        }
        if showHistory && history {
          TokenHistoryPage(device: device, report: $historyReport, date: $historyDate)
        } else {
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
              if snapshot?.accountChanged == true {
                ContentUnavailableView(
                  "授权已暂停", systemImage: "person.crop.circle.badge.exclamationmark",
                  description: Text("请在电脑切回原 Codex 账号，或为当前账号重新授权。"))
              } else if !online {
                ContentUnavailableView(
                  "未连接共享桌面", systemImage: "desktopcomputer.trianglebadge.exclamationmark",
                  description: Text("请检查电脑上的 Codex 和 Modex 网关。"))
              } else if !permitted {
                ContentUnavailableView(
                  "已连接 \(device.displayName)", systemImage: "lock",
                  description: Text("账号配额需要在电脑的 Modex 网关授权全部对话。"))
              } else {
                currentAccount
                if showBackups { backupSection }
                if !showBackups || cockpit?.status != "available"
                  || cockpit?.backups.isEmpty == true
                {
                  cockpitGuide
                }
                if let refreshed = store.refreshed {
                  HStack(spacing: 4) {
                    Text("当前配额更新于")
                    Text(refreshed, style: .time).monospacedDigit()
                  }.font(.caption2).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.top, 4)
                }
              }
            }.padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 24)
          }.refreshable { await refresh() }
        }
      }
      .background(Color(uiColor: .systemGroupedBackground))
      .navigationTitle("账户与配额").navigationBarTitleDisplayMode(.inline)
      .onChange(of: showHistory) { _, allowed in
        if !allowed {
          history = false
          historyReport = nil
          historyDate = nil
        }
      }
      .toolbar {
        if (!history || !showHistory) && namesAvailable {
          ToolbarItem(placement: .topBarLeading) {
            Button {
              hideLabels.toggle()
            } label: {
              Image(systemName: hideLabels ? "eye.slash" : "eye")
                .foregroundStyle(.indigo)
            }
            .accessibilityLabel(hideLabels ? "显示脱敏账号" : "隐藏账号")
            .accessibilityIdentifier("quota.privacy")
          }
        }
        if (!history || !showHistory) && (permitted || !online) {
          ToolbarItem(placement: .topBarTrailing) {
            let isBusy = store.loading || loading
            Button {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              Task { await refresh() }
            } label: {
              if #available(iOS 18.0, *) {
                Image(systemName: "arrow.clockwise")
                  .font(.system(size: 15, weight: .semibold))
                  .foregroundStyle(.indigo)
                  .symbolEffect(.rotate.clockwise, isActive: isBusy)
              } else {
                Image(systemName: "arrow.clockwise")
                  .font(.system(size: 15, weight: .semibold))
                  .foregroundStyle(.indigo)
                  .rotationEffect(.degrees(isBusy ? 360 : 0))
                  .animation(
                    isBusy ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default,
                    value: isBusy
                  )
              }
            }
            .disabled(isBusy)
            .accessibilityLabel(isBusy ? "刷新中" : "刷新配额")
            .accessibilityIdentifier("quota.refresh")
          }
        }
      }
      .task(id: showBackups) {
        cockpit = nil
        failed = false
        if showBackups { await readCockpit() }
      }
      .task(id: permitted) {
        if permitted && !store.loading
          && (store.refreshed ?? .distantPast).timeIntervalSinceNow < -30
        {
          await store.refresh(device)
        }
      }
    }.modexPage()
  }

  private var cockpitGuide: some View {
    DisclosureGroup(isExpanded: $guideExpanded) {
      VStack(alignment: .leading, spacing: 9) {
        Text("在电脑上安装并打开 Cockpit Tools，在 Codex 分区添加备用账号。")
        if snapshot?.cockpitQuotas == nil {
          Text("请先更新电脑上的 Modex 网关。")
        }
        if !showBackups {
          Text("在网关的「已配对设备」中，给这台设备单独开启 Cockpit Tools 备用账号配额。")
        }
        Text("在电脑上刷新配额，回到这里下拉更新。手机只读取脱敏标识和缓存配额，账号管理仍在电脑上完成。")
        Link(destination: URL(string: "https://github.com/jlcodes99/cockpit-tools/releases")!) {
          Label("查看 Cockpit Tools 发布页", systemImage: "arrow.up.right.square").foregroundStyle(
            .indigo)
        }
      }.font(.footnote).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
    } label: {
      Label("接入 Cockpit Tools", systemImage: "person.2").font(.subheadline.weight(.medium))
    }
    .padding(14).background(
      Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15)
    )
    .accessibilityIdentifier("quota.guide")
  }

  @ViewBuilder private var currentAccount: some View {
    let activeTitle = Text("当前使用账号")
      .font(.footnote.weight(.medium))
      .foregroundStyle(.secondary)
    let isAuto = windowPreference == .auto
    let windowSelector = Menu {
      Section("顶栏显示窗口") {
        ForEach(QuotaWindowPreference.allCases) { option in
          Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            quotaWindow = option.rawValue
          } label: {
            if windowPreference == option {
              Label(option.title, systemImage: "checkmark")
            } else {
              Label(option.title, systemImage: option.iconName)
            }
          }
        }
      }
    } label: {
      HStack(spacing: 4) {
        Image(systemName: windowPreference.iconName)
          .font(.system(size: 9.5, weight: .semibold))
        Text(windowPreference.shortLabel)
          .font(.system(size: 10.5, weight: .semibold))
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
        Image(systemName: "chevron.down")
          .font(.system(size: 8.5, weight: .bold))
      }
      .foregroundStyle(isAuto ? Color.blue : Color.indigo)
      .padding(.horizontal, 8)
      .padding(.vertical, 3.5)
      .background(
        (isAuto ? Color.blue : Color.indigo).opacity(0.13),
        in: Capsule()
      )
    }
    .accessibilityLabel("顶栏显示窗口")
    .accessibilityIdentifier("quota.windowSelector")

    let inUsePill = HStack(spacing: 4) {
      Circle().fill(Color.blue).frame(width: 6, height: 6)
      Text("使用中")
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(.blue)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 3.5)
    .background(.blue.opacity(0.12), in: Capsule())

    ViewThatFits(in: .horizontal) {
      HStack(spacing: 6) {
        activeTitle.fixedSize(horizontal: true, vertical: false)
        Spacer(minLength: 4)
        windowSelector
        inUsePill
      }
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 6) {
          activeTitle
          Spacer(minLength: 4)
          inUsePill
        }
        HStack {
          Spacer(minLength: 0)
          windowSelector
        }
      }
    }
    .padding(.horizontal, 4)

    if let live = store.current {
      QuotaAccountCard(
        name: (!hideLabels && showBackups ? cockpit?.currentLabel : nil)
          ?? "Codex · \(device.displayName)",
        data: live, current: true, showPace: paceCursor)
    } else if let error = store.error {
      Label(error, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
    } else {
      ProgressView("正在读取当前配额…").font(.footnote)
        .frame(maxWidth: .infinity).padding(.vertical, 24)
    }
  }

  @ViewBuilder private var backupSection: some View {
    HStack {
      Text(cockpit?.status == "available" ? "备用账号 (\(cockpit?.backups.count ?? 0))" : "备用账号")
      Spacer()
      Text("Cockpit Tools").font(.caption)
    }.font(.footnote.weight(.medium)).foregroundStyle(.secondary)
      .padding(.horizontal, 4).padding(.top, 6)
    if let report = cockpit {
      switch report.status {
      case "available":
        if report.backups.isEmpty && report.partial != true {
          note("Cockpit Tools 中暂无其他 Codex 账号。")
        }
        ForEach(report.backups) { item in
          let prefix = hideLabels ? nil : item.label
          QuotaAccountCard(
            name: prefix.map { "\($0) · \(item.number)" } ?? "备用账号 \(item.number)",
            data: item.quotas, current: false, status: item.status, showPace: paceCursor)
        }
        if report.partial == true { note("部分账号或配额未能读取，请在电脑上检查 Cockpit Tools。") }
        if !report.backups.isEmpty {
          note("备用配额来自 Cockpit Tools 的本地缓存，更新可能需要一分钟。切换账号请在电脑上操作，并在网关重新授权。")
        }
      case "missing": note("电脑上未找到 Cockpit Tools 自带的命令行工具。")
      default: note("无法连接 Cockpit Tools，请在电脑上打开它，再下拉刷新。")
      }
    } else if failed {
      note("未能读取备用账号。请检查电脑上的网关权限和 Cockpit Tools。")
    } else {
      ProgressView().frame(maxWidth: .infinity).padding()
    }
  }
  private func note(_ message: String) -> some View {
    Text(message).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
  }

  @MainActor private func refresh() async {
    guard online else {
      await reconnect()
      return
    }
    guard permitted else { return }
    async let refreshLive: Void = store.refresh(device)
    if showBackups { await readCockpit() }
    await refreshLive
  }
  @MainActor private func readCockpit() async {
    guard !loading, showBackups else { return }
    loading = true
    defer { loading = false }
    do {
      let response = try await API.fetch(CockpitReport.self, device, "library?kind=cockpit")
      guard !Task.isCancelled else { return }
      cockpit = response
      failed = false
    } catch {
      if !Task.isCancelled {
        cockpit = nil
        failed = true
      }
    }
  }
}

private struct QuotaAccountCard: View {
  let name: String
  let data: Quotas
  let current: Bool
  var status = "available"
  var showPace = true
  @Environment(\.dynamicTypeSize) private var textSize
  private var badge: Color {
    switch data.plan {
    case "pro", "promax", "prolite": return .blue
    case "plus", "go": return .indigo
    case "team", "business", "enterprise": return .orange
    default: return .secondary
    }
  }
  private var statusText: String {
    switch status {
    case "failed": return "读取失败"
    case "stale": return "缓存已过期"
    case "available": return "缓存"
    default: return "暂无缓存"
    }
  }

  @ViewBuilder private func metrics(_ first: Quotas.Limit?, _ second: Quotas.Limit?) -> some View {
    let cells = [first, second].compactMap { $0 }
    if !cells.isEmpty {
      let cols = textSize.isAccessibilitySize ? 1 : cells.count
      LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: cols), spacing: 8
      ) {
        ForEach(cells.indices, id: \.self) { index in
          QuotaMetric(limit: cells[index], stale: status == "stale", showPace: showPace)
        }
      }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 7) {
        Text(name).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
        if let tier = data.planLabel {
          Text(tier.uppercased()).font(.system(size: 10, weight: .heavy)).foregroundStyle(badge)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(badge.opacity(0.13), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(badge.opacity(0.32), lineWidth: 0.5))
            .fixedSize()
        }
      }
      if data.spendLimited == true {
        Label("已达到费用上限", systemImage: "exclamationmark.circle")
          .font(.footnote).foregroundStyle(.orange)
      } else if data.ordinaryAllowed == false {
        Label("当前无法使用套餐内额度", systemImage: "exclamationmark.circle")
          .font(.footnote).foregroundStyle(.orange)
      }
      metrics(data.primary, data.secondary)
      if current && data.firstWindow == nil && (data.additional ?? []).isEmpty {
        Text("Codex 没有返回当前账号的配额窗口。").font(.footnote).foregroundStyle(.secondary)
      }
      ForEach(data.additional ?? []) { pool in
        HStack {
          Text("额外配额 \(pool.number)")
          if pool.spendLimited == true { Text("已达到费用上限").foregroundStyle(.orange) }
        }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
        metrics(pool.primary, pool.secondary)
      }
      if data.partial == true {
        Text("仅显示前 8 组额外配额").font(.caption).foregroundStyle(.secondary)
      }
      if let count = data.resets, count > 0 {
        Label("可用重置次数 \(count)", systemImage: "arrow.counterclockwise.circle")
          .font(.caption.weight(.medium)).foregroundStyle(.indigo)
      }
      if !current {
        HStack(spacing: 5) {
          Text(statusText)
          if let timestamp = data.updated, timestamp > 0 {
            Text("·")
            Text(
              Date(timeIntervalSince1970: Double(timestamp)),
              format: .dateTime.month().day().hour().minute())
          }
        }.font(.caption2).foregroundStyle(status == "available" ? Color.secondary : .orange)
      }
    }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
      .background(
        Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 15).stroke(
          current ? Color.blue.opacity(0.43) : .clear, lineWidth: 1))
  }
}

private struct QuotaMetric: View {
  let limit: Quotas.Limit
  let stale: Bool
  var showPace = true
  var body: some View {
    TimelineView(.periodic(from: .now, by: 60)) { context in
      let expired = limit.reset.map { $0 <= context.date } ?? false
      let tint = stale || expired ? Color.secondary : limit.tint
      let pace = (stale || expired || !showPace) ? nil : limit.pace(at: context.date)
      VStack(alignment: .leading, spacing: 7) {
        HStack(spacing: 4) {
          Text("Codex · \(limit.interval)")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
          Spacer(minLength: 0)
          Text("\(limit.remaining)%")
            .font(.system(size: 12.5, weight: .bold, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(tint)
            .accessibilityLabel("剩余 \(limit.remaining)%")
        }
        QuotaProgressBar(remainingPercent: limit.remaining, tint: tint, pace: pace, height: 6)
        if let resetText = expired ? "重置时间已过" : limit.compactResetText(at: context.date, includeClock: true) {
          Text(resetText)
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
        }
      }
      .padding(11)
      .background(
        Color(uiColor: .systemGroupedBackground),
        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 11, style: .continuous)
          .stroke(Color.primary.opacity(0.06), lineWidth: 0.5)
      )
    }
  }
}
