// Adapted from Multigravity's Settings+NotificationsAndDisplay and
// TipsAndGesturesGuideView. See ../Multigravity-LICENSE.txt.
import SwiftUI
import UIKit

enum MobileTheme: String, CaseIterable, Identifiable {
  case system = "跟随系统"
  case light = "浅色"
  case dark = "深色"
  var id: Self { self }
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
}

enum SettingsFontSizeScale: String, CaseIterable, Identifiable {
  case compact
  case standard
  case comfortable
  case large

  var id: Self { self }

  var displayName: String {
    switch self {
    case .compact: return "紧凑 (90%)"
    case .standard: return "标准 (100%)"
    case .comfortable: return "舒适 (115%)"
    case .large: return "大号 (130%)"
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
    case .updated: return "最近活跃"
    case .created: return "创建时间"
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
    case .ask: return "每次选择工作区"
    case .lastProject: return "记住上次工作区"
    case .independent: return "直接开始独立会话"
    }
  }

  var subtitle: String {
    switch self {
    case .ask: return "轻点悬浮「+」时打开工作区列表选择项目。"
    case .lastProject: return "自动沿用最近一次新建会话所使用的工作区。"
    case .independent: return "跳过项目选择，直接发起独立对话。"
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
  let title: String
  let subtitle: String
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
  @AppStorage("home.hostTitle") private var useHostTitle = true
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
              Label(mode.rawValue, systemImage: groupingIcon(mode)).tag(mode)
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
        PreferenceToggle(title: "项目聚合", subtitle: "轻点卡片上的项目名称，只查看这个项目的会话。", value: $projectTap)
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

        if floatingNewChat {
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
        }
      } header: {
        Text("快捷新建会话")
      } footer: {
        Text("开启后可在首页单手轻点悬浮「+」直达默认新建目标；未开启时仍可通过顶部工具栏「+」新建。")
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
            Text(choice.rawValue).tag(choice)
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
  @AppStorage("composer.delivery") private var delivery = MessageDelivery.immediate
  @AppStorage("composer.floating") private var floating = false
  @AppStorage("composer.autofocus") private var autofocus = true
  @AppStorage("composer.slash") private var slash = true
  @AppStorage("chat.confirmBeforeStop") private var confirmBeforeStop = false

  var body: some View {
    Form {
      Section {
        Picker("运行中发送消息", selection: $delivery) {
          ForEach(MessageDelivery.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .onChange(of: delivery) { _, _ in
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
      } header: {
        Text("运行中发送消息")
      } footer: {
        Text("突出显示所选操作，另一种仍可点按。追加会影响当前轮，队列由 Codex 管理，当前轮正常完成后可能自动执行。图片只支持直接发送或追加。")
      }

      Section("输入栏") {
        PreferenceToggle(title: "底部悬浮输入框", subtitle: "把工具栏和输入框放在同一张圆角卡片中。", value: $floating)
        PreferenceToggle(title: "新建会话时打开键盘", subtitle: "选好项目后直接开始输入。", value: $autofocus)
        PreferenceToggle(title: "斜杠快捷按钮", subtitle: "关闭后仍可输入 / 调出命令。", value: $slash)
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
    }.navigationTitle("输入与交互").navigationBarTitleDisplayMode(.inline)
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
          tip("长按会话卡片", "在本机置顶或复制标题。需要更多权限时可在电脑端网关调整。")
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
        tip("轻点 + 附件菜单", "支持现场拍照、扫描文稿、相册多图与批注、导入代码文档、引用项目文件以及直接粘贴剪贴板图片。")
        tip("输入 / 与 @", "输入 / 调出内置斜杠命令与本地快捷模板；已授权文件搜索时输入 @ 引用项目文件。")
        tip("追加或排队", "运行中可按设定追加到本轮或排入队列，也可按需即时切换另一种发送方式。")
      }
      Section("网络与本地存储") {
        tip("局域网与 E2EE 中继自动切换", "同局域网优先走 TLS 证书锁定直连，离开后自动切入端到端加密中继；可在「设置 → 网络」测速重连与导出脱敏诊断报告。")
        tip("本地滚动缓存管理", "可在「设置 → 文件与存储」自定义会话缓存保留时长与媒体缓存上限，或随时一键清空本机缓存。")
      }
    }.navigationTitle("手势与使用技巧").navigationBarTitleDisplayMode(.inline)
  }
  private func tip(_ title: String, _ detail: String) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(title).font(.subheadline.weight(.semibold))
      Text(detail).font(.subheadline).foregroundStyle(.secondary)
    }.padding(.vertical, 4)
  }
}
