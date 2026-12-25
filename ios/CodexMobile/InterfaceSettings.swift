// Adapted from Multigravity's Settings+NotificationsAndDisplay and
// TipsAndGesturesGuideView. See ../Multigravity-LICENSE.txt.
import SwiftUI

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

private struct PreferenceToggle: View {
  let title: String
  let subtitle: String
  @Binding var value: Bool
  var body: some View {
    Toggle(isOn: $value) {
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
  @AppStorage("home.statusBar") private var statusBar = false
  @AppStorage("home.branch") private var branchLabels = true
  @AppStorage("home.hostTitle") private var useHostTitle = true
  @AppStorage("home.projectTap") private var projectTap = false
  var body: some View {
    Form {
      if multiple {
        Section {
          PreferenceToggle(title: "首页显示当前主机名", subtitle: "轻点标题或左右轻扫切换主机。", value: $useHostTitle)
        }
      }
      Section {
        Picker("列表分组", selection: $grouping) {
          ForEach(ConversationGrouping.allCases) { Text($0.rawValue).tag($0) }
        }.accessibilityIdentifier("settings.grouping")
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
        Text("首页搜索框右侧也能调整分组、筛选项目和查看已归档会话。")
      }
    }.navigationTitle("首页界面").navigationBarTitleDisplayMode(.inline)
  }
}

struct ChatInterfaceSettings: View {
  @AppStorage("chat.tools") private var tools = ToolDisplay.summary
  @AppStorage("chat.showContext") private var showMeter = true
  @AppStorage("chat.timestamps") private var timestamps = true
  @AppStorage("chat.bubbleStyle") private var bubble = UserBubbleStyle.indigo
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    Form {
      Section {
        Menu {
          ForEach(UserBubbleStyle.allCases) { style in
            Button {
              bubble = style
            } label: {
              if style == bubble {
                Label(style.displayName, systemImage: "checkmark")
              } else {
                Text(style.displayName)
              }
            }
          }
        } label: {
          HStack {
            Text("消息气泡配色").foregroundStyle(.primary)
            Spacer()
            UserBubbleSwatchBadge(style: bubble)
            Text(bubble.displayName).foregroundStyle(.secondary)
            Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
          }
        }.tint(.primary).accessibilityIdentifier("settings.bubble")
        let palette = bubble.palette(for: scheme)
        HStack {
          Spacer()
          Text("在手机上继续这段对话").font(.system(size: 15.5))
            .foregroundStyle(palette.foreground).padding(.horizontal, 14).padding(.vertical, 10)
            .background(palette.background, in: RoundedRectangle(cornerRadius: 18))
        }
      }
      Section {
        Picker("工具执行详情", selection: $tools) {
          ForEach(ToolDisplay.allCases, id: \.self) { choice in
            Text(choice.rawValue).tag(choice)
          }
        }.accessibilityIdentifier("settings.tools")
      } footer: {
        Text("连续调用可合并成一行，点按查看步骤。省略时仍显示审批请求、执行失败和可查看的文件改动。")
      }
      Section {
        PreferenceToggle(
          title: "常驻上下文胶囊", subtitle: "关闭后仅在占用达到 70% 时显示。仍可轻点顶栏查看详情。", value: $showMeter)
        PreferenceToggle(title: "轮次时间", subtitle: "在每轮消息上方显示开始时间。", value: $timestamps)
      }
    }.navigationTitle("对话界面").navigationBarTitleDisplayMode(.inline)
  }
}

struct InputInteractionSettings: View {
  @AppStorage("composer.delivery") private var delivery = MessageDelivery.immediate
  @AppStorage("composer.floating") private var floating = false
  @AppStorage("composer.autofocus") private var autofocus = true
  @AppStorage("composer.slash") private var slash = true
  var body: some View {
    Form {
      Section {
        Picker("运行中发送消息", selection: $delivery) {
          ForEach(MessageDelivery.allCases) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented)
      } header: {
        Text("运行中发送消息")
      } footer: {
        Text("突出显示所选操作，另一种仍可点按。追加会影响当前轮，队列由 Codex 管理，当前轮正常完成后可能自动执行。图片只支持直接发送或追加。")
      }
      Section {
        PreferenceToggle(title: "底部悬浮输入框", subtitle: "把工具栏和输入框放在同一张圆角卡片中。", value: $floating)
        PreferenceToggle(title: "新建会话时打开键盘", subtitle: "选好项目后直接开始输入。", value: $autofocus)
        PreferenceToggle(title: "斜杠快捷按钮", subtitle: "关闭后仍可输入 / 调出命令。", value: $slash)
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
        }.frame(maxWidth: .infinity).padding(.vertical, 10)
      }
      Section("对话列表") {
        if multiple { tip("左右轻扫顶部标题", "快速切换已配对的电脑。轻点展开主机列表，也可以长按下滑选择。") }
        if full {
          tip("轻点或长按 +", "轻点选择项目。已筛选项目时直接在该项目新建。长按可直接开始独立会话。")
          tip("长按与滑动会话卡片", "左滑可归档或删除，右滑可置顶；长按支持重命名、移至项目、标为已读/未读、归档与永久删除。")
        } else {
          tip("长按会话卡片", "在本机置顶或复制标题。需要更多权限时可在电脑端调整。")
        }
      }
      Section("会话内") {
        tip("轻点标题下的轮次", "打开步骤导轨，搜索问题和回复，点按跳到对应轮次。")
        tip("长按消息", "选择文本后轻点词块，引用选区继续追问。回复也可以导出为文档或长图。")
        tip("轻点右上角概览", "打开任务、上下文和最近文档。下拉顶部短条可收起弹页。")
      }
      Section("输入与交互") {
        if full { tip("模型胶囊", "轻点切换首选和次选模型。长按上滑选模型，向右滑动选推理强度。") }
        tip("输入 /", "查看当前会话可用的命令。已授权文件搜索时，输入 @ 选择文件名。")
        tip("追加或排队", "运行时点转弯箭头追加到本轮。出现列表加号时，可将文字排到下一轮。")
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
