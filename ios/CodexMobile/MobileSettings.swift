// Adapted from Multigravity's grouped SettingsSheet, Settings+NetworkAndHosts,
// Settings+NotificationsAndDisplay, and Settings+ModelsAndLegal. See ../Multigravity-LICENSE.txt.
import Network
import SwiftUI
import UIKit

enum ToolDisplay: String, CaseIterable {
  case summary = "单行摘要"
  case expanded = "展开"
  case hidden = "省略"
  var displayName: String {
    switch self {
    case .summary: return String(localized: "单行摘要")
    case .expanded: return String(localized: "展开")
    case .hidden: return String(localized: "省略")
    }
  }
}

struct MobileSettings: View {
  let device: Device
  let snapshot: Snapshot?
  let hosts: PairedHosts
  let actions: HostActions?
  let openTask: (Snapshot.Chat) -> Void
  var onExitDemo: (() -> Void)? = nil

  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL
  @EnvironmentObject private var deck: ModelDeck

  @AppStorage("ui.theme") private var theme = MobileTheme.system
  @AppStorage("ui.fontSizeScale") private var fontSizeScale = SettingsFontSizeScale.standard

  // Summary readers for sub-pages
  @AppStorage("home.groupBy") private var homeGrouping = ConversationGrouping.none
  @AppStorage("home.sortOrder") private var homeSortOrder = SettingsHomeSortOrder.updated
  @AppStorage("home.statusBar") private var homeStatusBar = false
  @AppStorage("home.branch") private var homeBranchLabels = true
  @AppStorage("home.hostTitle") private var homeHostTitle = false
  @AppStorage("home.projectTap") private var homeProjectTap = false
  @AppStorage("home.paceCursor") private var homePaceCursor = true
  @AppStorage("home.floatingNewChat") private var homeFloatingNewChat = false
  @AppStorage("home.defaultNewTarget") private var homeDefaultNewTarget = SettingsDefaultNewTarget.ask

  @AppStorage("chat.tools") private var chatTools = ToolDisplay.summary
  @AppStorage("chat.showContext") private var chatShowMeter = true
  @AppStorage("chat.timestamps") private var chatTimestamps = true
  @AppStorage("chat.bubbleStyle") private var chatBubble = UserBubbleStyle.indigo
  @AppStorage("chat.launchpad") private var chatLaunchpad = true

  @AppStorage("composer.delivery") private var composerDelivery = MessageDelivery.immediate
  @AppStorage("composer.floating") private var composerFloating = false
  @AppStorage("composer.glassAttachmentPopover") private var composerGlassPopover = false
  @AppStorage("composer.autofocus") private var composerAutofocus = true
  @AppStorage("composer.slash") private var composerSlash = true
  @AppStorage("chat.confirmBeforeStop") private var chatConfirmBeforeStop = false
  @AppStorage("voice.enabled") private var voiceEnabled = false

  @State private var notificationManager = ModexNotificationManager.shared
  @State private var pushChannelsStore = ModexExternalPushChannelsStore.shared
  @State private var searchText = ""
  @State private var showUnpairAlert = false
  @State private var showClearCacheAlert = false
  @State private var board = false
  @State private var showHooksSheet = false
  @State private var showPrivacySheet = false
  @State private var showLicensesSheet = false
  @State private var pendingTask: Snapshot.Chat?
  @State private var localCacheBytes: Int64?
  @State private var activeTransport: ModexConnectionPool.ActiveTransport?

  private var scope: String {
    guard let snapshot else { return String(localized: "等待连接") }
    if snapshot.accountChanged == true { return String(localized: "授权已暂停") }
    return snapshot.full
      ? String(localized: "全部对话")
      : (snapshot.scope ?? "").isEmpty ? String(localized: "仅概览") : String(localized: "指定对话")
  }

  private var version: String {
    let info = Bundle.main.infoDictionary ?? [:]
    let name = info["CFBundleShortVersionString"] as? String ?? "—"
    let build = info["CFBundleVersion"] as? String ?? "—"
    return "\(name) (\(build))"
  }

  private var homeListSummary: String {
    let isDefault =
      homeGrouping == .none
      && homeSortOrder == .updated
      && !homeStatusBar
      && homeBranchLabels
      && !homeHostTitle
      && !homeProjectTap
      && homePaceCursor
      && !homeFloatingNewChat
      && homeDefaultNewTarget == .ask
    return isDefault ? String(localized: "默认") : String(localized: "自定义")
  }

  private var chatInterfaceSummary: String {
    let isDefault =
      chatTools == .summary
      && chatShowMeter
      && chatTimestamps
      && chatBubble == .indigo
      && chatLaunchpad
    return isDefault ? String(localized: "默认") : String(localized: "自定义")
  }

  private var inputInteractionSummary: String {
    let isDefault =
      composerDelivery == .immediate
      && !composerFloating
      && !composerGlassPopover
      && composerAutofocus
      && composerSlash
      && !chatConfirmBeforeStop
      && !voiceEnabled
    return isDefault ? String(localized: "默认") : String(localized: "自定义")
  }

  private var trimmedQuery: String {
    searchText.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var networkStatusPresentation: (color: Color, text: String, textColor: Color) {
    if device.isDemo {
      return (.indigo, String(localized: "离线演示 · 本地模拟"), .indigo)
    }
    let latest = ModexE2EE.shared.latestDevice(device)
    let transport = activeTransport ?? ModexConnectionPool.shared.lastActiveTransport(for: latest.host)
    if snapshot?.accountChanged == true {
      return (.orange, String(localized: "授权已暂停"), .orange)
    }
    if let snapshot, !snapshot.connected {
      return (.orange, String(localized: "桌面未就绪"), .orange)
    }
    if let transport {
      let kindLabel = transport.isLAN ? String(localized: "局域网 TLS") : String(localized: "E2EE 中继")
      let msLabel = transport.rttMs > 0 ? " · \(transport.rttMs)ms" : ""
      if snapshot?.connected == true {
        return (.green, "\(kindLabel)\(msLabel)", .secondary)
      }
      return (.orange, "\(kindLabel)\(msLabel)", .secondary)
    }
    if snapshot?.connected == true {
      let fallback =
        latest.host.addresses.contains(where: Host.lan)
        ? String(localized: "局域网 TLS") : String(localized: "E2EE 中继")
      return (.green, fallback, .secondary)
    }
    return (.secondary, String(localized: "等待连接"), .secondary)
  }

  var body: some View {
    NavigationStack {
      Form {
        if !trimmedQuery.isEmpty {
          searchResultsSection
        } else {
          devicePairingSection
          networkSection
          if snapshot?.full == true {
            modelSection
            extensionsSection
          }
          notificationsSection
          appearanceSection
          gesturesSection
          storageSection
          aboutAndLegalSection
        }
      }
      .searchable(
        text: $searchText,
        placement: .navigationBarDrawer(displayMode: .automatic),
        prompt: Text("搜索设置项…")
      )
      .navigationTitle("设置")
      .navigationBarTitleDisplayMode(.inline)
    }
    .preferredColorScheme(theme.scheme)
    .task(id: "\(device.id)|\(snapshot?.full == true)") {
      refreshTransportState()
      localCacheBytes = await ModexSessionCache.shared.totalDiskUsageBytes()
      async let authTask: Void = notificationManager.refreshAuthorizationStatus()
      if snapshot?.full == true {
        async let pushSettingsTask: Void = notificationManager.fetchPushSettings(for: device)
        async let channelsTask: Void = pushChannelsStore.refreshIfNeeded(for: device)
        _ = await (authTask, pushSettingsTask, channelsTask)
      } else {
        await authTask
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
      Task { await notificationManager.refreshAuthorizationStatus() }
    }
    .onReceive(NotificationCenter.default.publisher(for: .modexRequestReconnect)) { _ in
      Task {
        try? await Task.sleep(for: .milliseconds(600))
        refreshTransportState()
      }
    }
    .alert("确定解除设备配对？", isPresented: $showUnpairAlert) {
      Button("取消", role: .cancel) {}
      Button("解除配对", role: .destructive) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        actions?.remove(device)
      }
    } message: {
      if hosts.devices.count > 1 {
        Text("解除与「\(device.displayName)」的配对将移除本机凭据并尝试撤销网关授权，随后自动切换至其他已配对主机。")
      } else {
        Text("移除本机凭据，并尝试撤销电脑上的访问权限。若电脑离线，请稍后在网关中撤销该设备。")
      }
    }
    .alert("确定清空本地缓存？", isPresented: $showClearCacheAlert) {
      Button("取消", role: .cancel) {}
      Button("清空", role: .destructive) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Task {
          await ModexSessionCache.shared.clearAllLocalCaches()
          localCacheBytes = await ModexSessionCache.shared.totalDiskUsageBytes()
          CopiedHUD.show(String(localized: "已清空本地缓存"))
        }
      }
    } message: {
      Text("本机缓存的会话记录、图片预览及渲染缓存将被清理，不会影响已配对主机与电脑端对话，下次打开时将按需重新同步。")
    }
    .sheet(isPresented: $board, onDismiss: finishBoard) {
      NavigationStack {
        LibraryScreen(
          device: device,
          openTask: { chat in
            pendingTask = chat
            board = false
          })
      }
      .environment(\.mcpDevice, device)
      .modexPage()
    }
    .sheet(isPresented: $showHooksSheet) {
      ModexLifecycleHooksSheet(device: device)
        .modexPage()
    }
    .sheet(isPresented: $showPrivacySheet) {
      ModexPrivacyPolicySheet()
        .modexPage()
    }
    .sheet(isPresented: $showLicensesSheet) {
      ModexOpenSourceLicensesSheet()
        .modexPage()
    }
  }

  private func refreshTransportState() {
    let latest = ModexE2EE.shared.latestDevice(device)
    activeTransport = ModexConnectionPool.shared.lastActiveTransport(for: latest.host)
  }

  // MARK: - 1. 设备配对

  private var devicePairingSection: some View {
    let count = hosts.devices.count
    return Section {
      if device.isDemo {
        HStack(spacing: 8) {
          Text("当前主机")
            .lineLimit(1)
            .layoutPriority(1)
          Spacer(minLength: 8)
          HStack(spacing: 6) {
            Text(device.displayName)
              .lineLimit(1)
              .truncationMode(.middle)
              .foregroundStyle(.secondary)
            Text("演示")
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(.indigo)
              .padding(.horizontal, 6.5)
              .padding(.vertical, 2)
              .background(Color.indigo.opacity(0.12), in: Capsule())
              .fixedSize()
          }
        }
        if let onExitDemo {
          Button(role: .destructive) {
            dismiss()
            onExitDemo()
          } label: {
            Label("退出离线演示", systemImage: "rectangle.portrait.and.arrow.right")
          }
          .accessibilityIdentifier("settings.exitDemo")
        }
      } else if let actions {
        NavigationLink {
          PairedHostsView(hosts: hosts, actions: actions, activeSnapshot: snapshot)
        } label: {
          HStack(spacing: 8) {
            Text("已配对主机")
              .lineLimit(1)
              .layoutPriority(1)
            Spacer(minLength: 8)
            HStack(spacing: 5) {
              Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13.5))
                .foregroundStyle(.green)
              Text(device.displayName)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(.secondary)
              if count > 1 {
                Text("\(count)")
                  .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                  .foregroundStyle(.secondary)
                  .padding(.horizontal, 6.5)
                  .padding(.vertical, 1.5)
                  .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                  .fixedSize()
              }
            }
          }
        }
        .accessibilityIdentifier("settings.hosts")

        Button("解除设备配对", role: .destructive) {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          showUnpairAlert = true
        }
        .accessibilityIdentifier("settings.unpair")
      } else {
        LabeledContent("当前主机", value: device.displayName)
      }
    } header: {
      Text(device.isDemo ? "离线演示" : "设备配对")
    } footer: {
      if device.isDemo {
        Text("当前处于零网络离线演示模式，所有操作仅在本地内存中模拟，不会修改已配对主机。退出后将清除演示状态并返回连接电脑页面。")
      } else if actions == nil {
        Text("如需切换、管理主机或解除配对，请先返回会话列表。")
      } else if count > 1 {
        Text("已配对 \(count) 台主机，当前连接「\(device.displayName)」。点击上方可查看设备 ID、切换或添加更多电脑主机。")
      } else {
        Text("管理当前设备与「\(device.displayName)」的配对状态。点击上方可查看设备 ID、切换或添加更多电脑主机。")
      }
    }
  }

  // MARK: - 2. 网络

  private var networkSection: some View {
    let status = networkStatusPresentation
    return Section {
      NavigationLink {
        NetworkDiagnosticsView(
          device: device,
          snapshot: snapshot,
          onTransportUpdated: { refreshTransportState() }
        )
      } label: {
        HStack(spacing: 8) {
          Text("连接状态")
            .lineLimit(1)
            .layoutPriority(1)
          Spacer(minLength: 8)
          HStack(spacing: 6) {
            Circle()
              .fill(status.color)
              .frame(width: 8, height: 8)
            Text(status.text)
              .font(.subheadline)
              .monospacedDigit()
              .foregroundStyle(status.textColor)
              .lineLimit(1)
              .minimumScaleFactor(0.85)
          }
        }
      }
      .accessibilityIdentifier("settings.network")

      NavigationLink {
        connectionPermissionsView
      } label: {
        LabeledContent("连接与权限", value: scope)
      }
      .accessibilityIdentifier("settings.host")
    } header: {
      Text("网络")
    } footer: {
      Text("同局域网优先走 TLS 证书锁定直连，离开局域网自动切换至端到端加密（E2EE）中继；进入「连接状态」可查看链路详情、测速重连与导出脱敏诊断报告。")
    }
  }

  // MARK: - 3. 模型

  private var modelSection: some View {
    Section {
      ForEach(Array(deck.favorites.enumerated()), id: \.offset) { index, choice in
        Menu {
          ForEach(deck.rows) { row in
            if row.hasSubmenu {
              Menu {
                ForEach(row.variantsTopToBottom) { variant in
                  modelOptionButton(index, variant, label: variant.effortLabel, current: choice)
                }
              } label: {
                if row.id == choice.model {
                  Label(row.title, systemImage: "checkmark")
                } else {
                  Text(row.title)
                }
              }
            } else {
              modelOptionButton(index, row.preferred, label: row.title, current: choice)
            }
          }
        } label: {
          HStack(spacing: 6) {
            Text(index == 0 ? "首选模型" : "次选模型")
              .foregroundStyle(.primary)
              .layoutPriority(1)
            Spacer(minLength: 8)
            Text(deck.label(choice))
              .font(.subheadline)
              .lineLimit(1)
              .minimumScaleFactor(0.75)
              .foregroundStyle(.secondary)
            Image(systemName: "chevron.up.chevron.down")
              .font(.caption)
              .foregroundStyle(.secondary.opacity(0.75))
          }
          .contentShape(Rectangle())
        }
        .tint(.primary)
        .accessibilityIdentifier("favorite.\(index)")
      }
      if deck.favorites.isEmpty && deck.failure == nil {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("正在同步可用模型…").font(.subheadline).foregroundStyle(.secondary)
        }
      }
      if let error = deck.failure {
        Text(error).font(.footnote).foregroundStyle(.secondary)
        Button("重试") {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          Task { await deck.load(device) }
        }
      }
      NavigationLink {
        LibraryScreen(device: device, kind: "models")
      } label: {
        HStack(spacing: 8) {
          Text("可用模型").layoutPriority(1)
          Spacer(minLength: 8)
          if !deck.rows.isEmpty {
            Text("\(deck.rows.count) 个")
              .font(.subheadline)
              .monospacedDigit()
              .foregroundStyle(.secondary)
          }
        }
      }
      .accessibilityIdentifier("settings.models")
    } header: {
      Text("模型")
    } footer: {
      Text("新会话默认使用首选模型。轻点底部模型胶囊切换常用模型，长按上滑选模型，右滑选推理强度。")
    }
  }

  private func modelOptionButton(
    _ index: Int, _ variant: ModelChoice, label: String, current: ModelChoice
  ) -> some View {
    Button {
      deck.save(variant, at: index)
      UISelectionFeedbackGenerator().selectionChanged()
    } label: {
      if current == variant { Label(label, systemImage: "checkmark") } else { Text(label) }
    }
    .accessibilityIdentifier("favorite.effort." + variant.effort)
  }

  // MARK: - 4. 扩展与能力

  private var extensionsSection: some View {
    Section {
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        board = true
      } label: {
        HStack(spacing: 8) {
          Text("工具与任务看板")
            .foregroundStyle(.primary)
            .layoutPriority(1)
          Spacer(minLength: 8)
          Text("MCP · 技能 · 插件 · 定时 · 任务")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
          Image(systemName: "chevron.right")
            .font(.caption.bold())
            .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
      }
      .tint(.primary)
      .accessibilityIdentifier("settings.board")

      NavigationLink {
        MemorySettings(device: device)
      } label: {
        HStack(spacing: 8) {
          Text("全局记忆").layoutPriority(1)
          Spacer(minLength: 8)
          Text("自动记忆")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }
      .accessibilityIdentifier("settings.memory")

      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showHooksSheet = true
      } label: {
        HStack(spacing: 8) {
          Text("生命周期 Hooks")
            .foregroundStyle(.primary)
            .layoutPriority(1)
          Spacer(minLength: 8)
          Text("只读查看")
            .font(.subheadline)
            .foregroundStyle(.secondary)
          Image(systemName: "chevron.right")
            .font(.caption.bold())
            .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
      }
      .tint(.primary)
      .accessibilityIdentifier("settings.hooks")
    } header: {
      Text("扩展与能力")
    } footer: {
      Text("集中管理 MCP 服务、技能、插件、定时任务与后台终端，调整全局记忆，并查看电脑端已配置的生命周期 Hooks。")
    }
  }

  // MARK: - 4b. 通知与提醒

  private var notificationsSection: some View {
    Section {
      if notificationManager.authorizationStatus == .denied {
        ModexSystemSettingsRedirectRow(title: "系统通知权限")
          .accessibilityIdentifier("settings.notificationPermission")
      } else if notificationManager.authorizationStatus == .notDetermined {
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          Task { _ = await notificationManager.requestAuthorization(for: device) }
        } label: {
          HStack(spacing: 8) {
            Text("开启系统通知权限")
              .foregroundStyle(.primary)
              .layoutPriority(1)
            Spacer(minLength: 8)
            Text("前往授权")
              .font(.subheadline)
              .foregroundStyle(.indigo)
          }
          .contentShape(Rectangle())
        }
        .accessibilityIdentifier("settings.notificationPermission")
      } else {
        HStack(spacing: 8) {
          Text("系统通知权限")
            .layoutPriority(1)
          Spacer(minLength: 8)
          HStack(spacing: 5) {
            Image(systemName: "checkmark.circle.fill")
              .font(.system(size: 13.5))
              .foregroundStyle(.green)
            Text("已开启")
              .font(.subheadline)
              .foregroundStyle(.secondary)
          }
        }
        .accessibilityIdentifier("settings.notificationPermission")
      }

      NavigationLink {
        ModexNotificationSettingsView(device: device, snapshot: snapshot)
      } label: {
        HStack(spacing: 8) {
          Text("提醒规则与免打扰")
            .layoutPriority(1)
          Spacer(minLength: 8)
          Text(notificationManager.rulesSummary)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
      .accessibilityIdentifier("settings.notificationRules")

      NavigationLink {
        ExternalPushChannelsView(device: device)
      } label: {
        HStack(spacing: 8) {
          Text("外部推送渠道")
            .layoutPriority(1)
          Spacer(minLength: 8)
          if !pushChannelsStore.entrySummary.isEmpty {
            Text(pushChannelsStore.entrySummary)
              .font(.subheadline)
              .foregroundStyle(pushChannelsStore.isSupported ? Color.secondary : Color.orange)
              .lineLimit(1)
          }
        }
      }
      .accessibilityIdentifier("settings.externalPushChannels")
    } header: {
      Text("通知与提醒")
    } footer: {
      Text("在任务完成、等待审批、等待回答或异常时及时提醒，支持电脑活跃静音、勿扰时段，以及 Bark、飞书、钉钉、Telegram、Discord、Slack 与 Webhook 外部推送。")
    }
  }

  // MARK: - 5. 外观与界面

  private var appearanceSection: some View {
    Section {
      Picker("外观模式", selection: $theme) {
        ForEach(MobileTheme.allCases) { Text($0.displayName).tag($0) }
      }
      .pickerStyle(.segmented)
      .onChange(of: theme) { _, _ in
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
      }

      Picker("字号缩放", selection: $fontSizeScale) {
        ForEach(SettingsFontSizeScale.allCases) { scale in
          Text(scale.displayName).tag(scale)
        }
      }
      .pickerStyle(.menu)
      .accessibilityIdentifier("settings.fontSizeScale")
      .onChange(of: fontSizeScale) { _, _ in
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
      }

      NavigationLink {
        HomeListSettings(
          multiple: hosts.devices.count > 1, canShowBranch: snapshot?.workspace == true)
      } label: {
        HStack(spacing: 8) {
          Text("首页界面").layoutPriority(1)
          Spacer(minLength: 8)
          Text(homeListSummary)
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }
      .accessibilityIdentifier("settings.home")

      NavigationLink {
        ChatInterfaceSettings()
      } label: {
        HStack(spacing: 8) {
          Text("对话界面").layoutPriority(1)
          Spacer(minLength: 8)
          Text(chatInterfaceSummary)
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }
      .accessibilityIdentifier("settings.appearance")

      NavigationLink {
        InputInteractionSettings(device: device)
      } label: {
        HStack(spacing: 8) {
          Text("输入与交互").layoutPriority(1)
          Spacer(minLength: 8)
          Text(inputInteractionSummary)
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }
      .accessibilityIdentifier("settings.input")
    } header: {
      Text("外观与界面")
    } footer: {
      Text("调整外观模式与正文字号缩放，并按首页界面、对话界面与输入交互分别自定义移动端体验。")
    }
  }

  // MARK: - 6. 手势与使用技巧

  private var gesturesSection: some View {
    Section {
      NavigationLink {
        GesturesGuide(full: snapshot?.full == true, multiple: hosts.devices.count > 1)
      } label: {
        Label {
          VStack(alignment: .leading, spacing: 2) {
            Text("功能速查与手势指南")
              .font(.body)
            Text("会话手势、模型轮换、附件菜单与工具看板等")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        } icon: {
          Image(systemName: "lightbulb.fill")
            .foregroundStyle(.orange)
        }
      }
      .accessibilityIdentifier("settings.guide")
    } header: {
      Text("手势与使用技巧")
    } footer: {
      Text("掌握常用快捷手势与界面隐蔽入口，大幅提升单手操作效率。")
    }
  }

  // MARK: - 7. 文件与存储

  private var storageSection: some View {
    Section {
      NavigationLink {
        FilesAndStorageSettingsView(localCacheBytes: $localCacheBytes)
      } label: {
        HStack(spacing: 8) {
          Text("当前本地缓存").layoutPriority(1)
          Spacer(minLength: 8)
          if let bytes = localCacheBytes {
            Text(Self.formatByteCount(bytes))
              .font(.subheadline)
              .monospacedDigit()
              .foregroundStyle(.secondary)
          } else {
            ProgressView().controlSize(.small)
          }
        }
      }
      .accessibilityIdentifier("settings.storage")

      Button("清空本地缓存", role: .destructive) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showClearCacheAlert = true
      }
      .accessibilityIdentifier("settings.clearCache")
    } header: {
      Text("文件与存储")
    } footer: {
      Text("管理本地会话与图片滚动缓存保留策略；清空缓存仅移除本机离线副本，不会影响电脑端对话。")
    }
  }

  // MARK: - 8. 关于与法务

  private var aboutAndLegalSection: some View {
    Section {
      LabeledContent("应用名称", value: "Modex")
      LabeledContent("版本", value: version)

      ShareLink(
        item: URL(string: "https://modex.page/")!,
        subject: Text("Modex"),
        message: Text("推荐 Modex —— Codex 原生移动客户端，支持局域网 TLS 直连与端到端加密中继")
      ) {
        HStack {
          Text("分享此应用").foregroundStyle(.primary)
          Spacer()
          Image(systemName: "square.and.arrow.up")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      .accessibilityIdentifier("settings.share")

      externalLinkRow(
        title: "GitHub 仓库",
        trailing: "GitHub",
        urlString: "https://github.com/GHSaiMo/codex-mobile",
        accessibilityID: "settings.github"
      )

      externalLinkRow(
        title: "使用指南",
        trailing: nil,
        urlString: "https://github.com/GHSaiMo/codex-mobile/blob/main/docs/GUIDE_ZH.md",
        accessibilityID: "settings.docs"
      )

      externalLinkRow(
        title: "Multigravity · 姊妹产品",
        trailing: nil,
        urlString: "https://github.com/GHSaiMo/antigravity-mobile",
        accessibilityID: "settings.multigravity"
      )

      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showPrivacySheet = true
      } label: {
        HStack {
          Text("隐私政策").foregroundStyle(.primary)
          Spacer()
          Image(systemName: "chevron.right")
            .font(.caption.bold())
            .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
      }
      .tint(.primary)
      .accessibilityIdentifier("settings.privacy")

      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showLicensesSheet = true
      } label: {
        HStack(spacing: 6) {
          Text("开源许可").foregroundStyle(.primary)
          Spacer()
          Text("MIT").font(.subheadline).foregroundStyle(.secondary)
          Image(systemName: "chevron.right")
            .font(.caption.bold())
            .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
      }
      .tint(.primary)
      .accessibilityIdentifier("settings.licenses")
    } header: {
      Text("关于与法务")
    } footer: {
      Text("Modex 为开源项目，不包含广告或第三方行为遥测，所有会话数据仅在您配对的设备与电脑网关间加密传输。")
    }
  }

  private func externalLinkRow(
    title: LocalizedStringKey, trailing: String?, urlString: String, accessibilityID: String
  ) -> some View {
    Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      if let url = URL(string: urlString) {
        openURL(url)
      }
    } label: {
      HStack(spacing: 6) {
        Text(title)
          .foregroundStyle(.primary)
          .lineLimit(1)
          .minimumScaleFactor(0.85)
        Spacer(minLength: 8)
        if let trailing {
          Text(trailing)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize()
        }
        Image(systemName: "arrow.up.forward.square")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .contentShape(Rectangle())
    }
    .tint(.primary)
    .accessibilityIdentifier(accessibilityID)
  }

  // MARK: - Live Search Filtering

  private struct SearchEntry: Identifiable {
    let id: String
    let title: String
    let section: String
    let keywords: String
  }

  private var allSearchEntries: [SearchEntry] {
    var list: [SearchEntry] = []
    if device.isDemo && onExitDemo != nil {
      list.append(
        SearchEntry(
          id: "exitDemo", title: String(localized: "退出离线演示"), section: String(localized: "离线演示"),
          keywords: "demo exit leave offline pair connect 离线 演示 退出 体验 连接 电脑"))
    } else if actions != nil {
      list.append(
        SearchEntry(
          id: "hosts", title: String(localized: "已配对主机"), section: String(localized: "设备配对"),
          keywords: "hosts pair device id switch add rename remove 主机 配对 设备 切换 添加 重命名"))
      list.append(
        SearchEntry(
          id: "unpair", title: String(localized: "解除设备配对"), section: String(localized: "设备配对"),
          keywords: "unpair disconnect remove host 解除 配对 断开 移除"))
    }
    list.append(
      SearchEntry(
        id: "network", title: String(localized: "连接状态与网络诊断"), section: String(localized: "网络"),
        keywords: "network status ping rtt lan tls e2ee relay vpn wifi cellular diagnostics probe reconnect export 网络 诊断 连接 局域网 中继 延迟 测速 重连 导出"))
    list.append(
      SearchEntry(
        id: "permissions", title: String(localized: "连接与权限"), section: String(localized: "网络"),
        keywords: "permissions grants scope fingerprint cert pin tls account switch reset credit 权限 授权 证书 指纹 访问范围 账号切换 重置额度"))
    if snapshot?.full == true {
      list.append(
        SearchEntry(
          id: "models", title: String(localized: "可用模型与首选模型"), section: String(localized: "模型"),
          keywords: "model favorite primary secondary effort reasoning speed 模型 首选 次选 推理 强度 速度"))
      list.append(
        SearchEntry(
          id: "board", title: String(localized: "工具与任务看板"), section: String(localized: "扩展与能力"),
          keywords: "mcp skills plugins schedules tasks terminal reload 看板 工具 技能 插件 定时 任务 终端"))
      list.append(
        SearchEntry(
          id: "memory", title: String(localized: "全局记忆"), section: String(localized: "扩展与能力"),
          keywords: "memory agent auto remember 记忆 自动记忆"))
      list.append(
        SearchEntry(
          id: "hooks", title: String(localized: "生命周期 Hooks"), section: String(localized: "扩展与能力"),
          keywords: "hooks lifecycle 钩子 生命周期"))
    }
    list.append(
      SearchEntry(
        id: "notifications", title: String(localized: "提醒规则与免打扰"), section: String(localized: "通知与提醒"),
        keywords: "notification push alert quiet hours dnd desktop mute approval question completed error 通知 提醒 推送 免打扰 勿扰 审批 回答 完成 异常 静音"))
    list.append(
      SearchEntry(
        id: "pushChannels", title: String(localized: "外部推送渠道"), section: String(localized: "通知与提醒"),
        keywords: "external push channel bark feishu dingtalk telegram discord slack webhook test 外部 推送 渠道 飞书 钉钉 机器人 回调 测试"))
    list.append(
      SearchEntry(
        id: "theme", title: String(localized: "外观模式"), section: String(localized: "外观与界面"),
        keywords: "theme dark light system appearance 外观 深色 浅色 跟随系统 主题"))
    list.append(
      SearchEntry(
        id: "fontScale", title: String(localized: "字号缩放"), section: String(localized: "外观与界面"),
        keywords: "font size scale compact standard comfortable large text 字号 字体 缩放 大小 紧凑 标准 舒适 大号"))
    list.append(
      SearchEntry(
        id: "home", title: String(localized: "首页界面"), section: String(localized: "外观与界面"),
        keywords: "home list group sort updated created pace cursor quota branch status filter floating button target host title project 首页 列表 分组 排序 刻度针 配额 分支 状态 筛选 悬浮 新建 目标 主机名 项目聚合"))
    list.append(
      SearchEntry(
        id: "chat", title: String(localized: "对话界面"), section: String(localized: "外观与界面"),
        keywords: "chat bubble color indigo gray blue sage teal warm tools context meter timestamp launchpad 对话 气泡 配色 工具 详情 上下文 胶囊 时间 启动台"))
    list.append(
      SearchEntry(
        id: "input", title: String(localized: "输入与交互"), section: String(localized: "外观与界面"),
        keywords: "input composer floating keyboard slash delivery queue immediate stop confirm popover attachment voice mic wechat realtime 输入 悬浮 键盘 斜杠 发送 队列 追加 停止 二次确认 气泡 附件 语音 麦克风 实时"))
    list.append(
      SearchEntry(
        id: "voiceEngine", title: String(localized: "语音识别引擎（自定义 STT）"), section: String(localized: "外观与界面"),
        keywords: "voice stt whisper sensevoice siliconflow groq openai api key dictation punctuation 语音 识别 听写 引擎 模型 标点 热词"))
    list.append(
      SearchEntry(
        id: "guide", title: String(localized: "功能速查与手势指南"), section: String(localized: "手势与使用技巧"),
        keywords: "gestures tips guide help shortcuts 手势 技巧 指南 快捷"))
    list.append(
      SearchEntry(
        id: "storage", title: String(localized: "文件与存储（本地缓存设置）"), section: String(localized: "文件与存储"),
        keywords: "files storage cache retention days media limit mb size 文件 存储 缓存 保留 时长 媒体 上限"))
    list.append(
      SearchEntry(
        id: "clearCache", title: String(localized: "清空本地缓存"), section: String(localized: "文件与存储"),
        keywords: "clear cache purge delete storage 清空 清理 缓存"))
    list.append(
      SearchEntry(
        id: "privacy", title: String(localized: "隐私政策"), section: String(localized: "关于与法务"),
        keywords: "privacy policy telemetry security 隐私 政策 安全 权限"))
    list.append(
      SearchEntry(
        id: "licenses", title: String(localized: "开源许可"), section: String(localized: "关于与法务"),
        keywords: "open source license mit multigravity notices 开源 许可 协议"))
    return list
  }

  @ViewBuilder
  private var searchResultsSection: some View {
    let q = trimmedQuery.lowercased()
    let matches = allSearchEntries.filter { entry in
      entry.title.lowercased().contains(q)
        || entry.section.lowercased().contains(q)
        || entry.keywords.lowercased().contains(q)
    }

    Section("搜索结果") {
      if matches.isEmpty {
        ContentUnavailableView.search(text: trimmedQuery)
      } else {
        ForEach(matches) { item in
          searchResultRow(item)
        }
      }
    }
  }

  @ViewBuilder
  private func searchResultRow(_ item: SearchEntry) -> some View {
    switch item.id {
    case "exitDemo":
      if let onExitDemo {
        Button(role: .destructive) {
          dismiss()
          onExitDemo()
        } label: {
          VStack(alignment: .leading, spacing: 2) {
            Text(item.title)
            Text(item.section).font(.caption).foregroundStyle(.secondary)
          }
        }
      }
    case "hosts":
      if let actions {
        NavigationLink {
          PairedHostsView(hosts: hosts, actions: actions, activeSnapshot: snapshot)
        } label: {
          searchRowLabel(item)
        }
      }
    case "unpair":
      Button(role: .destructive) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showUnpairAlert = true
      } label: {
        VStack(alignment: .leading, spacing: 2) {
          Text(item.title)
          Text(item.section).font(.caption).foregroundStyle(.secondary)
        }
      }
    case "network":
      NavigationLink {
        NetworkDiagnosticsView(
          device: device, snapshot: snapshot, onTransportUpdated: { refreshTransportState() })
      } label: {
        searchRowLabel(item)
      }
    case "permissions":
      NavigationLink {
        connectionPermissionsView
      } label: {
        searchRowLabel(item)
      }
    case "models":
      NavigationLink {
        LibraryScreen(device: device, kind: "models")
      } label: {
        searchRowLabel(item)
      }
    case "board":
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        board = true
      } label: {
        HStack {
          searchRowLabel(item)
          Spacer()
          Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
        }
      }
      .tint(.primary)
    case "memory":
      NavigationLink {
        MemorySettings(device: device)
      } label: {
        searchRowLabel(item)
      }
    case "hooks":
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showHooksSheet = true
      } label: {
        HStack {
          searchRowLabel(item)
          Spacer()
          Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
        }
      }
      .tint(.primary)
    case "notifications":
      NavigationLink {
        ModexNotificationSettingsView(device: device, snapshot: snapshot)
      } label: {
        searchRowLabel(item)
      }
    case "pushChannels":
      NavigationLink {
        ExternalPushChannelsView(device: device)
      } label: {
        searchRowLabel(item)
      }
    case "theme":
      VStack(alignment: .leading, spacing: 8) {
        searchRowLabel(item)
        Picker("外观模式", selection: $theme) {
          ForEach(MobileTheme.allCases) { Text($0.displayName).tag($0) }
        }
        .pickerStyle(.segmented)
        .onChange(of: theme) { _, _ in
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
      }
      .padding(.vertical, 2)
    case "fontScale":
      Picker("字号缩放", selection: $fontSizeScale) {
        ForEach(SettingsFontSizeScale.allCases) { scale in
          Text(scale.displayName).tag(scale)
        }
      }
      .pickerStyle(.menu)
      .onChange(of: fontSizeScale) { _, _ in
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
      }
    case "home":
      NavigationLink {
        HomeListSettings(
          multiple: hosts.devices.count > 1, canShowBranch: snapshot?.workspace == true)
      } label: {
        searchRowLabel(item)
      }
    case "chat":
      NavigationLink {
        ChatInterfaceSettings()
      } label: {
        searchRowLabel(item)
      }
    case "input":
      NavigationLink {
        InputInteractionSettings(device: device)
      } label: {
        searchRowLabel(item)
      }
    case "voiceEngine":
      NavigationLink {
        VoiceSettingsView(device: device)
      } label: {
        searchRowLabel(item)
      }
    case "guide":
      NavigationLink {
        GesturesGuide(full: snapshot?.full == true, multiple: hosts.devices.count > 1)
      } label: {
        searchRowLabel(item)
      }
    case "storage":
      NavigationLink {
        FilesAndStorageSettingsView(localCacheBytes: $localCacheBytes)
      } label: {
        searchRowLabel(item)
      }
    case "clearCache":
      Button(role: .destructive) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showClearCacheAlert = true
      } label: {
        VStack(alignment: .leading, spacing: 2) {
          Text(item.title)
          Text(item.section).font(.caption).foregroundStyle(.secondary)
        }
      }
    case "privacy":
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showPrivacySheet = true
      } label: {
        HStack {
          searchRowLabel(item)
          Spacer()
          Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
        }
      }
      .tint(.primary)
    default:
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showLicensesSheet = true
      } label: {
        HStack {
          searchRowLabel(item)
          Spacer()
          Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
        }
      }
      .tint(.primary)
    }
  }

  private func searchRowLabel(_ item: SearchEntry) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(item.title).foregroundStyle(.primary)
      Text(item.section).font(.caption).foregroundStyle(.secondary)
    }
  }

  private func finishBoard() {
    guard let pendingTask else { return }
    self.pendingTask = nil
    openTask(pendingTask)
  }

  // MARK: - 连接与权限（20 项只读能力授权）

  private func access(
    _ label: LocalizedStringKey, _ value: Bool?, _ fallback: LocalizedStringKey = "仅电脑端"
  ) -> some View {
    LabeledContent(label) {
      Text(value == true ? "已授权" : fallback)
        .foregroundStyle(value == true ? Color.green : .secondary)
    }
  }

  private var connectionPermissionsView: some View {
    let latest = ModexE2EE.shared.latestDevice(device)
    return Form {
      Section("已配对的电脑") {
        LabeledContent("主机", value: latest.name)
        if !latest.host.displayEndpoint.isEmpty {
          LabeledContent("地址") {
            Text(latest.host.displayEndpoint)
              .font(.caption.monospaced())
              .foregroundStyle(.secondary)
          }
        }
        LabeledContent("访问范围", value: scope)
        if snapshot?.documents == true {
          LabeledContent("对话文档与图片", value: String(localized: "随对话开放"))
        }
        DisclosureGroup("证书指纹") {
          Text(latest.host.pin).font(.caption.monospaced()).textSelection(.enabled)
        }
      }
      Section {
        DisclosureGroup("对话与后台任务") {
          access("管理会话目标", snapshot?.goals)
          access("命令审批与回答", snapshot?.review)
          access("压缩上下文", snapshot?.compact)
          access("单轮速度选择", snapshot?.turnSpeed)
          access("查看后台命令", snapshot?.terminalCommands)
          access("停止后台任务", snapshot?.terminalStop)
          access("账号 Token 历史", snapshot?.usageHistory)
          access("Cockpit Tools 备用账号配额", snapshot?.cockpitQuotas)
          access("账号切换", snapshot?.accountSwitch)
          access("领取重置额度", snapshot?.resetCredit)
        }
        DisclosureGroup("文件与工作区") {
          access("搜索项目文件名", snapshot?.files)
          access("搜索代码和预览项目文件", snapshot?.workspace)
          access("文件改动预览", snapshot?.changes)
          access("一次性文件审批", snapshot?.patchApproval)
        }
        DisclosureGroup("工具与配置") {
          access("启停个人 MCP 服务", snapshot?.mcpAdmin)
          access("MCP 工具详情", snapshot?.mcpDetails, "仅名称")
          access("管理个人技能", snapshot?.skillAdmin)
          access("启停已安装插件", snapshot?.pluginAdmin)
          access("安装与卸载插件", snapshot?.pluginLifecycle)
          access("修改全局记忆", snapshot?.memoryAdmin)
          access("查看会话定时任务", snapshot?.schedules)
          access("管理定时任务", snapshot?.scheduleAdmin)
        }
      } header: {
        Text("设备权限")
      } footer: {
        Text("所有桌面能力权限由电脑端权威管控，请在 Modex 网关的「已配对设备」中按需修改。")
      }
      if actions != nil {
        Section {
          Button("解除配对", role: .destructive) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showUnpairAlert = true
          }
        } footer: {
          Text("移除本机凭据，并尝试撤销电脑上的访问权限。若电脑离线，请稍后在网关中撤销该设备。")
        }
      }
    }
    .navigationTitle("连接与权限")
    .navigationBarTitleDisplayMode(.inline)
  }

  static func formatByteCount(_ bytes: Int64) -> String {
    let clamped = max(0, bytes)
    if clamped == 0 { return "0 KB" }
    let formatter = ByteCountFormatter()
    formatter.allowedUnits = [.useKB, .useMB, .useGB]
    formatter.countStyle = .file
    return formatter.string(fromByteCount: clamped)
  }
}

// MARK: - NWPathMonitor Wrapper for Live Device Network Status

@MainActor
private final class DeviceNetworkPathMonitor: ObservableObject {
  @Published private(set) var isConnected = true
  @Published private(set) var isWiFi = false
  @Published private(set) var isCellular = false
  @Published private(set) var isWired = false
  @Published private(set) var isVPN = false
  @Published private(set) var hasObserved = false

  private nonisolated(unsafe) var monitor: NWPathMonitor?
  private let queue = DispatchQueue(label: "com.modex.settings.network.path", qos: .utility)

  deinit {
    monitor?.cancel()
  }

  func start() {
    guard monitor == nil else { return }
    let pathMonitor = NWPathMonitor()
    pathMonitor.pathUpdateHandler = { [weak self] path in
      let satisfied = path.status == .satisfied
      let wifi = path.usesInterfaceType(.wifi)
      let cellular = path.usesInterfaceType(.cellular)
      let wired = path.usesInterfaceType(.wiredEthernet)
      let vpn = path.availableInterfaces.contains { iface in
        let name = iface.name.lowercased()
        return iface.type == .other
          || name.hasPrefix("utun")
          || name.hasPrefix("ipsec")
          || name.hasPrefix("ppp")
      }
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.isConnected = satisfied
        self.isWiFi = wifi
        self.isCellular = cellular
        self.isWired = wired
        self.isVPN = vpn
        self.hasObserved = true
      }
    }
    pathMonitor.start(queue: queue)
    monitor = pathMonitor
  }

  func stop() {
    monitor?.cancel()
    monitor = nil
  }

  var displayLabel: String {
    guard hasObserved else { return String(localized: "检测中…") }
    if !isConnected { return String(localized: "无网络连接") }
    let base: String
    if isWiFi {
      base = "Wi-Fi"
    } else if isWired {
      base = String(localized: "有线网络")
    } else if isCellular {
      base = String(localized: "蜂窝网络")
    } else if isVPN {
      return "VPN"
    } else {
      base = String(localized: "已联网")
    }
    return isVPN ? "\(base) (VPN)" : base
  }

  var redactedSummary: String {
    guard hasObserved else { return "unknown" }
    if !isConnected { return "offline" }
    var parts: [String] = []
    if isWiFi { parts.append("wifi") }
    if isWired { parts.append("wired") }
    if isCellular { parts.append("cellular") }
    if parts.isEmpty { parts.append("other") }
    if isVPN { parts.append("vpn") }
    return parts.joined(separator: "+")
  }
}

// MARK: - 网络连接与诊断二级页

struct NetworkDiagnosticsView: View {
  let device: Device
  let snapshot: Snapshot?
  var onTransportUpdated: (() -> Void)? = nil

  @StateObject private var pathMonitor = DeviceNetworkPathMonitor()
  @State private var transport: ModexConnectionPool.ActiveTransport?
  @State private var probedSnapshot: Snapshot?
  @State private var probing = false
  @State private var lastMeasuredMs: Int?
  @State private var probeError: String?
  @State private var lastProbeKind = "idle"
  @State private var exportedReport: SharedDocument?
  @State private var exportFailed = false

  private var latestDevice: Device {
    ModexE2EE.shared.latestDevice(device)
  }

  private var effectiveSnapshot: Snapshot? {
    probedSnapshot ?? snapshot
  }

  private var platformDisplay: String {
    switch effectiveSnapshot?.platform?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    {
    case "darwin", "macos", "mac": return "macOS"
    case "windows", "win": return "Windows"
    case "linux": return "Linux"
    default: return String(localized: "未知")
    }
  }

  private var desktopStatus: (text: String, color: Color) {
    guard let snap = effectiveSnapshot else {
      return (
        probeError != nil ? String(localized: "未连接") : String(localized: "等待响应"),
        probeError != nil ? .red : .secondary
      )
    }
    if snap.accountChanged == true { return (String(localized: "授权已暂停"), .orange) }
    return snap.connected
      ? (String(localized: "已就绪"), .green)
      : (String(localized: "未就绪（请确认桌面端 Codex 已打开）"), .orange)
  }

  private var effectiveLatencyMs: Int? {
    if let lastMeasuredMs { return lastMeasuredMs }
    if let rtt = transport?.rttMs, rtt > 0 { return rtt }
    return nil
  }

  var body: some View {
    let dev = latestDevice
    let lanAddresses = dev.host.addresses.filter(Host.lan)
    let hasE2EE = dev.e2eeKeyData != nil
    let hasRelay = !(dev.host.relayURL ?? "").isEmpty

    Form {
      Section {
        HStack(spacing: 8) {
          Circle()
            .fill(statusDotColor)
            .frame(width: 9, height: 9)
          Text(statusHeadline)
            .font(.system(size: 15, weight: .semibold))
          Spacer()
          if probing {
            ProgressView().controlSize(.small)
          }
        }

        LabeledContent("当前链路") {
          Text(activeTransportLabel)
            .foregroundStyle(transport?.isLAN == true ? Color.green : .secondary)
        }

        if let endpoint = transport?.displayEndpoint, !endpoint.isEmpty {
          LabeledContent("当前节点") {
            Text(endpoint)
              .font(.system(size: 13, design: .monospaced))
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.middle)
          }
        }

        LabeledContent("探活延迟") {
          if let ms = effectiveLatencyMs {
            Text("\(max(1, ms)) ms")
              .font(.system(size: 13, design: .monospaced))
              .monospacedDigit()
              .foregroundStyle(ms < 120 ? Color.green : ms < 350 ? Color.orange : Color.red)
          } else {
            Text("—").foregroundStyle(.secondary)
          }
        }

        LabeledContent("本机网络") {
          Text(pathMonitor.displayLabel)
            .foregroundStyle(pathMonitor.isConnected ? Color.secondary : Color.red)
        }

        LabeledContent("电脑端状态") {
          Text(desktopStatus.text)
            .foregroundStyle(desktopStatus.color)
            .multilineTextAlignment(.trailing)
        }

        LabeledContent("宿主机系统", value: platformDisplay)

        if let gwVer = effectiveSnapshot?.gatewayVersion, !gwVer.isEmpty {
          LabeledContent("网关版本") {
            Text(gwVer)
              .font(.system(size: 13, design: .monospaced))
              .foregroundStyle(.secondary)
          }
        }

        if let probeError {
          HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
              .font(.system(size: 13))
              .foregroundStyle(.orange)
              .padding(.top, 2)
            Text(probeError)
              .font(.caption)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
          .padding(.vertical, 2)
        }

        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          Task { await reconnectAndProbe() }
        } label: {
          HStack(spacing: 6) {
            Spacer()
            if probing {
              ProgressView().controlSize(.small)
              Text("测速重连中…").foregroundStyle(.secondary)
            } else {
              Image(systemName: "arrow.clockwise")
                .font(.system(size: 13.5, weight: .semibold))
              Text("重新测速并重连").fontWeight(.medium)
            }
            Spacer()
          }
          .foregroundStyle(.indigo)
        }
        .disabled(probing)
        .accessibilityIdentifier("network.reconnect")
      } header: {
        Text("实时链路状态")
      } footer: {
        Text("点击「重新测速并重连」会清空局域网路由缓存，重新探测最优通道并刷新主机状态。")
      }

      Section {
        if device.isDemo {
          HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
              HStack(spacing: 6) {
                Text("本地模拟通道")
                  .font(.subheadline)
                Text("当前生效")
                  .font(.system(size: 10.5, weight: .semibold))
                  .foregroundStyle(.indigo)
                  .padding(.horizontal, 6)
                  .padding(.vertical, 1.5)
                  .background(Color.indigo.opacity(0.12), in: Capsule())
              }
              Text("内存回环 · 零网络请求")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
            }
            Spacer()
            Text("Demo")
              .font(.caption2.monospaced())
              .foregroundStyle(.indigo)
          }
          .padding(.vertical, 1)
        } else {
          if lanAddresses.isEmpty {
            LabeledContent("局域网地址", value: String(localized: "未配置（仅远程中继）"))
          } else {
            ForEach(lanAddresses, id: \.self) { ip in
              let isActiveIP = transport?.isLAN == true && transport?.endpoint == ip
              HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                  HStack(spacing: 6) {
                    Text("局域网直连")
                      .font(.subheadline)
                    if isActiveIP {
                      Text("当前生效")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.indigo)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.indigo.opacity(0.12), in: Capsule())
                    }
                  }
                  Text("\(ip):\(dev.host.port)")
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Text("TLS 1.3")
                  .font(.caption2.monospaced())
                  .foregroundStyle(.secondary)
              }
              .padding(.vertical, 1)
            }
          }

          HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
              HStack(spacing: 6) {
                Text("云端中继")
                  .font(.subheadline)
                if transport?.isRelay == true {
                  Text("当前生效")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.teal)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.teal.opacity(0.14), in: Capsule())
                }
              }
              Text(dev.host.relayHost ?? String(localized: "未配置"))
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            }
            Spacer()
            if hasRelay {
              Text(hasE2EE ? "E2EE" : "未配密钥")
                .font(.caption2.monospaced())
                .foregroundStyle(hasE2EE ? Color.teal : Color.orange)
            }
          }
          .padding(.vertical, 1)
        }
      } header: {
        Text("配置路由")
      } footer: {
        Text("请求会优先尝试局域网地址；若超时或离开局域网，会自动回退至 E2EE 云端中继。")
      }

      Section {
        LabeledContent("TLS 证书锁定") {
          Text(dev.host.pin.count == 64 ? "SHA-256 已锁定" : "未锁定")
            .foregroundStyle(dev.host.pin.count == 64 ? Color.green : Color.orange)
        }
        LabeledContent("端到端加密 (E2EE)") {
          Text(hasE2EE ? "P-256 + AES-256-GCM" : "仅局域网模式")
            .foregroundStyle(hasE2EE ? Color.teal : Color.secondary)
        }
        DisclosureGroup("证书指纹摘要") {
          Text(dev.host.pin)
            .font(.caption.monospaced())
            .textSelection(.enabled)
        }
      } header: {
        Text("安全校验")
      }

      Section {
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          exportDiagnosticMarkdown()
        } label: {
          HStack(spacing: 8) {
            Image(systemName: "square.and.arrow.up")
              .font(.system(size: 14, weight: .medium))
            Text("导出诊断报告 (.md)")
              .fontWeight(.medium)
            Spacer()
          }
          .foregroundStyle(.indigo)
          .contentShape(Rectangle())
        }
        .accessibilityIdentifier("network.exportDiagnostics")
      } header: {
        Text("脱敏诊断报告")
      } footer: {
        Text("导出的 Markdown 报告仅包含网络类型、链路模式、延迟、版本与脱敏状态，严格剔除 Token、主机名、局域网 IP、中继域名、证书指纹与任何对话标题。")
      }
    }
    .navigationTitle("网络连接与诊断")
    .navigationBarTitleDisplayMode(.inline)
    .onAppear {
      pathMonitor.start()
      transport = ModexConnectionPool.shared.lastActiveTransport(for: latestDevice.host)
    }
    .onDisappear {
      pathMonitor.stop()
    }
    .sheet(item: $exportedReport) { doc in
      DiagnosticShareActivitySheet(url: doc.url)
        .ignoresSafeArea()
        .onDisappear { doc.remove() }
    }
    .alert("无法准备诊断报告", isPresented: $exportFailed) {
      Button("好", role: .cancel) {}
    }
  }

  private func exportDiagnosticMarkdown() {
    guard exportedReport == nil else { return }
    let payload = Data(redactedDiagnosticMarkdown().utf8)
    guard let doc = try? SharedDocument(data: payload, name: "Modex-Diagnostics.md") else {
      exportFailed = true
      return
    }
    exportedReport = doc
  }

  private var statusDotColor: Color {
    if device.isDemo { return .indigo }
    if effectiveSnapshot?.accountChanged == true { return .orange }
    if effectiveSnapshot?.connected == true { return .green }
    if probeError != nil { return .red }
    return .secondary
  }

  private var statusHeadline: String {
    if device.isDemo { return String(localized: "离线演示已就绪") }
    if effectiveSnapshot?.accountChanged == true { return String(localized: "授权已暂停") }
    if effectiveSnapshot?.connected == true { return String(localized: "已连接电脑网关") }
    if probeError != nil { return String(localized: "连接异常") }
    return String(localized: "等待连接")
  }

  private var activeTransportLabel: String {
    if device.isDemo { return String(localized: "本地离线模拟通道") }
    guard let transport else { return String(localized: "待探测") }
    return transport.isLAN
      ? String(localized: "局域网 TLS 1.3 直连") : String(localized: "E2EE 端到端加密中继")
  }

  @MainActor
  private func reconnectAndProbe() async {
    guard !probing else { return }
    probing = true
    probeError = nil
    defer { probing = false }

    ModexConnectionPool.shared.clearRouteCache()
    NotificationCenter.default.post(name: .modexRequestReconnect, object: nil)

    let started = ProcessInfo.processInfo.systemUptime
    do {
      let fresh = try await API.snapshot(latestDevice)
      let elapsedMs = max(1, Int(((ProcessInfo.processInfo.systemUptime - started) * 1000).rounded()))
      probedSnapshot = fresh
      lastMeasuredMs = elapsedMs
      lastProbeKind = "ok"
      transport = ModexConnectionPool.shared.lastActiveTransport(for: latestDevice.host)
      onTransportUpdated?()
      UINotificationFeedbackGenerator().notificationOccurred(.success)
    } catch {
      lastMeasuredMs = nil
      lastProbeKind = redactedErrorBucket(error)
      probeError = error.localizedDescription
      transport = ModexConnectionPool.shared.lastActiveTransport(for: latestDevice.host)
      onTransportUpdated?()
      UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
  }

  private func redactedErrorBucket(_ error: Error) -> String {
    guard let failure = error as? LinkFailure else { return "network_error" }
    switch failure {
    case .offline: return "offline"
    case .revoked: return "revoked"
    case .denied: return "denied"
    case .certificate: return "certificate"
    case .rejected: return "rejected"
    default: return "link_failure"
    }
  }

  /// Generates a strictly redacted diagnostic report containing ZERO tokens, hostnames, IPs,
  /// relay domains, certificate fingerprints, device IDs, or conversation titles.
  private func redactedDiagnosticMarkdown() -> String {
    let dev = latestDevice
    let snap = effectiveSnapshot
    let info = Bundle.main.infoDictionary ?? [:]
    let appVersion = info["CFBundleShortVersionString"] as? String ?? "unknown"
    let appBuild = info["CFBundleVersion"] as? String ?? "unknown"
    let iosVersion = UIDevice.current.systemVersion
    let deviceClass = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    let timestamp = ISO8601DateFormatter().string(from: Date())

    let lanCount = dev.host.addresses.filter(Host.lan).count
    let hasRelay = !(dev.host.relayURL ?? "").isEmpty
    let isOfficialRelay = dev.host.relayURL.map(RelayPoolResolver.isOfficialRelayHost) ?? false
    let hasE2EE = dev.e2eeKeyData != nil
    let hasPin = dev.host.pin.count == 64

    let transportKind: String = {
      guard let t = transport else { return "none" }
      return t.isLAN ? "lan_tls_1_3" : "e2ee_relay"
    }()
    let rttField = effectiveLatencyMs.map { "\($0) ms" } ?? "n/a"

    let scopeBucket: String = {
      guard let snap else { return "unknown" }
      if snap.accountChanged == true { return "paused" }
      if snap.full { return "full" }
      return (snap.scope ?? "").isEmpty ? "overview" : "single_thread"
    }()

    let grants: [Bool?] = [
      snap?.goals, snap?.review, snap?.compact, snap?.turnSpeed,
      snap?.terminalCommands, snap?.terminalStop, snap?.usageHistory, snap?.cockpitQuotas,
      snap?.accountSwitch, snap?.resetCredit,
      snap?.files, snap?.workspace, snap?.changes, snap?.patchApproval,
      snap?.mcpAdmin, snap?.mcpDetails, snap?.skillAdmin, snap?.pluginAdmin,
      snap?.pluginLifecycle, snap?.memoryAdmin, snap?.schedules, snap?.scheduleAdmin,
    ]
    let grantedCount = grants.filter { $0 == true }.count

    return """
      # Modex Network Diagnostic Report (Redacted)

      - **Generated (UTC)**: `\(timestamp)`
      - **Client**: `Modex iOS \(appVersion) (\(appBuild))` · `\(deviceClass)` · `iOS \(iosVersion)`
      - **Redaction Policy**: Tokens, hostnames, aliases, device IDs, LAN IPs, relay domains, certificate pins, and conversation titles are strictly excluded.

      ## Device Network
      - **Network Reachable**: `\(pathMonitor.isConnected)`
      - **Interface Summary**: `\(pathMonitor.redactedSummary)`

      ## Transport & Security
      - **Active Transport**: `\(transportKind)`
      - **Measured RTT**: `\(rttField)`
      - **Last Active Probe**: `\(lastProbeKind)`
      - **Configured LAN Endpoints**: `\(lanCount)`
      - **Relay Configured**: `\(hasRelay)` (`official_modex_pool=\(isOfficialRelay)`)
      - **E2EE Device Key Present**: `\(hasE2EE)`
      - **TLS Leaf SHA-256 Pin Present**: `\(hasPin)`

      ## Gateway Status
      - **Desktop Connected**: `\(snap.map { String($0.connected) } ?? "unknown")`
      - **Account Changed / Paused**: `\(snap?.accountChanged == true)`
      - **Host Platform**: `\(snap?.platform ?? "unknown")`
      - **Gateway Version**: `\(snap?.gatewayVersion ?? "unknown")`
      - **Access Scope Class**: `\(scopeBucket)`
      - **Granted Capabilities**: `\(grantedCount)/22`
      """
  }
}

private struct DiagnosticShareActivitySheet: UIViewControllerRepresentable {
  let url: URL
  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: [url], applicationActivities: nil)
  }
  func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - 文件与存储二级页

struct FilesAndStorageSettingsView: View {
  @Binding var localCacheBytes: Int64?
  @AppStorage(ModexCachePolicy.retentionDaysKey) private var retentionDays =
    ModexCachePolicy.defaultRetentionDays
  @AppStorage(ModexCachePolicy.mediaLimitMBKey) private var mediaLimitMB =
    ModexCachePolicy.defaultMediaLimitMB
  @State private var pruning = false

  var body: some View {
    Form {
      Section {
        Picker("缓存保留时长", selection: $retentionDays) {
          ForEach(ModexCachePolicy.retentionDayOptions, id: \.self) { days in
            Text(days == ModexCachePolicy.defaultRetentionDays ? "\(days) 天（默认）" : "\(days) 天")
              .tag(days)
          }
        }
        .accessibilityIdentifier("storage.retentionDays")
        .onChange(of: retentionDays) { _, _ in
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          Task { await applyPolicyAndRefresh() }
        }

        Picker("媒体缓存上限", selection: $mediaLimitMB) {
          ForEach(ModexCachePolicy.mediaLimitMBOptions, id: \.self) { mb in
            Text(mb == ModexCachePolicy.defaultMediaLimitMB ? "\(mb) MB（默认）" : "\(mb) MB")
              .tag(mb)
          }
        }
        .accessibilityIdentifier("storage.mediaLimitMB")
        .onChange(of: mediaLimitMB) { _, _ in
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          Task { await applyPolicyAndRefresh() }
        }

        HStack {
          Text("当前本地缓存")
          Spacer()
          if pruning {
            ProgressView().controlSize(.small)
          } else if let bytes = localCacheBytes {
            Text(MobileSettings.formatByteCount(bytes))
              .foregroundStyle(.secondary)
              .monospacedDigit()
          } else {
            ProgressView().controlSize(.small)
          }
        }
      } header: {
        Text("本地滚动缓存")
      } footer: {
        Text("历史对话记录与查看过的图片将按设定保留时长与媒体上限自动滚动清理，无需每次重新向网关拉取。")
      }
    }
    .navigationTitle("文件与存储")
    .navigationBarTitleDisplayMode(.inline)
    .task {
      localCacheBytes = await ModexSessionCache.shared.totalDiskUsageBytes()
    }
  }

  @MainActor
  private func applyPolicyAndRefresh() async {
    pruning = true
    defer { pruning = false }
    await ModexSessionCache.shared.pruneAllDevicesAsync()
    await ModexMediaDiskCache.shared.pruneAllDevicesAsync()
    localCacheBytes = await ModexSessionCache.shared.totalDiskUsageBytes()
  }
}

// MARK: - 生命周期 Hooks 只读看板

private struct ModexLifecycleHooksSheet: View {
  let device: Device
  @Environment(\.dismiss) private var dismiss
  @State private var hooks: [Resource]?
  @State private var unavailableMessage: String?
  @State private var loading = false

  var body: some View {
    NavigationStack {
      Group {
        if let unavailableMessage {
          ContentUnavailableView {
            Label("暂不可用", systemImage: "point.3.connected.trianglepath.dotted")
          } description: {
            Text(unavailableMessage)
          } actions: {
            Button("重试") {
              Task { await load() }
            }
            .buttonStyle(.borderedProminent)
            .tint(.indigo)
          }
        } else if let hooks {
          if hooks.isEmpty {
            ContentUnavailableView(
              "暂无生命周期 Hooks",
              systemImage: "point.3.connected.trianglepath.dotted",
              description: Text("当前电脑端 Codex 未检测到已启用的生命周期钩子配置。")
            )
          } else {
            List {
              Section {
                ForEach(hooks) { hook in
                  VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                      Text(hook.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                      Spacer(minLength: 6)
                      Text(hook.enabled ? "已启用" : "已停用")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(hook.enabled ? Color.green : Color.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                          (hook.enabled ? Color.green : Color.secondary).opacity(0.12),
                          in: Capsule()
                        )
                        .fixedSize()
                    }
                    if !hook.detail.isEmpty {
                      Text(hook.detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    if let events = hook.options, !events.isEmpty {
                      ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                          ForEach(events, id: \.self) { tag in
                            Text(tag)
                              .font(.system(size: 11, design: .monospaced))
                              .foregroundStyle(.indigo)
                              .padding(.horizontal, 7)
                              .padding(.vertical, 2.5)
                              .background(Color.indigo.opacity(0.10), in: Capsule())
                          }
                        }
                      }
                    }
                  }
                  .padding(.vertical, 3)
                }
              } header: {
                Text("已配置 Hooks（\(hooks.count)）")
              } footer: {
                Text("生命周期 Hooks 为电脑端本地配置，移动端仅提供只读查看，不支持远程修改。")
              }
            }
            .listStyle(.insetGrouped)
            .refreshable { await load() }
          }
        } else {
          ProgressView("正在读取生命周期 Hooks…")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .navigationTitle("生命周期 Hooks")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("完成") { dismiss() }.fontWeight(.semibold)
        }
      }
    }
    .presentationDragIndicator(.visible)
    .task {
      await load()
    }
  }

  @MainActor
  private func load() async {
    guard !loading else { return }
    loading = true
    unavailableMessage = nil
    defer { loading = false }
    do {
      let result = try await API.library(device, "hooks")
      guard !Task.isCancelled else { return }
      hooks = result
    } catch LinkFailure.rejected {
      guard !Task.isCancelled else { return }
      hooks = nil
      unavailableMessage = String(localized: "当前电脑端网关或 Codex 版本暂不支持读取生命周期 Hooks，请更新网关后重试。")
    } catch LinkFailure.denied {
      guard !Task.isCancelled else { return }
      hooks = nil
      unavailableMessage = String(localized: "需要完整账号访问权限才能查看生命周期 Hooks。")
    } catch {
      guard !Task.isCancelled else { return }
      hooks = nil
      unavailableMessage = error.localizedDescription
    }
  }
}

// MARK: - 隐私政策与开源许可

private struct ModexPrivacyPolicySheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL

  var body: some View {
    NavigationStack {
      List {
        Section("零遥测与直连加密") {
          Text(
            "Modex 不包含任何第三方广告 SDK、行为统计追踪或开发者数据分析服务。所有对话内容、代码片段、文件预览与终端输出仅在您的 iOS 设备与您手动配对的自托管 Modex 电脑网关之间传输。"
          )
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .padding(.vertical, 3)
        }

        Section("传输保护") {
          Text(
            "局域网通信采用 TLS 1.3 与叶证书 SHA-256 指纹锁定；远程中继采用基于 P-256 ECDH、HKDF-SHA256 与 AES-256-GCM 的零知识端到端加密（E2EE），中继节点无法解密您的消息内容。"
          )
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .padding(.vertical, 3)
        }

        Section("本地存储与缓存") {
          Text(
            "配对凭据与设备密钥仅保存在本机系统钥匙串（Keychain，仅解锁本机可用）；离线会话与图片缩略图受系统文件保护机制加密存储于本地缓存目录，您可随时在「设置 → 文件与存储」中一键清空，或随时解除设备配对。"
          )
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .padding(.vertical, 3)
        }

        Section("系统权限用途") {
          Text(
            "相机仅用于扫描网关配对二维码、对话拍照及扫描纸质文稿；相册仅用于在对话中选取照片发送、批注，或将用量报告与分享长图保存到相册；麦克风仅在您主动开启并使用语音输入转文字或实验性实时语音对话时采集音频，经配对网关转写或桥接，不会后台静默录音；本地网络仅用于探测与直连同一局域网下的配对网关；通知仅用于在任务完成、等待审批、等待回答或发生异常时向本机推送提醒。"
          )
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .padding(.vertical, 3)
        }

        Section {
          Button {
            if let url = URL(string: "https://github.com/GHSaiMo/codex-mobile") {
              openURL(url)
            }
          } label: {
            HStack {
              Text("在 GitHub 审查完整开源代码")
              Spacer()
              Image(systemName: "arrow.up.forward.square")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
        }
      }
      .navigationTitle("隐私政策")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("完成") { dismiss() }.fontWeight(.semibold)
        }
      }
    }
    .presentationDragIndicator(.visible)
  }
}

private struct ModexOpenSourceLicensesSheet: View {
  @Environment(\.dismiss) private var dismiss

  private struct LicenseNotice: Identifiable {
    let id: String
    let name: String
    let license: String
    let summary: String
    let fullText: String
  }

  private var notices: [LicenseNotice] {
    [
      LicenseNotice(
        id: "modex",
        name: "Modex (Codex Mobile)",
        license: "MIT License",
        summary: "Copyright (c) 2026 Codex Mobile Contributors",
        fullText: """
          MIT License

          Copyright (c) 2026 Codex Mobile Contributors

          Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

          The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

          THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
          """
      ),
      LicenseNotice(
        id: "multigravity",
        name: "Multigravity (antigravity-mobile)",
        license: "MIT License",
        summary: String(
          localized:
            "Copyright (c) 2026 Antigravity Mobile Contributors — SwiftUI 界面、分组设置、配对主机管理、Markdown 渲染引擎、长图/报告导出与工具看板组件改编自 Multigravity。"
        ),
        fullText: """
          MIT License

          Copyright (c) 2026 Antigravity Mobile Contributors

          Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

          The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

          THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
          """
      ),
      LicenseNotice(
        id: "go-toml",
        name: "github.com/pelletier/go-toml/v2",
        license: "MIT License",
        summary: String(
          localized: "Copyright (c) 2021 - 2023 Thomas Pelletier — 桌面端网关 TOML 配置解析依赖。"),
        fullText: """
          The MIT License (MIT)
          Copyright (c) 2021 - 2023 Thomas Pelletier
          Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:
          The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.
          THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED.
          """
      ),
      LicenseNotice(
        id: "gorilla-websocket",
        name: "github.com/gorilla/websocket",
        license: "BSD-2-Clause",
        summary: String(
          localized: "Copyright (c) 2013 The Gorilla WebSocket Authors — 桌面端网关 WebSocket 通信依赖。"),
        fullText: """
          Copyright (c) 2013 The Gorilla WebSocket Authors. All rights reserved.
          Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:
          - Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.
          - Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.
          THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES ARE DISCLAIMED.
          """
      ),
      LicenseNotice(
        id: "go-qrcode",
        name: "github.com/skip2/go-qrcode",
        license: "MIT License",
        summary: String(localized: "Copyright (c) 2014 Tom Harwood — 桌面端配对二维码生成依赖。"),
        fullText: """
          Copyright (c) 2014 Tom Harwood
          Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:
          The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.
          THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED.
          """
      ),
      LicenseNotice(
        id: "golang-x",
        name: "golang.org/x/net & golang.org/x/sys",
        license: "BSD-3-Clause",
        summary: String(localized: "Copyright 2009 The Go Authors — 桌面端网关网络与系统调用依赖。"),
        fullText: """
          Copyright 2009 The Go Authors.
          Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:
          - Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.
          - Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.
          - Neither the name of Google LLC nor the names of its contributors may be used to endorse or promote products derived from this software without specific prior written permission.
          THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES ARE DISCLAIMED.
          """
      ),
    ]
  }

  var body: some View {
    NavigationStack {
      List {
        ForEach(notices) { item in
          Section {
            DisclosureGroup {
              Text(item.fullText)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .padding(.vertical, 4)
            } label: {
              VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                  Text(item.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                  Spacer(minLength: 6)
                  Text(item.license)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                    .fixedSize()
                }
                Text(item.summary)
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .fixedSize(horizontal: false, vertical: true)
              }
              .padding(.vertical, 2)
            }
          }
        }
      }
      .navigationTitle("开源许可")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("完成") { dismiss() }.fontWeight(.semibold)
        }
      }
    }
    .presentationDragIndicator(.visible)
  }
}
