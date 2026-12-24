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
  let openTask: (Snapshot.Chat) -> Void
  let remove: () -> Void
  @AppStorage("chat.tools") private var tools = ToolDisplay.summary
  @EnvironmentObject private var models: ModelDeck
  @State private var disconnect = false
  private var scope: String {
    guard let snapshot else { return "等待连接" }
    return snapshot.full ? "全部对话" : (snapshot.scope ?? "").isEmpty ? "仅概览" : "指定对话"
  }
  var body: some View {
    NavigationStack {
      List {
        Section {
          NavigationLink {
            host
          } label: {
            HStack(spacing: 13) {
              Image(systemName: "desktopcomputer").font(.system(size: 21, weight: .medium))
                .foregroundStyle(.indigo)
                .frame(width: 44, height: 44).background(.indigo.opacity(0.12), in: Circle())
              VStack(alignment: .leading, spacing: 4) {
                Text(device.name).font(.headline)
                HStack(spacing: 5) {
                  Circle().fill(snapshot?.connected == true ? Color.green : Color.gray).frame(
                    width: 6, height: 6)
                  Text((snapshot?.connected == true ? "已连接" : "等待连接") + " · " + scope)
                }.font(.caption).foregroundStyle(.secondary)
              }
              Spacer()
              Text("连接与权限").font(.footnote).foregroundStyle(.secondary)
            }.padding(.vertical, 4)
          }.accessibilityIdentifier("settings.host")
        }
        Section("偏好设置") {
          NavigationLink {
            Form {
              Section {
                Picker("工具执行详情", selection: $tools) {
                  ForEach(ToolDisplay.allCases, id: \.self) { choice in
                    Text(choice.rawValue).tag(choice)
                  }
                }.accessibilityIdentifier("settings.tools")
              } footer: {
                Text("连续调用可合并成一行，点按查看步骤。省略时仍会显示审批请求、失败和可查看的文件改动。")
              }
            }.navigationTitle("对话界面").navigationBarTitleDisplayMode(.inline)
          } label: {
            option("对话界面", "text.bubble.fill", .indigo, tools.rawValue)
          }.accessibilityIdentifier("settings.appearance")
          if snapshot?.full == true {
            NavigationLink {
              FavoriteModels(device: device)
            } label: {
              option("常用模型", "cpu.fill", .purple, models.favorites.first.map(models.label) ?? "")
            }.accessibilityIdentifier("settings.models")
          }
        }
        if snapshot?.full == true {
          Section("工具与能力") {
            NavigationLink {
              LibraryScreen(device: device, openTask: openTask)
            } label: {
              option("工具与任务看板", "square.grid.2x2.fill", .blue, "MCP · 技能 · 插件")
            }
            NavigationLink {
              MemorySettings(device: device)
            } label: {
              option("全局记忆", "brain.head.profile", .teal)
            }
          }
        }
      }
      .navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
    }
  }
  private func option(_ title: String, _ symbol: String, _ color: Color, _ value: String = "")
    -> some View
  {
    HStack(spacing: 11) {
      Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(.white)
        .frame(width: 30, height: 30).background(
          color.gradient, in: RoundedRectangle(cornerRadius: 8))
      Text(title).font(.system(size: 16)).layoutPriority(1)
      Spacer()
      if !value.isEmpty {
        Text(value).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(
          0.8)
      }
    }.padding(.vertical, 3)
  }
  private func access(_ label: String, _ value: Bool?, _ fallback: String = "仅电脑端") -> some View {
    LabeledContent(label, value: value == true ? "已授权" : fallback)
  }
  private var host: some View {
    Form {
      Section("已配对的 Mac") {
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
          access("查看后台命令", snapshot?.terminalCommands)
          access("停止后台任务", snapshot?.terminalStop)
          access("账号 Token 历史", snapshot?.usageHistory)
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
      Section {
        Button("解除配对", role: .destructive) { disconnect = true }
      } footer: {
        Text("移除本机凭据，并尝试撤销 Mac 上的访问权限。若 Mac 离线，请稍后在网关中撤销该设备。")
      }
    }.navigationTitle("连接与权限").navigationBarTitleDisplayMode(.inline)
      .confirmationDialog("确认解除配对？", isPresented: $disconnect) {
        Button("解除配对", role: .destructive) { remove() }
      }
  }
}
