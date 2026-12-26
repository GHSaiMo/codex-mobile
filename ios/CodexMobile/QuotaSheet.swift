// Adapted from Multigravity's AccountQuotaSheet. See ../Multigravity-LICENSE.txt.
import SwiftUI

struct QuotaSheet: View {
  private struct PendingAccountSwitch: Identifiable {
    let id: String
    let displayName: String
    let workspace: String?
    let switchHandle: String
    let isNativeSilent: Bool
  }

  private struct StatusBanner: Equatable {
    let message: String
    let isPositive: Bool
  }

  private struct ResolvedCockpitBackup: Identifiable {
    let account: CockpitReport.Account
    let effectiveHandle: String?
    let isNativeSilent: Bool
    var id: Int { account.id }
  }

  @Environment(\.colorScheme) private var colorScheme
  let device: Device
  let snapshot: Snapshot?
  let online: Bool
  @ObservedObject var store: QuotaStore
  let reconnect: () async -> Void

  @State private var history = false
  @State private var historyReport: TokenHistory?
  @State private var historyDate: String?
  @State private var guideExpanded = false

  @State private var pendingSwitch: PendingAccountSwitch?
  @State private var switchingHandle: String?
  @State private var actionErrorTitle = String(localized: "操作失败")
  @State private var actionErrorMessage: String?

  @State private var showResetConfirm = false
  @State private var claimingReset = false
  @State private var resetClaimError: String?
  @State private var statusBanner: StatusBanner?

  @AppStorage("quota.maskEmail") private var maskEmails = false
  @AppStorage("home.quotaWindow") private var quotaWindow = QuotaWindowPreference.auto.rawValue
  @AppStorage("home.paceCursor") private var paceCursor = true

  private var windowPreference: QuotaWindowPreference {
    QuotaWindowPreference(rawValue: quotaWindow) ?? .auto
  }

  private var permitted: Bool { online && snapshot?.full == true }
  private var showBackups: Bool { permitted && snapshot?.cockpitQuotas == true }
  private var showHistory: Bool { permitted && snapshot?.usageHistory == true }
  private var canSwitchAccount: Bool { permitted && snapshot?.accountSwitch == true }
  private var canRedeemReset: Bool { permitted && snapshot?.resetCredit == true }
  private var canReadSessions: Bool {
    permitted && (snapshot?.accountSwitch == true || snapshot?.cockpitQuotas == true)
  }

  private var activeRunningCount: Int {
    snapshot?.chats.filter(\.active).count ?? 0
  }

  private var hasActiveThreads: Bool {
    activeRunningCount > 0
  }

  private var currentNativeSession: NativeSessionAccount? {
    store.sessionsReport?.sessions.first(where: { $0.current })
  }

  private func normalizedLabel(_ raw: String?) -> String? {
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
      !raw.isEmpty
    else { return nil }
    return raw
  }

  private var deduplicatedAccounts:
    (nativeSessions: [NativeSessionAccount], cockpitBackups: [ResolvedCockpitBackup])
  {
    let nonCurrentNative = (store.sessionsReport?.sessions ?? []).filter { !$0.current }
    let currentCockpitNorm = normalizedLabel(store.cockpit?.currentLabel)
    let rawCockpit =
      (showBackups && store.cockpit?.status == "available") ? (store.cockpit?.backups ?? []) : []

    // Count masked labels among non-current native sessions. Only merge a native session onto a
    // Cockpit card when the label uniquely identifies a single native entry (so multi-workspace
    // sessions sharing one email remain individually selectable).
    var nativeLabelCounts: [String: Int] = [:]
    for session in nonCurrentNative {
      if let norm = normalizedLabel(session.label) {
        nativeLabelCounts[norm, default: 0] += 1
      }
    }

    var mergedNativeIDs = Set<String>()
    var resolvedCockpit: [ResolvedCockpitBackup] = []
    resolvedCockpit.reserveCapacity(rawCockpit.count)

    for backup in rawCockpit {
      let norm = normalizedLabel(backup.label)
      if let norm, let currentCockpitNorm, norm == currentCockpitNorm {
        continue
      }
      if let norm, nativeLabelCounts[norm] == 1,
        let matchedNative = nonCurrentNative.first(where: { normalizedLabel($0.label) == norm })
      {
        mergedNativeIDs.insert(matchedNative.id)
        if let nativeHandle = matchedNative.switchHandle, !nativeHandle.isEmpty {
          resolvedCockpit.append(
            ResolvedCockpitBackup(
              account: backup,
              effectiveHandle: nativeHandle,
              isNativeSilent: true
            )
          )
        } else {
          resolvedCockpit.append(
            ResolvedCockpitBackup(
              account: backup,
              effectiveHandle: backup.switchHandle,
              isNativeSilent: false
            )
          )
        }
      } else {
        resolvedCockpit.append(
          ResolvedCockpitBackup(
            account: backup,
            effectiveHandle: backup.switchHandle,
            isNativeSilent: false
          )
        )
      }
    }

    let standaloneNative = nonCurrentNative.filter { !mergedNativeIDs.contains($0.id) }
    return (standaloneNative, resolvedCockpit)
  }

  private func displayEmail(_ raw: String) -> String {
    guard maskEmails else { return raw }
    return Self.maskEmail(raw)
  }

  private static func maskEmail(_ email: String) -> String {
    let parts = email.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2 else { return email }
    let local = String(parts[0])
    let domain = String(parts[1])

    func maskPart(_ str: String) -> String {
      let chars = Array(str)
      guard !chars.isEmpty else { return "" }
      if chars.count == 1 { return String(chars[0]) + "*" }
      if chars.count == 2 { return String(chars[0]) + "*" + String(chars[1]) }
      return String(chars[0]) + String(repeating: "*", count: min(chars.count - 2, 6))
        + String(chars[chars.count - 1])
    }

    if let dotIdx = domain.lastIndex(of: ".") {
      let domainName = String(domain[..<dotIdx])
      let domainExt = String(domain[dotIdx...])
      return "\(maskPart(local))@\(maskPart(domainName))\(domainExt)"
    }
    return "\(maskPart(local))@\(maskPart(domain))"
  }

  private var namesAvailable: Bool {
    let hasCurrentEmail = !(store.current?.email ?? "").isEmpty
    let hasCockpitLabels =
      showBackups
      && (store.cockpit?.currentLabel != nil
        || store.cockpit?.backups.contains { $0.label != nil } == true)
    let hasSessionLabels =
      canReadSessions
      && (store.sessionsReport?.sessions.contains { $0.label != nil } == true)
    return hasCurrentEmail || hasCockpitLabels || hasSessionLabels
  }

  private var resolvedCurrentAccountName: String {
    let rawEmail: String? = {
      if let liveEmail = store.current?.email, !liveEmail.isEmpty {
        return liveEmail
      }
      if showBackups, let label = store.cockpit?.currentLabel, !label.isEmpty {
        return label
      }
      if let nativeLabel = currentNativeSession?.label, !nativeLabel.isEmpty {
        return nativeLabel
      }
      return nil
    }()
    if let rawEmail {
      let shown = displayEmail(rawEmail)
      if let ws = currentNativeSession?.workspace, !ws.isEmpty {
        return "\(shown) · \(ws)"
      }
      return shown
    }
    return "Codex · \(device.displayName)"
  }

  var body: some View {
    let combined = deduplicatedAccounts
    let hasSwitchableEntry =
      combined.nativeSessions.contains { !($0.switchHandle ?? "").isEmpty }
      || combined.cockpitBackups.contains { !($0.effectiveHandle ?? "").isEmpty }
    let hasOtherAccounts = !combined.nativeSessions.isEmpty || !combined.cockpitBackups.isEmpty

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
                  "账号已切换", systemImage: "person.crop.circle.badge.exclamationmark",
                  description: Text("请下拉刷新以同步新账号，或更新电脑上的 Modex 网关。"))
              } else if !online {
                ContentUnavailableView(
                  "未连接共享桌面", systemImage: "desktopcomputer.trianglebadge.exclamationmark",
                  description: Text("请检查电脑上的 Codex 和 Modex 网关。"))
              } else if !permitted {
                ContentUnavailableView(
                  "已连接 \(device.displayName)", systemImage: "desktopcomputer",
                  description: Text("请更新电脑上的 Modex 网关以查看账号配额。"))
              } else {
                if let banner = statusBanner {
                  feedbackBanner(banner)
                }
                currentAccount
                if !combined.nativeSessions.isEmpty {
                  nativeSessionsSection(combined.nativeSessions)
                }
                if showBackups {
                  backupSection(combined.cockpitBackups)
                }
                if canSwitchAccount && hasActiveThreads && hasSwitchableEntry {
                  activeThreadsSwitchNotice
                } else if !canSwitchAccount && hasOtherAccounts {
                  note("请更新至最新版 Modex 网关以自动启用手机端一键切号。")
                }
                if !showBackups || store.cockpit?.status != "available"
                  || store.cockpit?.backups.isEmpty == true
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
              maskEmails.toggle()
            } label: {
              Image(systemName: maskEmails ? "eye.slash.fill" : "eye")
                .foregroundStyle(maskEmails ? Color.indigo : Color.secondary)
            }
            .accessibilityLabel(maskEmails ? "显示完整邮箱" : "隐藏邮箱")
            .accessibilityIdentifier("quota.privacy")
          }
        }
        if (!history || !showHistory) && (permitted || !online) {
          ToolbarItem(placement: .topBarTrailing) {
            let isBusy = store.loading || store.cockpitLoading || store.sessionsLoading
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
            .disabled(isBusy || switchingHandle != nil || claimingReset)
            .accessibilityLabel(isBusy ? "刷新中" : "刷新配额")
            .accessibilityIdentifier("quota.refresh")
          }
        }
      }
      .task(id: "\(device.id)|\(showBackups)") {
        if showBackups {
          await store.loadCockpit(device, liveRefresh: false)
        } else {
          store.clearCockpit()
        }
      }
      .task(id: "\(device.id)|\(canReadSessions)") {
        if canReadSessions {
          await store.loadSessions(device)
        } else {
          store.clearSessions()
        }
      }
      .task(id: "\(device.id)|\(permitted)") {
        if permitted && !store.loading
          && (store.refreshed ?? .distantPast).timeIntervalSinceNow < -30
        {
          await store.refresh(device)
        }
      }
      .confirmationDialog(
        pendingSwitch?.isNativeSilent == true ? "确认静默切换账号" : "确认切换备用账号",
        isPresented: Binding(
          get: { pendingSwitch != nil },
          set: { if !$0 { pendingSwitch = nil } }
        ),
        titleVisibility: .visible,
        presenting: pendingSwitch
      ) { target in
        Button(
          target.isNativeSilent
            ? "静默切换（不重启桌面 Codex）"
            : "切换并重启桌面 Codex（Cockpit）"
        ) {
          pendingSwitch = nil
          Task { await performSwitch(target) }
        }
        Button("取消", role: .cancel) {
          pendingSwitch = nil
        }
      } message: { target in
        let workspaceSuffix = target.workspace.map { String(localized: "（\($0)）") } ?? ""
        if target.isNativeSilent {
          Text(
            "将立即静默切换至 \(target.displayName)\(workspaceSuffix)，不会关闭或重启电脑上的 Codex 桌面端。切换完成后会自动刷新配额与会话列表。"
          )
        } else {
          Text(
            "将通过 Cockpit Tools 切换至 \(target.displayName) 并重启电脑上的 Codex 桌面端（预计 5–15 秒）。完成后将自动刷新配额。"
          )
        }
      }
      .alert(
        actionErrorTitle,
        isPresented: Binding(
          get: { actionErrorMessage != nil },
          set: { if !$0 { actionErrorMessage = nil } }
        )
      ) {
        Button("知道了", role: .cancel) { actionErrorMessage = nil }
      } message: {
        Text(actionErrorMessage ?? "")
      }
      .overlay {
        if showResetConfirm, let live = store.current, let resets = live.resets, resets > 0 {
          resetCreditConfirmOverlay(live: live, count: resets)
        }
      }
    }.modexPage()
  }

  private func feedbackBanner(_ banner: StatusBanner) -> some View {
    let accent: Color = banner.isPositive ? .green : .orange
    return HStack(spacing: 8) {
      Image(
        systemName: banner.isPositive ? "checkmark.circle.fill" : "info.circle.fill"
      )
      .font(.system(size: 14, weight: .semibold))
      Text(banner.message)
        .font(.system(size: 12.5, weight: .medium))
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 4)
      Button {
        withAnimation(.easeOut(duration: 0.2)) { statusBanner = nil }
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: 11, weight: .bold))
          .padding(4)
      }
      .buttonStyle(.plain)
    }
    .foregroundStyle(accent)
    .padding(.horizontal, 12)
    .padding(.vertical, 9)
    .background(
      RoundedRectangle(cornerRadius: 11, style: .continuous)
        .fill(accent.opacity(colorScheme == .dark ? 0.14 : 0.10))
    )
    .overlay(
      RoundedRectangle(cornerRadius: 11, style: .continuous)
        .stroke(accent.opacity(0.32), lineWidth: 0.8)
    )
    .transition(.opacity.combined(with: .move(edge: .top)))
  }

  private var activeThreadsSwitchNotice: some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: "pause.circle.fill")
        .font(.system(size: 13.5, weight: .semibold))
        .foregroundStyle(.orange)
        .padding(.top, 1)
      Text("当前有 \(activeRunningCount) 个对话正在运行，为避免中断桌面端任务已暂停切号；任务完成后即可一键切换。")
        .font(.footnote)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(12)
    .background(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .fill(Color.orange.opacity(colorScheme == .dark ? 0.12 : 0.08))
    )
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .stroke(Color.orange.opacity(0.28), lineWidth: 0.75)
    )
  }

  private var cockpitGuide: some View {
    DisclosureGroup(isExpanded: $guideExpanded) {
      VStack(alignment: .leading, spacing: 9) {
        Text("在电脑上安装并打开 Cockpit Tools，在 Codex 分区添加备用账号。")
        if snapshot?.cockpitQuotas == nil || !showBackups || !canSwitchAccount {
          Text("请更新至最新版 Modex 网关以自动启用备用账号配额与一键切换。")
        }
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
        name: resolvedCurrentAccountName,
        data: live,
        current: true,
        showPace: paceCursor,
        canRedeemReset: canRedeemReset,
        claimingReset: claimingReset,
        onTapRedeemReset: {
          resetClaimError = nil
          withAnimation(.easeOut(duration: 0.18)) {
            showResetConfirm = true
          }
        }
      )
    } else if let error = store.error {
      Label(error, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
    } else {
      ProgressView("正在读取当前配额…").font(.footnote)
        .frame(maxWidth: .infinity).padding(.vertical, 24)
    }
  }

  @ViewBuilder
  private func nativeSessionsSection(_ sessions: [NativeSessionAccount]) -> some View {
    HStack {
      Text("已登录会话 (\(sessions.count))")
      Spacer()
      HStack(spacing: 4) {
        Image(systemName: "bolt.horizontal.fill")
          .font(.system(size: 10, weight: .semibold))
        Text("静默切换")
      }
      .font(.caption.weight(.medium))
      .foregroundStyle(.teal)
    }
    .font(.footnote.weight(.medium))
    .foregroundStyle(.secondary)
    .padding(.horizontal, 4)
    .padding(.top, 6)

    ForEach(sessions) { session in
      let displayName: String = {
        if let label = session.label, !label.isEmpty {
          return displayEmail(label)
        }
        return String(localized: "已登录账号 \(session.number)")
      }()
      let handle = session.switchHandle
      let showButton = canSwitchAccount && !(handle ?? "").isEmpty
      let isSwitchingThis = handle != nil && switchingHandle == handle

      HStack(spacing: 10) {
        ZStack {
          RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(Color.teal.opacity(0.14))
            .frame(width: 34, height: 34)
          Image(
            systemName: session.kind == "workspace"
              ? "building.2.fill" : "person.crop.circle.fill"
          )
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(.teal)
        }

        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 6) {
            Text(displayName)
              .font(.system(size: 14.5, weight: .semibold))
              .foregroundStyle(.primary)
              .lineLimit(2)
              .fixedSize(horizontal: false, vertical: true)
              .multilineTextAlignment(.leading)
            if let badge = session.displayKindLabel {
              Text(badge)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.teal)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.teal.opacity(0.12), in: Capsule())
                .fixedSize()
            }
          }
          HStack(spacing: 5) {
            if let ws = session.workspace, !ws.isEmpty {
              Text(ws)
                .lineLimit(1)
              Text("·")
            }
            Text("静默切换，不重启桌面 Codex")
              .lineLimit(1)
          }
          .font(.caption)
          .foregroundStyle(.secondary)
        }

        Spacer(minLength: 6)

        if showButton, let handle {
          switchPillButton(
            isSwitching: isSwitchingThis,
            disabled: hasActiveThreads || switchingHandle != nil || claimingReset,
            tint: .teal
          ) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            pendingSwitch = PendingAccountSwitch(
              id: session.id,
              displayName: displayName,
              workspace: session.workspace,
              switchHandle: handle,
              isNativeSilent: true
            )
          }
        }
      }
      .padding(12)
      .background(
        Color(uiColor: .secondarySystemGroupedBackground),
        in: RoundedRectangle(cornerRadius: 15, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 15, style: .continuous)
          .stroke(Color.primary.opacity(0.06), lineWidth: 0.5)
      )
    }
  }

  @ViewBuilder
  private func backupSection(_ resolvedBackups: [ResolvedCockpitBackup]) -> some View {
    HStack(spacing: 8) {
      Text(
        store.cockpit?.status == "available"
          ? "备用账号 (\(resolvedBackups.count))" : "备用账号"
      )
      Spacer()
      if store.cockpit?.status == "available" {
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          Task { await performLiveCockpitRefresh() }
        } label: {
          HStack(spacing: 4) {
            if store.cockpitRefreshingLive {
              ProgressView()
                .controlSize(.mini)
                .tint(.indigo)
            } else {
              Image(systemName: "arrow.trianglehead.2.clockwise")
                .font(.system(size: 10, weight: .semibold))
            }
            Text(store.cockpitRefreshingLive ? "刷新中" : "实时刷新")
              .font(.system(size: 11, weight: .semibold))
          }
          .foregroundStyle(.indigo)
          .padding(.horizontal, 8)
          .padding(.vertical, 3.5)
          .background(Color.indigo.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(store.cockpitLoading || switchingHandle != nil)
        .accessibilityIdentifier("quota.cockpitLiveRefresh")
      }
      Text("Cockpit Tools").font(.caption)
    }
    .font(.footnote.weight(.medium))
    .foregroundStyle(.secondary)
    .padding(.horizontal, 4)
    .padding(.top, 6)

    if let report = store.cockpit {
      switch report.status {
      case "available":
        if resolvedBackups.isEmpty && report.partial != true {
          note("Cockpit Tools 中暂无其他 Codex 账号。")
        }
        ForEach(resolvedBackups) { entry in
          let item = entry.account
          let shownLabel = item.label.flatMap { $0.isEmpty ? nil : displayEmail($0) }
          let cardTitle = shownLabel ?? String(localized: "备用账号 \(item.number)")
          let handle = entry.effectiveHandle
          let canSwitchThis = canSwitchAccount && !(handle ?? "").isEmpty
          QuotaAccountCard(
            name: cardTitle,
            data: item.quotas,
            current: false,
            status: item.status,
            showPace: paceCursor,
            isNativeSilentSwitch: entry.isNativeSilent,
            canSwitch: canSwitchThis,
            isSwitching: handle != nil && switchingHandle == handle,
            switchDisabled: hasActiveThreads || switchingHandle != nil || claimingReset,
            onTapSwitch: canSwitchThis && handle != nil
              ? {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                pendingSwitch = PendingAccountSwitch(
                  id: "cockpit-\(item.number)",
                  displayName: cardTitle,
                  workspace: nil,
                  switchHandle: handle!,
                  isNativeSilent: entry.isNativeSilent
                )
              } : nil
          )
        }
        if report.partial == true { note("部分账号或配额未能读取，请在电脑上检查 Cockpit Tools。") }
        if !resolvedBackups.isEmpty && !canSwitchAccount {
          note("备用配额来自 Cockpit Tools，点击上方「实时刷新」可拉取最新数据。")
        }
      case "missing":
        note("电脑上未找到 Cockpit Tools 自带的命令行工具。")
      default:
        note("无法连接 Cockpit Tools，请在电脑上打开它，再下拉刷新。")
      }
    } else if store.cockpitFailed {
      note("未能读取备用账号。请检查电脑上的 Cockpit Tools 与 Modex 网关。")
    } else {
      ProgressView().frame(maxWidth: .infinity).padding()
    }
  }

  private func switchPillButton(
    isSwitching: Bool, disabled: Bool, tint: Color, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      if isSwitching {
        ProgressView()
          .controlSize(.mini)
          .tint(.white)
          .frame(width: 46, height: 24)
          .background(tint.opacity(0.75), in: Capsule())
      } else {
        Text("切换")
          .font(.system(size: 11.5, weight: .semibold))
          .foregroundStyle(.white)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
          .padding(.horizontal, 11)
          .padding(.vertical, 5)
          .background(tint.opacity(disabled ? 0.36 : 1.0), in: Capsule())
      }
    }
    .buttonStyle(.plain)
    .disabled(disabled)
  }

  @ViewBuilder
  private func resetCreditConfirmOverlay(live: Quotas, count: Int) -> some View {
    let isDark = colorScheme == .dark
    let earliest = live.earliestExpiringResetCredit
    let expiringSoon = earliest?.isExpiringSoon() == true
    let accentColor: Color = expiringSoon ? .orange : .teal
    let expireClause = earliest?.formattedExpireLabel().map { String(localized: "（最早 \($0)）") } ?? ""
    let remainingAfter = max(0, count - 1)
    let remText =
      remainingAfter > 0
      ? String(localized: "核销后剩余 \(remainingAfter) 张。") : String(localized: "核销后无剩余重置券。")

    ZStack {
      Color.black.opacity(0.46)
        .ignoresSafeArea()
        .onTapGesture {
          if !claimingReset {
            withAnimation(.easeOut(duration: 0.16)) {
              showResetConfirm = false
              resetClaimError = nil
            }
          }
        }

      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 8) {
          Image(systemName: "arrow.counterclockwise.circle.fill")
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(accentColor)
          Text("使用 1 张额度重置券？")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.primary)
        }

        Text("将静默消耗 1 张额度重置券\(expireClause)，立即刷新当前账号的限额窗口，不会弹窗也不会重启电脑端 Codex。\(remText)")
          .font(.system(size: 13.5))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)

        if live.hasQuotaToSpare {
          HStack(alignment: .top, spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
              .font(.system(size: 13))
              .foregroundStyle(.orange)
              .padding(.top, 1)
            Text("当前仍有 ≥20% 剩余额度，核销后未用完的额度不会结转。")
              .font(.system(size: 12.5, weight: .medium))
              .foregroundStyle(.orange)
              .fixedSize(horizontal: false, vertical: true)
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 8)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
              .fill(Color.orange.opacity(isDark ? 0.14 : 0.10))
          )
          .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
              .stroke(Color.orange.opacity(0.36), lineWidth: 0.8)
          )
        }

        if let err = resetClaimError {
          Text(err)
            .font(.system(size: 12.5))
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
              RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.red.opacity(0.10))
            )
            .overlay(
              RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(Color.red.opacity(0.30), lineWidth: 0.8)
            )
        }

        HStack(spacing: 10) {
          Button {
            withAnimation(.easeOut(duration: 0.16)) {
              showResetConfirm = false
              resetClaimError = nil
            }
          } label: {
            Text("取消")
              .font(.system(size: 14, weight: .semibold))
              .foregroundStyle(.primary)
              .frame(maxWidth: .infinity)
              .padding(.vertical, 10)
              .background(Color(uiColor: .tertiarySystemFill))
              .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
          }
          .buttonStyle(.plain)
          .disabled(claimingReset)

          Button {
            Task { await performConsumeResetCredit() }
          } label: {
            HStack(spacing: 6) {
              if claimingReset {
                ProgressView()
                  .tint(.white)
                  .scaleEffect(0.8)
              }
              Text(claimingReset ? "重置中…" : "确认重置")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(accentColor.opacity(claimingReset ? 0.65 : 1.0))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
          }
          .buttonStyle(.plain)
          .disabled(claimingReset)
        }
        .padding(.top, 2)
      }
      .padding(18)
      .background(
        RoundedRectangle(cornerRadius: 16, style: .continuous)
          .fill(Color(uiColor: .secondarySystemGroupedBackground))
          .shadow(color: Color.black.opacity(0.28), radius: 20, x: 0, y: 8)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 16, style: .continuous)
          .stroke(Color.primary.opacity(0.10), lineWidth: 0.7)
      )
      .padding(.horizontal, 24)
    }
    .transition(.opacity)
  }

  private func note(_ message: LocalizedStringKey) -> some View {
    Text(message).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
  }

  @MainActor
  private func refresh() async {
    guard online else {
      await reconnect()
      return
    }
    guard permitted else { return }
    async let refreshLive: Void = store.refresh(device)
    async let refreshSessions: Void = canReadSessions ? store.loadSessions(device) : ()
    async let refreshCockpit: CockpitReport? =
      showBackups ? store.loadCockpit(device, liveRefresh: false) : nil
    _ = await (refreshLive, refreshSessions, refreshCockpit)
  }

  @MainActor
  private func performLiveCockpitRefresh() async {
    guard showBackups, !store.cockpitLoading else { return }
    let report = await store.loadCockpit(device, liveRefresh: true)
    if let report {
      if let wait = report.refreshAfter, wait > 0 {
        withAnimation(.easeOut(duration: 0.2)) {
          statusBanner = StatusBanner(
            message: String(localized: "实时刷新冷却中，请 \(wait) 秒后再试（已显示最近缓存）。"),
            isPositive: false
          )
        }
      } else {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation(.easeOut(duration: 0.2)) {
          statusBanner = StatusBanner(
            message: String(localized: "已从 Cockpit Tools 实时刷新备用账号配额。"),
            isPositive: true
          )
        }
      }
    } else {
      UINotificationFeedbackGenerator().notificationOccurred(.error)
      actionErrorTitle = String(localized: "实时刷新失败")
      actionErrorMessage = String(localized: "无法实时刷新 Cockpit Tools 配额，请确认电脑端 Cockpit Tools 正在运行。")
    }
  }

  @MainActor
  private func performConsumeResetCredit() async {
    guard !claimingReset, canRedeemReset else { return }
    claimingReset = true
    resetClaimError = nil
    defer { claimingReset = false }
    do {
      let outcome = try await store.consumeResetCredit(device)
      withAnimation(.easeOut(duration: 0.2)) {
        showResetConfirm = false
        switch outcome {
        case "reset":
          statusBanner = StatusBanner(
            message: String(localized: "已成功核销 1 张重置券，当前限额已刷新。"), isPositive: true)
        case "nothingToReset":
          statusBanner = StatusBanner(
            message: String(localized: "当前额度已满，无需重置（未消耗重置券）。"), isPositive: false)
        case "alreadyRedeemed":
          statusBanner = StatusBanner(
            message: String(localized: "该重置请求已核销，配额已同步最新状态。"), isPositive: false)
        case "noCredit":
          statusBanner = StatusBanner(message: String(localized: "当前没有可用的额度重置券。"), isPositive: false)
        default:
          statusBanner = StatusBanner(message: String(localized: "已提交重置券核销，当前配额已更新。"), isPositive: true)
        }
      }
      if outcome == "reset" {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
      }
    } catch {
      UINotificationFeedbackGenerator().notificationOccurred(.error)
      resetClaimError = error.localizedDescription
    }
  }

  @MainActor
  private func performSwitch(_ target: PendingAccountSwitch) async {
    guard switchingHandle == nil, canSwitchAccount else { return }
    switchingHandle = target.switchHandle
    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    defer { switchingHandle = nil }
    do {
      let receipt = try await store.switchAccount(
        device,
        handle: target.switchHandle,
        isCockpit: !target.isNativeSilent
      )
      var nextDevice = device
      if let gv = receipt.grantVersion, !gv.isEmpty {
        nextDevice.grantVersion = gv
        NotificationCenter.default.post(
          name: .modexUpdateGrantVersion,
          object: gv,
          userInfo: ["grantVersion": gv, "deviceId": device.id]
        )
      } else {
        NotificationCenter.default.post(
          name: .modexUpdateGrantVersion,
          object: nil,
          userInfo: ["deviceId": device.id]
        )
      }
      let refreshedDevice = nextDevice
      UINotificationFeedbackGenerator().notificationOccurred(.success)
      withAnimation(.easeOut(duration: 0.2)) {
        statusBanner = StatusBanner(
          message: target.isNativeSilent
            ? String(localized: "已静默切换至 \(target.displayName)，正在同步配额…")
            : String(localized: "已切换至 \(target.displayName)，正在同步配额…"),
          isPositive: true
        )
      }
      async let refreshLimits: Void = store.refresh(refreshedDevice)
      async let refreshSessions: Void = canReadSessions ? store.loadSessions(refreshedDevice) : ()
      async let refreshCockpit: CockpitReport? =
        showBackups ? store.loadCockpit(refreshedDevice, liveRefresh: false) : nil
      _ = await (refreshLimits, refreshSessions, refreshCockpit)
      await reconnect()
      withAnimation(.easeOut(duration: 0.2)) {
        statusBanner = StatusBanner(
          message: target.isNativeSilent
            ? String(localized: "已静默切换至 \(target.displayName)，配额已同步。")
            : String(localized: "已切换至 \(target.displayName)，配额已同步。"),
          isPositive: true
        )
      }
    } catch LinkFailure.changed {
      UINotificationFeedbackGenerator().notificationOccurred(.error)
      actionErrorTitle = String(localized: "无法切换账号")
      actionErrorMessage =
        target.isNativeSilent
        ? String(localized: "电脑端当前有对话正在运行，或该工作区需要在电脑端重新验证登录，已取消切号。")
        : String(localized: "电脑端当前有对话正在运行，已取消切号以保护进行中的任务。")
      await reconnect()
    } catch {
      UINotificationFeedbackGenerator().notificationOccurred(.error)
      actionErrorTitle = String(localized: "切换账号失败")
      actionErrorMessage = error.localizedDescription
    }
  }
}

private struct QuotaAccountCard: View {
  let name: String
  let data: Quotas
  let current: Bool
  var status = "available"
  var showPace = true
  var canRedeemReset = false
  var claimingReset = false
  var onTapRedeemReset: (() -> Void)? = nil
  var isNativeSilentSwitch = false
  var canSwitch = false
  var isSwitching = false
  var switchDisabled = false
  var onTapSwitch: (() -> Void)? = nil

  @Environment(\.dynamicTypeSize) private var textSize
  @Environment(\.colorScheme) private var colorScheme

  private var statusText: String {
    switch status {
    case "failed": return String(localized: "读取失败")
    case "stale": return String(localized: "缓存已过期")
    case "available": return String(localized: "缓存")
    default: return String(localized: "暂无缓存")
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

  @ViewBuilder private var headerBadges: some View {
    if let tier = data.planLabel {
      CodexPlanBadgeView(plan: data.plan, label: tier)
    }
    if !current && isNativeSilentSwitch && canSwitch {
      Text("静默")
        .font(.system(size: 9.5, weight: .bold))
        .foregroundStyle(.teal)
        .padding(.horizontal, 5.5)
        .padding(.vertical, 2.5)
        .background(Color.teal.opacity(0.13), in: Capsule())
        .fixedSize()
    }
  }

  @ViewBuilder private var headerSwitchAction: some View {
    if !current && canSwitch, let onTapSwitch {
      let pillTint: Color = isNativeSilentSwitch ? .teal : .blue
      Button(action: onTapSwitch) {
        if isSwitching {
          ProgressView()
            .controlSize(.mini)
            .tint(.white)
            .frame(width: 44, height: 22)
            .background(pillTint.opacity(0.75), in: Capsule())
        } else {
          Text("切换")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(pillTint.opacity(switchDisabled ? 0.36 : 1.0), in: Capsule())
        }
      }
      .buttonStyle(.plain)
      .disabled(switchDisabled)
      .fixedSize()
    }
  }

  private var hasHeaderMeta: Bool {
    data.planLabel != nil || (!current && canSwitch && onTapSwitch != nil)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .center, spacing: 7) {
          Text(name)
            .font(.system(size: 14.5, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
          headerBadges
          Spacer(minLength: 4)
          headerSwitchAction
        }
        VStack(alignment: .leading, spacing: 6) {
          Text(name)
            .font(.system(size: 14.5, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(2)
            .minimumScaleFactor(0.85)
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.leading)
          if hasHeaderMeta {
            HStack(alignment: .center, spacing: 7) {
              headerBadges
              Spacer(minLength: 4)
              headerSwitchAction
            }
          }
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
        Text(
          data.plan == "api"
            ? "当前以 API 模式连接，不适用 ChatGPT 订阅配额窗口。"
            : "Codex 没有返回当前账号的配额窗口。"
        ).font(.footnote).foregroundStyle(.secondary)
      } else if !current && data.firstWindow == nil && (data.additional ?? []).isEmpty && data.plan == "api" {
        Text("API Key 账号，不适用订阅配额窗口。")
          .font(.footnote)
          .foregroundStyle(.secondary)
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
        resetCreditSection(count: count)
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
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(14)
    .background(
      Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 15).stroke(
        current ? Color.blue.opacity(0.43) : .clear, lineWidth: 1)
    )
  }

  @ViewBuilder
  private func resetCreditSection(count: Int) -> some View {
    let earliest = data.earliestExpiringResetCredit
    let expiringSoon = earliest?.isExpiringSoon() == true
    let accent: Color = expiringSoon ? .orange : .teal
    let expireText = earliest?.formattedExpireLabel()

    if current && canRedeemReset, let onTapRedeemReset {
      HStack(spacing: 10) {
        ZStack {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(accent.opacity(colorScheme == .dark ? 0.18 : 0.13))
            .frame(width: 34, height: 34)
          Image(systemName: "arrow.counterclockwise.circle.fill")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(accent)
        }

        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 5) {
            Text(earliest?.resolvedTitle ?? String(localized: "额度重置券"))
              .font(.system(size: 12.5, weight: .semibold))
              .foregroundStyle(.primary)
              .lineLimit(1)
            Text("×\(count)")
              .font(.system(size: 11.5, weight: .heavy, design: .rounded))
              .monospacedDigit()
              .foregroundStyle(accent)
              .padding(.horizontal, 6)
              .padding(.vertical, 1.5)
              .background(accent.opacity(0.14), in: Capsule())
              .fixedSize()
          }
          Text(
            expireText.map { String(localized: "优先消耗最早过期 · \($0)") }
              ?? String(localized: "静默核销，立即重置限额窗口")
          )
            .font(.system(size: 11))
            .foregroundStyle(expiringSoon ? accent : .secondary)
            .lineLimit(1)
        }

        Spacer(minLength: 4)

        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          onTapRedeemReset()
        } label: {
          HStack(spacing: 4) {
            if claimingReset {
              ProgressView()
                .controlSize(.mini)
                .tint(.white)
            }
            Text(claimingReset ? "重置中" : "使用重置")
              .font(.system(size: 11.5, weight: .semibold))
              .foregroundStyle(.white)
              .lineLimit(1)
              .fixedSize(horizontal: true, vertical: false)
          }
          .padding(.horizontal, 11)
          .padding(.vertical, 6)
          .background(accent.opacity(claimingReset ? 0.65 : 1.0), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(claimingReset)
        .accessibilityIdentifier("quota.redeemReset")
      }
      .padding(10)
      .background(
        RoundedRectangle(cornerRadius: 11, style: .continuous)
          .fill(Color(uiColor: .systemGroupedBackground))
      )
      .overlay(
        RoundedRectangle(cornerRadius: 11, style: .continuous)
          .stroke(accent.opacity(0.32), lineWidth: 0.8)
      )
    } else {
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 6) {
          Label("可用重置次数 \(count)", systemImage: "arrow.counterclockwise.circle")
            .font(.caption.weight(.medium))
            .foregroundStyle(accent)
          if let expireText {
            Text("· \(expireText)")
              .font(.caption2)
              .foregroundStyle(expiringSoon ? accent : .secondary)
          }
        }
        if current && !canRedeemReset {
          Text("请更新至最新版 Modex 网关以启用一键静默核销。")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
      }
    }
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
        if let resetText = expired
          ? String(localized: "重置时间已过") : limit.compactResetText(at: context.date, includeClock: true)
        {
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
