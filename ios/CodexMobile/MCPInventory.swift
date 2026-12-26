// Adapted from Multigravity's MCP server and tool list. See ../Multigravity-LICENSE.txt.
import SwiftUI

private enum MCPAdminKey: EnvironmentKey {
  static let defaultValue = false
}
private enum MCPDeviceKey: EnvironmentKey {
  static let defaultValue: Device? = nil
}
extension EnvironmentValues {
  var mcpAdmin: Bool {
    get { self[MCPAdminKey.self] }
    set { self[MCPAdminKey.self] = newValue }
  }
  var mcpDevice: Device? {
    get { self[MCPDeviceKey.self] }
    set { self[MCPDeviceKey.self] = newValue }
  }
}

private struct MCPTabActivePreferenceKey: PreferenceKey {
  static let defaultValue = false
  static func reduce(value: inout Bool, nextValue: () -> Bool) {
    value = value || nextValue()
  }
}

struct MCPInventory: Decodable {
  let configured: Bool?
  struct Tool: Decodable {
    struct Parameter: Decodable {
      let name, type: String
      let required: Bool
    }
    let name, description: String
    let limited: Bool
    let parameters: [Parameter]
  }
  let state: String
  let release: String?
  let tools: [Tool]?
}
struct MCPServerSection: View {
  let item: Resource
  let search: String
  let busy: Bool
  let edit: () -> Void
  @Environment(\.mcpAdmin) private var manage
  @State private var expanded = false
  @State private var expandedToolIds = Set<String>()
  private var state: String { item.server?.state ?? "unknown" }
  private var status: String {
    switch state {
    case "connected": return String(localized: "已连接")
    case "starting": return String(localized: "连接中")
    case "notStarted": return String(localized: "未启动")
    case "authenticationRequired": return String(localized: "需要登录")
    case "failed": return String(localized: "连接失败")
    case "cancelled": return String(localized: "已取消")
    case "disabled": return String(localized: "已停用")
    default:
      return item.server?.configured == false
        ? String(localized: "配置已停用") : String(localized: "未报告状态")
    }
  }
  private var badgeColor: Color {
    switch state {
    case "connected": return .green
    case "failed": return .red
    case "authenticationRequired", "starting": return .orange
    default: return .secondary
    }
  }
  var body: some View {
    let tools = (item.options ?? []).filter {
      search.isEmpty || item.name.localizedCaseInsensitiveContains(search)
        || item.detail.localizedCaseInsensitiveContains(search)
        || $0.localizedCaseInsensitiveContains(search)
    }
    Section {
      VStack(alignment: .leading, spacing: 6) {
        HStack(alignment: .center, spacing: 8) {
          Text(item.name)
            .font(.system(size: 16, weight: .bold))
            .foregroundColor(.primary)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)

          if let ver = item.server?.release, !ver.isEmpty {
            Text("v\(ver)")
              .font(.system(size: 11, design: .monospaced))
              .lineLimit(1)
              .fixedSize(horizontal: true, vertical: false)
              .padding(.horizontal, 5)
              .padding(.vertical, 1.5)
              .background(Color(.secondarySystemBackground))
              .clipShape(RoundedRectangle(cornerRadius: 4))
              .foregroundColor(.secondary)
          }

          Spacer(minLength: 4)

          HStack(spacing: 4) {
            Circle()
              .fill(badgeColor)
              .frame(width: 7, height: 7)
            Text(status)
              .font(.system(size: 11.5, weight: .medium))
              .lineLimit(1)
              .foregroundColor(badgeColor)
          }
          .fixedSize(horizontal: true, vertical: false)
          .layoutPriority(1)
          .padding(.horizontal, 7)
          .padding(.vertical, 3)
          .background(badgeColor.opacity(0.12))
          .clipShape(Capsule())
          if let configured = item.server?.configured, item.version != nil, manage {
            Toggle(
              "",
              isOn: Binding(
                get: { configured }, set: { value in if value != configured { edit() } })
            )
            .labelsHidden()
            .scaleEffect(0.85)
            .disabled(busy)
            .accessibilityLabel("启用 \(item.name)")
            .accessibilityIdentifier("mcp.toggle." + item.name)
          }
        }
        if item.server?.configured == false && state == "connected" {
          Text("个人配置已停用，当前对话仍然连接。").font(.caption).foregroundStyle(.secondary)
        } else if item.server?.configured == true && state == "disabled" {
          Text("个人配置已启用，当前对话仍然停用。").font(.caption).foregroundStyle(.secondary)
        }
      }
      if tools.isEmpty {
        Text("暂无注册工具").font(.system(size: 13)).foregroundColor(.secondary)
      } else {
        DisclosureGroup(
          isExpanded: Binding(get: { expanded || !search.isEmpty }, set: { expanded = $0 })
        ) {
          ForEach(tools, id: \.self) { key in
            if let tool = item.server?.tools?.first(where: { $0.name == key }) {
              toolItemView(tool)
            } else {
              Text(key).font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                .textSelection(.enabled)
            }
          }
        } label: {
          HStack(spacing: 6) {
            Image(systemName: "wrench.and.screwdriver.fill")
              .font(.system(size: 13))
              .foregroundColor(.indigo)
            Text("可用工具清单 (\(tools.count))")
              .font(.system(size: 14, weight: .medium))
              .foregroundColor(.indigo)
          }
          .padding(.vertical, 2)
          .accessibilityIdentifier("mcp.server." + item.name)
        }
      }
    }
    .preference(key: MCPTabActivePreferenceKey.self, value: true)
  }
  func toolItemView(_ tool: MCPInventory.Tool) -> some View {
    let isExpanded = expandedToolIds.contains(tool.name)
    let params = tool.parameters

    return VStack(alignment: .leading, spacing: 6) {
      Button(action: {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if isExpanded {
          expandedToolIds.remove(tool.name)
        } else {
          expandedToolIds.insert(tool.name)
        }
      }) {
        HStack(alignment: .top, spacing: 8) {
          VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
              Text(tool.name)
                .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                .foregroundColor(.primary)

              if !params.isEmpty {
                Text("\(params.count) 参数")
                  .font(.system(size: 10, weight: .medium))
                  .padding(.horizontal, 5)
                  .padding(.vertical, 1)
                  .background(Color.indigo.opacity(0.1))
                  .foregroundColor(.indigo)
                  .clipShape(Capsule())
              }
            }

            let desc = tool.description
            if !desc.isEmpty {
              Text(desc)
                .font(.system(size: 12.5))
                .foregroundColor(.secondary)
                .lineLimit(isExpanded ? nil : 2)
            }
          }

          Spacer()

          Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(Color(.tertiaryLabel))
            .padding(.top, 4)
        }.contentShape(Rectangle())
      }
      .buttonStyle(.plain).accessibilityIdentifier("mcp.tool." + tool.name)

      // Expanded Parameters List
      if isExpanded {
        if params.isEmpty {
          Text(tool.limited ? "未提供可显示的参数定义" : "无输入参数")
            .font(.system(size: 12))
            .foregroundColor(Color(.tertiaryLabel))
            .padding(.leading, 8)
            .padding(.vertical, 4)
        } else {
          VStack(alignment: .leading, spacing: 6) {
            Text(tool.limited ? "部分参数定义" : "参数定义")
              .font(.system(size: 11.5, weight: .semibold))
              .foregroundColor(.secondary)

            ForEach(params, id: \.name) { param in
              HStack(alignment: .top, spacing: 6) {
                Text(param.name)
                  .font(.system(size: 12, weight: .medium, design: .monospaced))
                  .foregroundColor(.primary)

                if param.required {
                  Text("必填")
                    .font(.system(size: 9.5, weight: .bold))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 0.5)
                    .background(Color.red.opacity(0.12))
                    .foregroundColor(.red)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                }

                Text(param.type.isEmpty ? "" : "(\(param.type))")
                  .font(.system(size: 11, design: .monospaced))
                  .foregroundColor(.secondary)

                Spacer()

              }
              Divider()
                .opacity(0.5)
            }
          }
          .padding(8)
          .background(Color(.secondarySystemBackground).opacity(0.6))
          .clipShape(RoundedRectangle(cornerRadius: 8))
        }
      }
    }
    .padding(.vertical, 4)
  }

}

struct MCPConfirmation: ViewModifier {
  @Binding var target: Resource?
  var isMCPTab: Bool? = nil
  var onReloaded: (() async -> Void)? = nil
  let apply: (Resource) -> Void
  @Environment(\.mcpAdmin) private var mcpAdmin
  @Environment(\.mcpDevice) private var envDevice
  @State private var isMCPTabActive = false
  @State private var reloading = false
  @State private var reloadError: String?

  private var showsReloadAction: Bool {
    mcpAdmin && (isMCPTab ?? isMCPTabActive)
  }

  func body(content: Content) -> some View {
    content
      .onPreferenceChange(MCPTabActivePreferenceKey.self) { isMCPTabActive = $0 }
      .toolbar {
        if showsReloadAction {
          ToolbarItem(placement: .topBarTrailing) {
            Button {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              Task { await reloadMCP() }
            } label: {
              if reloading {
                ProgressView().controlSize(.small)
              } else {
                Image(systemName: "arrow.clockwise")
              }
            }
            .disabled(reloading)
            .accessibilityLabel("重载 MCP 服务")
            .accessibilityIdentifier("mcp.reload")
          }
        }
      }
      .alert(
        target?.server?.configured == true ? "停用 MCP 服务？" : "启用 MCP 服务？",
        isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }),
        presenting: target
      ) { item in
        Button(item.server?.configured == true ? "确认停用" : "确认启用") { apply(item) }
          .accessibilityIdentifier("mcp.confirm")
        Button("取消", role: .cancel) {}
      } message: { item in
        if item.server?.configured == true {
          Text("将从电脑的个人配置中停用 \(item.name)。已运行的服务可能保持连接，其他对话也会受到影响。")
        } else {
          Text("将在电脑的个人配置中启用 \(item.name)。此服务可能启动程序、访问网络或读取数据。仅启用你信任的服务。")
        }
      }
      .alert(
        "重载 MCP 失败",
        isPresented: Binding(get: { reloadError != nil }, set: { if !$0 { reloadError = nil } })
      ) {
        Button("知道了", role: .cancel) {}
      } message: {
        Text(reloadError ?? "")
      }
  }

  @MainActor private func reloadMCP() async {
    guard mcpAdmin, !reloading else { return }
    guard let device = envDevice ?? (try? Keychain.read().current) else {
      reloadError = String(localized: "未找到当前已配对主机，请返回重试。")
      return
    }
    reloading = true
    defer { reloading = false }
    do {
      _ = try await API.mutate(device, Mutation(kind: "reloadMCP"))
      if let onReloaded {
        await onReloaded()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        CopiedHUD.show(String(localized: "已重载 MCP 服务"))
      } else {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        CopiedHUD.show(String(localized: "已重载 MCP，下拉可刷新状态"))
      }
    } catch LinkFailure.denied {
      UINotificationFeedbackGenerator().notificationOccurred(.warning)
      reloadError = String(localized: "请在电脑端 Modex 网关确认已开启「启停个人 MCP 服务」权限。")
    } catch LinkFailure.rejected {
      UINotificationFeedbackGenerator().notificationOccurred(.warning)
      reloadError = String(localized: "当前桌面网关暂不支持远程重载 MCP 服务，请更新网关或在电脑端刷新。")
    } catch {
      UINotificationFeedbackGenerator().notificationOccurred(.error)
      reloadError = error.localizedDescription
    }
  }
}
