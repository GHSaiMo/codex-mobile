// Adapted from Multigravity's Settings+NotificationsAndDisplay and
// TipsAndGesturesGuideView. See ../Multigravity-LICENSE.txt.
import SwiftUI
import UIKit

enum MobileTheme: String, CaseIterable, Identifiable {
  case system = "跟随系统"
  case light = "浅色"
  case dark = "深色"
  var id: Self { self }
  var displayName: String {
    switch self {
    case .system: return String(localized: "跟随系统")
    case .light: return String(localized: "浅色")
    case .dark: return String(localized: "深色")
    }
  }
  var scheme: ColorScheme? {
    switch self {
    case .system: return nil
    case .light: return .light
    case .dark: return .dark
    }
  }
}

enum MessageDelivery: String, CaseIterable, Identifiable {
  case immediate = "追加到本轮"
  case queue = "排队等待"
  var id: Self { self }
  var displayName: String {
    switch self {
    case .immediate: return String(localized: "追加到本轮")
    case .queue: return String(localized: "排队等待")
    }
  }
}

enum SettingsFontSizeScale: String, CaseIterable, Identifiable {
  case compact
  case standard
  case comfortable
  case large

  var id: Self { self }

  var displayName: String {
    switch self {
    case .compact: return String(localized: "紧凑 (90%)")
    case .standard: return String(localized: "标准 (100%)")
    case .comfortable: return String(localized: "舒适 (115%)")
    case .large: return String(localized: "大号 (130%)")
    }
  }

  var multiplier: CGFloat {
    switch self {
    case .compact: return 0.90
    case .standard: return 1.00
    case .comfortable: return 1.15
    case .large: return 1.30
    }
  }
}

enum SettingsHomeSortOrder: String, CaseIterable, Identifiable {
  case updated
  case created

  var id: Self { self }

  var displayName: String {
    switch self {
    case .updated: return String(localized: "最近活跃")
    case .created: return String(localized: "创建时间")
    }
  }

  var iconName: String {
    switch self {
    case .updated: return "clock.arrow.circlepath"
    case .created: return "calendar"
    }
  }
}

enum SettingsDefaultNewTarget: String, CaseIterable, Identifiable {
  case ask
  case lastProject
  case independent

  var id: Self { self }

  var displayName: String {
    switch self {
    case .ask: return String(localized: "每次选择工作区")
    case .lastProject: return String(localized: "记住上次工作区")
    case .independent: return String(localized: "直接开始独立会话")
    }
  }

  var subtitle: String {
    switch self {
    case .ask: return String(localized: "轻点「+」时打开工作区列表选择项目。")
    case .lastProject: return String(localized: "自动沿用最近一次新建会话所使用的工作区。")
    case .independent: return String(localized: "跳过项目选择，直接发起独立对话。")
    }
  }

  var iconName: String {
    switch self {
    case .ask: return "square.grid.2x2"
    case .lastProject: return "clock.arrow.circlepath"
    case .independent: return "bubble.left.and.bubble.right.fill"
    }
  }
}

private struct PreferenceToggle: View {
  let title: LocalizedStringKey
  let subtitle: LocalizedStringKey
  @Binding var value: Bool
  var body: some View {
    Toggle(
      isOn: Binding(
        get: { value },
        set: { next in
          if next != value {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            value = next
          }
        })
    ) {
      VStack(alignment: .leading, spacing: 4) {
        Text(title)
        Text(subtitle).font(.caption).foregroundStyle(.secondary).fixedSize(
          horizontal: false, vertical: true)
      }.padding(.vertical, 3)
    }
  }
}

struct HomeListSettings: View {
  let multiple: Bool
  let canShowBranch: Bool
  @AppStorage("home.groupBy") private var grouping = ConversationGrouping.none
  @AppStorage("home.sortOrder") private var sortOrder = SettingsHomeSortOrder.updated
  @AppStorage("home.statusBar") private var statusBar = false
  @AppStorage("home.branch") private var branchLabels = true
  @AppStorage("home.hostTitle") private var useHostTitle = false
  @AppStorage("home.projectTap") private var projectTap = false
  @AppStorage("home.paceCursor") private var paceCursor = true
  @AppStorage("home.floatingNewChat") private var floatingNewChat = false
  @AppStorage("home.defaultNewTarget") private var defaultNewTarget = SettingsDefaultNewTarget.ask

  private func groupingIcon(_ mode: ConversationGrouping) -> String {
    switch mode {
    case .none: return "list.bullet"
    case .project: return "folder.fill"
    case .state: return "circle.dotted"
    }
  }

  var body: some View {
    Form {
      Section("标题与配额") {
        PreferenceToggle(
          title: "首页大标题显示当前主机名",
          subtitle: multiple
            ? "开启后顶部大标题直接显示当前主机名称，轻点或左右轻扫可切换主机；关闭则显示 Modex。"
            : "开启后顶部大标题直接显示当前主机名称；关闭则显示 Modex。",
          value: $useHostTitle
        )
        PreferenceToggle(
          title: "配额条匀速刻度针",
          subtitle: "在首页与配额条上显示时间均速基准刻度针，直观对照当前消耗节奏。",
          value: $paceCursor
        )
      }

      Section {
        VStack(alignment: .leading, spacing: 4) {
          Picker("列表分组", selection: $grouping) {
            ForEach(ConversationGrouping.allCases) { mode in
              Label(mode.displayName, systemImage: groupingIcon(mode)).tag(mode)
            }
          }
          .accessibilityIdentifier("settings.grouping")
          .onChange(of: grouping) { _, _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
          }
          Text("选择「项目」或「状态」时自动启用可折叠分组与快捷筛选操作。")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)

        Picker("会话默认排序", selection: $sortOrder) {
          ForEach(SettingsHomeSortOrder.allCases) { order in
            Label(order.displayName, systemImage: order.iconName).tag(order)
          }
        }
        .accessibilityIdentifier("settings.sortOrder")
        .onChange(of: sortOrder) { _, _ in
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }

        PreferenceToggle(title: "状态筛选", subtitle: "在首页显示已加载会话的状态和数量。", value: $statusBar)
          .accessibilityIdentifier("settings.status")
        if canShowBranch {
          PreferenceToggle(
            title: "分支标签", subtitle: "显示 Codex 在创建对话时记录的 Git 分支。", value: $branchLabels)
        }
        PreferenceToggle(
          title: "项目聚合",
          subtitle: "轻点卡片上的项目图标筛选会话，再点一次取消筛选。轻点项目名打开会话。",
          value: $projectTap)
      } header: {
        Text("列表展示")
      } footer: {
        Text("在首页搜索框左侧按钮中也可快速调整分组、排序、筛选项目和查看已归档会话。")
      }

      Section {
        PreferenceToggle(
          title: "悬浮快捷新建按钮",
          subtitle: "在首页右下角拇指区显示悬浮「+」按钮，单手直达新建会话。",
          value: $floatingNewChat
        )
        .accessibilityIdentifier("settings.floatingNewChat")

        VStack(alignment: .leading, spacing: 4) {
          Picker("默认新建目标", selection: $defaultNewTarget) {
            ForEach(SettingsDefaultNewTarget.allCases) { target in
              Label(target.displayName, systemImage: target.iconName).tag(target)
            }
          }
          .accessibilityIdentifier("settings.defaultNewTarget")
          .onChange(of: defaultNewTarget) { _, _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
          }
          Text(defaultNewTarget.subtitle)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
      } header: {
        Text("快捷新建会话")
      } footer: {
        Text("「默认新建目标」同时适用于顶栏与悬浮「+」按钮；在已筛选项目状态下会优先在该项目内新建。")
      }
    }.navigationTitle("首页界面").navigationBarTitleDisplayMode(.inline)
  }
}

struct ChatInterfaceSettings: View {
  @AppStorage("chat.tools") private var tools = ToolDisplay.summary
  @AppStorage("chat.showContext") private var showMeter = true
  @AppStorage("chat.timestamps") private var timestamps = true
  @AppStorage("chat.bubbleStyle") private var bubble = UserBubbleStyle.indigo
  @AppStorage("chat.launchpad") private var launchpad = true
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Form {
      Section {
        HStack(spacing: 12) {
          VStack(alignment: .leading, spacing: 2) {
            Text("消息气泡配色")
            Text("切换自己发出消息的气泡背景色（深浅模式自动适配）")
              .font(.caption)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
          Spacer(minLength: 8)
          Menu {
            Picker("消息气泡配色", selection: $bubble) {
              ForEach(UserBubbleStyle.allCases) { style in
                Label {
                  Text(style.displayName)
                } icon: {
                  Image(uiImage: Self.menuSwatchImage(for: style, colorScheme: scheme))
                    .renderingMode(.original)
                }
                .tag(style)
              }
            }
          } label: {
            HStack(spacing: 6) {
              UserBubbleSwatchBadge(style: bubble)
              Text(bubble.displayName)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
              Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
          }
          .accessibilityIdentifier("settings.bubble")
          .onChange(of: bubble) { _, _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
          }
        }
        .padding(.vertical, 2)

        let palette = bubble.palette(for: scheme)
        HStack {
          Spacer()
          Text("在手机上继续这段对话").font(.system(size: 15.5))
            .foregroundStyle(palette.foreground).padding(.horizontal, 14).padding(.vertical, 10)
            .background(palette.background, in: RoundedRectangle(cornerRadius: 18))
            .overlay {
              if let border = palette.borderColor {
                RoundedRectangle(cornerRadius: 18).strokeBorder(border, lineWidth: 0.8)
              }
            }
        }
      } header: {
        Text("消息外观")
      }

      Section {
        Picker("工具执行详情", selection: $tools) {
          ForEach(ToolDisplay.allCases, id: \.self) { choice in
            Text(choice.displayName).tag(choice)
          }
        }
        .accessibilityIdentifier("settings.tools")
        .onChange(of: tools) { _, _ in
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
      } footer: {
        Text("连续调用可合并成一行，点按查看步骤。省略时仍显示审批请求、执行失败和可查看的文件改动。")
      }

      Section("会话元素") {
        PreferenceToggle(
          title: "常驻上下文胶囊", subtitle: "关闭后仅在占用达到 70% 时显示。仍可轻点顶栏查看详情。", value: $showMeter)
        PreferenceToggle(title: "轮次时间", subtitle: "在每轮消息上方显示开始时间。", value: $timestamps)
        PreferenceToggle(
          title: "新建对话启动台",
          subtitle: "在新对话空白页展示快捷指令与常用模板；关闭后直接展示空白输入态。",
          value: $launchpad
        )
        .accessibilityIdentifier("settings.launchpad")
      }
    }.navigationTitle("对话界面").navigationBarTitleDisplayMode(.inline)
  }

  @MainActor
  private static func menuSwatchImage(for style: UserBubbleStyle, colorScheme: ColorScheme) -> UIImage
  {
    let isDark = (colorScheme == .dark)
    let palette = style.palette(for: colorScheme)
    let bg = UIColor(palette.background)
    let fg = UIColor(palette.foreground)
    let border = palette.borderColor.map { UIColor($0) }
    let size = CGSize(width: 28, height: 18)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 3.0
    format.opaque = false
    let renderer = UIGraphicsImageRenderer(size: size, format: format)
    let img = renderer.image { _ in
      let rect = CGRect(origin: .zero, size: size).insetBy(dx: 0.75, dy: 0.75)
      let path = UIBezierPath(roundedRect: rect, cornerRadius: rect.height / 2.0)
      bg.setFill()
      path.fill()

      let strokeColor: UIColor =
        border ?? (isDark ? UIColor.white.withAlphaComponent(0.18) : UIColor.black.withAlphaComponent(0.10))
      strokeColor.setStroke()
      path.lineWidth = 0.85
      path.stroke()

      let lineRect = CGRect(x: 7.5, y: (size.height - 2.4) / 2.0, width: 13.0, height: 2.4)
      let linePath = UIBezierPath(roundedRect: lineRect, cornerRadius: 1.2)
      fg.withAlphaComponent(palette.isLightSurface ? 0.72 : 0.88).setFill()
      linePath.fill()
    }
    return img.withRenderingMode(.alwaysOriginal)
  }
}

struct InputInteractionSettings: View {
  let device: Device?

  init(device: Device? = nil) {
    self.device = device
  }

  @AppStorage("composer.delivery") private var delivery = MessageDelivery.immediate
  @AppStorage("composer.floating") private var floating = false
  @AppStorage("composer.glassAttachmentPopover") private var useGlassAttachmentPopover = false
  @AppStorage("composer.autofocus") private var autofocus = true
  @AppStorage("composer.slash") private var slash = true
  @AppStorage("chat.confirmBeforeStop") private var confirmBeforeStop = false

  @AppStorage("voice.enabled") private var voiceEnabled = false
  @AppStorage("voice.wechatHoldToTalk") private var wechatHoldToTalk = false
  @AppStorage("voice.autoSendOnRelease") private var autoSendOnRelease = false
  @AppStorage("voice.codexRealtimeEnabled") private var codexRealtimeEnabled = false

  @State private var voiceStore = ModexVoiceSettingsStore.shared

  private var resolvedDevice: Device? {
    device ?? (try? Keychain.read().current)
  }

  private var activeRealtimeVoiceLabel: String {
    let current = voiceStore.currentRealtimeVoice.trimmingCharacters(in: .whitespacesAndNewlines)
    if let match = voiceStore.realtimeVoices.first(where: {
      $0.id.caseInsensitiveCompare(current) == .orderedSame
    }) {
      return match.displayLabel
    }
    if !current.isEmpty { return current }
    return voiceStore.realtimeVoices.first?.displayLabel ?? String(localized: "默认音色")
  }

  var body: some View {
    Form {
      Section {
        Picker("运行中发送消息", selection: $delivery) {
          ForEach(MessageDelivery.allCases) { Text($0.displayName).tag($0) }
        }
        .pickerStyle(.segmented)
        .onChange(of: delivery) { _, _ in
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
      } header: {
        Text("运行中发送消息")
      } footer: {
        Text("运行中轻点发送键遵循上方默认策略；长按发送键 0.38 秒蓄力可随时立即追加到本轮（无论当前设为排队还是追加）。文字、技能与图片均可排队发送。")
      }

      Section("输入栏") {
        PreferenceToggle(title: "底部悬浮输入框", subtitle: "把工具栏和输入框放在同一张圆角卡片中。", value: $floating)
        PreferenceToggle(
          title: "轻量气泡附件菜单",
          subtitle: "点 + 弹出轻巧玻璃气泡菜单；关闭时默认显示 4 键与快捷相册网格",
          value: $useGlassAttachmentPopover
        )
        .accessibilityIdentifier("settings.glassAttachmentPopover")
        PreferenceToggle(title: "新建会话时打开键盘", subtitle: "选好项目后直接开始输入。", value: $autofocus)
        PreferenceToggle(title: "斜杠快捷按钮", subtitle: "关闭后仍可输入 / 调出命令。", value: $slash)
      }

      Section {
        PreferenceToggle(
          title: "启用语音输入",
          subtitle: "开启后可在输入框使用自定义 STT 语音转文字，或按需启用按住说话条与实时语音对话。",
          value: $voiceEnabled
        )
        .accessibilityIdentifier("settings.voiceEnabled")

        if voiceEnabled {
          if let activeDevice = resolvedDevice {
            NavigationLink {
              VoiceSettingsView(device: activeDevice)
            } label: {
              HStack(spacing: 8) {
                Text("语音识别引擎（自定义 STT）")
                  .lineLimit(1)
                  .minimumScaleFactor(0.85)
                  .layoutPriority(1)
                Spacer(minLength: 8)
                Text(voiceStore.summaryLabel)
                  .font(.subheadline)
                  .foregroundStyle(voiceStore.state.ready ? Color.indigo : Color.secondary)
                  .lineLimit(1)
                  .truncationMode(.middle)
              }
            }
            .accessibilityIdentifier("settings.voiceEngine")
          }

          PreferenceToggle(
            title: "独立语音输入按钮",
            subtitle: "在输入框左侧显示微信式语音切换键，切换后按住长条零延迟说话；键盘态自动隐藏框内麦克风避免重复。",
            value: $wechatHoldToTalk
          )
          .accessibilityIdentifier("settings.voiceWechatHoldToTalk")

          PreferenceToggle(
            title: "松手后直接发送",
            subtitle: "默认关闭：松手后将转写文字填入输入框供确认；开启后在无报错且未手动编辑时松手自动发送。",
            value: $autoSendOnRelease
          )
          .accessibilityIdentifier("settings.voiceAutoSendOnRelease")

          Toggle(
            isOn: Binding(
              get: { codexRealtimeEnabled },
              set: { next in
                if next != codexRealtimeEnabled {
                  UIImpactFeedbackGenerator(style: .light).impactOccurred()
                  codexRealtimeEnabled = next
                  if next, let activeDevice = resolvedDevice {
                    Task { await voiceStore.fetchRealtimeVoices(for: activeDevice) }
                  }
                }
              }
            )
          ) {
            VStack(alignment: .leading, spacing: 4) {
              HStack(spacing: 6) {
                Text("实验性：Codex 实时语音对话")
                Text("实验性")
                  .font(.caption2.weight(.semibold))
                  .foregroundStyle(.orange)
                  .padding(.horizontal, 6)
                  .padding(.vertical, 1.5)
                  .background(Color.orange.opacity(0.14), in: Capsule())
                  .fixedSize()
              }
              Text("通过电脑端网关桥接 Codex App Server 实时双工语音通话；输入框空闲时轻点麦克风通话，长按仍为 STT 听写。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 3)
          }
          .tint(.indigo)
          .accessibilityIdentifier("settings.voiceCodexRealtime")

          if codexRealtimeEnabled, let activeDevice = resolvedDevice {
            realtimeVoicePickerRow(device: activeDevice)
          }
        }
      } header: {
        Text("语音输入")
      } footer: {
        if voiceEnabled {
          Text("自定义 STT 经配对网关转发至自选 OpenAI 兼容识别服务（支持本机 SenseVoice / whisper.cpp / SiliconFlow / Groq / OpenAI），同时兼容局域网 TLS 与 E2EE 远程中继。")
        } else {
          Text("默认关闭，不会请求麦克风权限；开启后可配置自定义语音识别引擎与交互方式。")
        }
      }

      Section {
        PreferenceToggle(
          title: "点击停止时二次确认",
          subtitle: "开启后，点击对话停止按钮时会先弹出确认提示，防止误触中断正在运行的任务。",
          value: $confirmBeforeStop
        )
        .accessibilityIdentifier("settings.confirmBeforeStop")
      } header: {
        Text("中断保护")
      }
    }
    .navigationTitle("输入与交互")
    .navigationBarTitleDisplayMode(.inline)
    .task(id: resolvedDevice?.id) {
      guard let activeDevice = resolvedDevice else { return }
      if voiceEnabled {
        await voiceStore.fetchVoiceSettings(for: activeDevice)
      }
      if voiceEnabled && codexRealtimeEnabled {
        await voiceStore.fetchRealtimeVoices(for: activeDevice)
      }
    }
    .onChange(of: voiceEnabled) { _, enabled in
      guard enabled, let activeDevice = resolvedDevice else { return }
      Task {
        await voiceStore.fetchVoiceSettings(for: activeDevice)
        if codexRealtimeEnabled {
          await voiceStore.fetchRealtimeVoices(for: activeDevice)
        }
      }
    }
  }

  @ViewBuilder
  private func realtimeVoicePickerRow(device: Device) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Codex 实时语音音色")
          Text("与 Codex 桌面端同步，下次实时语音对话生效")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 8)
        if voiceStore.isLoadingRealtimeVoices {
          ProgressView().controlSize(.small)
        } else if voiceStore.realtimeVoicesSupported == false {
          Text("暂不可用")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        } else if !voiceStore.realtimeVoices.isEmpty {
          Menu {
            ForEach(voiceStore.realtimeVoices) { option in
              Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                Task { await voiceStore.selectRealtimeVoice(option.id, for: device) }
              } label: {
                if option.id.caseInsensitiveCompare(voiceStore.currentRealtimeVoice) == .orderedSame
                {
                  Label(option.displayLabel, systemImage: "checkmark")
                } else {
                  Text(option.displayLabel)
                }
              }
            }
          } label: {
            HStack(spacing: 4) {
              Text(activeRealtimeVoiceLabel)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.indigo)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
              Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
          }
          .disabled(voiceStore.isSavingRealtimeVoice)
          .accessibilityIdentifier("settings.realtimeVoicePicker")
        } else {
          Button("刷新") {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Task { await voiceStore.fetchRealtimeVoices(for: device) }
          }
          .font(.subheadline)
          .foregroundStyle(.indigo)
        }
      }

      if voiceStore.realtimeVoicesSupported == false {
        Text("当前电脑端 Codex 或网关未返回可用音色列表，请确认桌面端 Codex 已登录且支持实时语音。")
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      if let notice = voiceStore.realtimeVoiceNotice, !notice.isEmpty {
        HStack(alignment: .top, spacing: 6) {
          Image(
            systemName: voiceStore.realtimeVoiceNoticeIsError
              ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
          )
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(voiceStore.realtimeVoiceNoticeIsError ? Color.orange : Color.indigo)
          .padding(.top, 1)
          Text(notice)
            .font(.caption)
            .foregroundStyle(voiceStore.realtimeVoiceNoticeIsError ? Color.orange : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .padding(.vertical, 2)
    .opacity(voiceStore.isSavingRealtimeVoice ? 0.65 : 1.0)
  }
}

struct GesturesGuide: View {
  let full: Bool
  let multiple: Bool
  var body: some View {
    List {
      Section {
        VStack(spacing: 10) {
          Image(systemName: "lightbulb.fill").font(.system(size: 28, weight: .semibold))
            .foregroundStyle(.orange).frame(width: 60, height: 60).background(
              .orange.opacity(0.14), in: Circle())
          Text("功能速查与手势指南").font(.headline)
          Text("掌握常用快捷手势、附件菜单与隐蔽效率入口")
            .font(.caption)
            .foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity).padding(.vertical, 10)
      }
      Section("对话列表") {
        if multiple {
          tip("顶部主机标题", "左右轻扫快速切换已配对的电脑；轻点展开主机列表，或长按下滑选择并查看各主机运行状态。")
        } else {
          tip("顶部主机标题", "轻点可查看当前主机状态或添加更多电脑主机；配对多台主机后支持左右轻扫切换。")
        }
        if full {
          tip("轻点或长按 +", "轻点选择项目，已筛选项目时直接在该项目新建；长按直接发起独立会话。也可在「首页界面」开启右下角悬浮新建按钮。")
          tip("长按与滑动会话卡片", "左滑可归档或删除，右滑可置顶；长按支持重命名、移至项目、标为已读/未读、归档与永久删除。")
        } else {
          tip("长按会话卡片", "在本机置顶或复制标题。更新电脑端网关后可解锁更多会话操作。")
        }
        tip("搜索框左侧筛选按钮", "快速切换列表分组、排序方式、状态筛选、项目聚合，或进入已归档会话只读预览。")
      }
      Section("会话内") {
        tip("轻点标题下的轮次", "打开步骤导轨，搜索问题与回复，点按直达对应轮次。")
        tip("长按消息与分词引用", "选择任意消息即可分词点选词块引用追问，也可导出 Markdown 文档或精美分享长图。")
        tip("轻点右上角概览", "查看上下文占用、文件改动、后台终端任务与最近文档，下拉顶部短条即可收起。")
        tip("快速跳转与中断保护", "使用右侧浮动跳转按钮直达顶部、上下轮或最新回复；可在「输入与交互」开启停止二次确认。")
      }
      Section("输入与交互") {
        if full {
          tip("模型胶囊手势", "轻点轮换首选与次选模型；长按上滑任选可用模型，向右滑动快捷切换推理强度。")
        }
        tip("轻点 + 附件菜单", "默认拉起 4 键与快捷相册网格（支持横滑多选与批注）；可在「输入与交互」切换为轻量玻璃气泡菜单。")
        tip("输入 / 与 @", "输入 / 调出内置斜杠命令与本地快捷模板；输入 @ 快速引用项目文件。")
        tip("追加或排队", "运行中轻点遵循默认策略，长按发送键 0.38 秒蓄力可随时立即追加到本轮。")
      }
      Section("网络与本地存储") {
        tip("局域网与 E2EE 中继自动切换", "同局域网优先走 TLS 证书锁定直连，离开后自动切入端到端加密中继；可在「设置 → 网络」测速重连与导出脱敏诊断报告。")
        tip("本地滚动缓存管理", "可在「设置 → 文件与存储」自定义会话缓存保留时长与媒体缓存上限，或随时一键清空本机缓存。")
      }
    }.navigationTitle("手势与使用技巧").navigationBarTitleDisplayMode(.inline)
  }
  private func tip(_ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(title).font(.subheadline.weight(.semibold))
      Text(detail).font(.subheadline).foregroundStyle(.secondary)
    }.padding(.vertical, 4)
  }
}
