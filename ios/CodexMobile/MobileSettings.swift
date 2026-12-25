// Adapted from Multigravity's grouped SettingsSheet. See ../Multigravity-LICENSE.txt.
import SwiftUI

enum ToolDisplay: String, CaseIterable {
  case summary = "单行摘要"
  case expanded = "展开"
  case hidden = "省略"
}
struct MobileSettings: View {
  let device: Device
  let snapshot: Snapshot?
  let hosts: PairedHosts
  let actions: HostActions?
  let openTask: (Snapshot.Chat) -> Void
  @AppStorage("ui.theme") private var theme = MobileTheme.system
  @State private var disconnect = false
  @State private var board = false
  @State private var pendingTask: Snapshot.Chat?
  private var scope: String {
    guard let snapshot else { return "等待连接" }
    if snapshot.accountChanged == true { return "授权已暂停" }
    return snapshot.full ? "全部对话" : (snapshot.scope ?? "").isEmpty ? "仅概览" : "指定对话"
  }
  private var version: String {
    let info = Bundle.main.infoDictionary ?? [:]
    let name = info["CFBundleShortVersionString"] as? String ?? "—"
    let build = info["CFBundleVersion"] as? String ?? "—"
    return "\(name) (\(build))"
  }
  var body: some View {
    NavigationStack {
      List {
        Section {
          if let actions {
            NavigationLink {
              PairedHostsView(hosts: hosts, actions: actions)
            } label: {
              HStack {
                Text("已配对主机")
                Spacer()
                Image(systemName: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                Text(device.displayName).lineLimit(1).truncationMode(.middle).foregroundStyle(
                  .secondary)
                if hosts.devices.count > 1 {
                  Text("\(hosts.devices.count)").font(.caption.bold())
                    .padding(.horizontal, 7).padding(.vertical, 2).background(
                      .quaternary, in: Capsule())
                }
              }
            }.accessibilityIdentifier("settings.hosts")
          } else {
            LabeledContent("当前主机", value: device.displayName)
          }
          NavigationLink {
            host
          } label: {
            LabeledContent("连接与权限", value: scope)
          }.accessibilityIdentifier("settings.host")
        } header: {
          Text("设备配对")
        } footer: {
          if actions == nil { Text("如需切换主机，请先返回会话列表。") }
        }
        if snapshot?.full == true {
          FavoriteModelSection(device: device)
          Section("扩展与能力") {
            Button {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              board = true
            } label: {
              HStack {
                Text("工具与任务看板").foregroundStyle(.primary)
                Spacer()
                Text("MCP · 技能 · 插件").font(.subheadline).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
              }.contentShape(Rectangle())
            }.tint(.primary).accessibilityIdentifier("settings.board")
            NavigationLink("全局记忆") { MemorySettings(device: device) }
              .accessibilityIdentifier("settings.memory")
          }
        }
        Section("外观与界面") {
          Picker("外观", selection: $theme) {
            ForEach(MobileTheme.allCases) { Text($0.rawValue).tag($0) }
          }.pickerStyle(.segmented)
          NavigationLink("首页界面") {
            HomeListSettings(
              multiple: hosts.devices.count > 1, canShowBranch: snapshot?.workspace == true)
          }.accessibilityIdentifier("settings.home")
          NavigationLink("对话界面") { ChatInterfaceSettings() }
            .accessibilityIdentifier("settings.appearance")
          NavigationLink("输入与交互") { InputInteractionSettings() }
            .accessibilityIdentifier("settings.input")
        }
        Section("手势与使用技巧") {
          NavigationLink {
            GesturesGuide(full: snapshot?.full == true, multiple: hosts.devices.count > 1)
          } label: {
            Label("功能速查与手势指南", systemImage: "lightbulb.fill")
          }.accessibilityIdentifier("settings.guide")
        }
        Section("关于") {
          LabeledContent("应用名称", value: "Modex")
          LabeledContent("版本", value: version)
          Link(
            "使用指南",
            destination: URL(
              string: "https://github.com/GHSaiMo/codex-mobile/blob/main/docs/GUIDE_ZH.md")!)
          Link("项目主页", destination: URL(string: "https://modex.page/")!)
          Link(
            "Multigravity · 姊妹产品",
            destination: URL(string: "https://github.com/GHSaiMo/antigravity-mobile")!)
        }
      }
      .navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
    }
    .preferredColorScheme(theme.scheme)
    .sheet(isPresented: $board, onDismiss: finishBoard) {
      NavigationStack {
        LibraryScreen(
          device: device,
          openTask: { chat in
            pendingTask = chat
            board = false
          })
      }.modexPage()
    }
  }
  private func finishBoard() {
    guard let pendingTask else { return }
    self.pendingTask = nil
    openTask(pendingTask)
  }
  private func access(_ label: String, _ value: Bool?, _ fallback: String = "仅电脑端") -> some View {
    LabeledContent(label, value: value == true ? "已授权" : fallback)
  }
  private var host: some View {
    Form {
      Section("已配对的电脑") {
        LabeledContent("主机", value: device.name)
        LabeledContent("地址", value: device.host.addresses.first ?? "")
        LabeledContent("访问范围", value: scope)
        if snapshot?.documents == true {
          LabeledContent("对话文档与图片", value: "随对话开放")
        }
        DisclosureGroup("证书指纹") {
          Text(device.host.pin).font(.caption.monospaced()).textSelection(.enabled)
        }
      }
      Section {
        DisclosureGroup("对话与后台任务") {
          access("管理会话目标", snapshot?.goals)
          access("命令审批与回答", snapshot?.review)
          access("压缩上下文", snapshot?.compact)
          access("单轮速度选择", snapshot?.turnSpeed)
          access("切换会话权限", snapshot?.permissionModes)
          access("选择完全访问", snapshot?.fullAccess)
          access("查看后台命令", snapshot?.terminalCommands)
          access("停止后台任务", snapshot?.terminalStop)
          access("账号 Token 历史", snapshot?.usageHistory)
          access("Cockpit Tools 备用账号配额", snapshot?.cockpitQuotas)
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
        Text("在 Modex 网关的「已配对设备」中修改权限。")
      }
      if actions != nil {
        Section {
          Button("解除配对", role: .destructive) { disconnect = true }
        } footer: {
          Text("移除本机凭据，并尝试撤销电脑上的访问权限。若电脑离线，请稍后在网关中撤销该设备。")
        }
      }
    }.navigationTitle("连接与权限").navigationBarTitleDisplayMode(.inline)
      .confirmationDialog("确认解除配对？", isPresented: $disconnect) {
        Button("解除配对", role: .destructive) { actions?.remove(device) }
      }
  }
}
