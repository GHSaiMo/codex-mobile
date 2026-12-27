// Adapted from Multigravity's installed plugin and marketplace sections.
// See ../Multigravity-LICENSE.txt.
import SwiftUI

struct PluginPermissions: EnvironmentKey {
  let admin, packages: Bool
  static let defaultValue = PluginPermissions(admin: false, packages: false)
  var key: String { "\(admin).\(packages)" }
}
extension EnvironmentValues {
  var pluginPermissions: PluginPermissions {
    get { self[PluginPermissions.self] }
    set { self[PluginPermissions.self] = newValue }
  }
}
struct PluginInfo: Decodable {
  let market: String
  let installed, toggle, package: Bool
  let release, available, developer, category, restriction: String?
}
private enum PluginAction: String {
  case enablePlugin, disablePlugin, installPlugin, uninstallPlugin
  var confirmTitle: String {
    switch self {
    case .enablePlugin: return String(localized: "确认启用")
    case .disablePlugin: return String(localized: "确认停用")
    case .installPlugin: return String(localized: "确认安装")
    case .uninstallPlugin: return String(localized: "确认卸载")
    }
  }
  var warning: String {
    switch self {
    case .installPlugin: return String(localized: "插件可能在这台主机上执行代码、访问文件或连接外部服务。请确认来源可信。")
    case .uninstallPlugin: return String(localized: "这台主机上的其他对话也将失去该插件。请先确认相关任务已结束。")
    case .enablePlugin: return String(localized: "将更改主机设置。插件可提供工具、技能或自动运行的操作。")
    case .disablePlugin: return String(localized: "将更改主机设置。其他对话也会受到影响。")
    }
  }
  func confirmMessage(name: String, id: String) -> String {
    switch self {
    case .enablePlugin: return String(localized: "将启用「\(name)」\n\(id)\n\(warning)")
    case .disablePlugin: return String(localized: "将停用「\(name)」\n\(id)\n\(warning)")
    case .installPlugin: return String(localized: "将安装「\(name)」\n\(id)\n\(warning)")
    case .uninstallPlugin: return String(localized: "将卸载「\(name)」\n\(id)\n\(warning)")
    }
  }
  func completedNotice(name: String, needsLogin: Bool) -> String {
    let base: String
    switch self {
    case .enablePlugin: base = String(localized: "已启用「\(name)」。")
    case .disablePlugin: base = String(localized: "已停用「\(name)」。")
    case .installPlugin: base = String(localized: "已安装「\(name)」。")
    case .uninstallPlugin: base = String(localized: "已卸载「\(name)」。")
    }
    if needsLogin {
      return String(localized: "\(base)请在电脑上完成账号授权。")
    }
    return base
  }
}
private struct PluginChoice {
  let plugin: Resource
  let action: PluginAction
}

struct PluginBoard: View {
  let device: Device
  let installed: [Resource]
  let search: String
  let refresh: () async -> Void
  @Environment(\.pluginPermissions) private var permissions
  @State private var marketplace: [Resource]?
  @State private var loading = false
  @State private var working: String?
  @State private var choice: PluginChoice?
  @State private var notice: String?
  @State private var warning = false

  private func matches(_ plugin: Resource) -> Bool {
    search.isEmpty
      || [
        plugin.name, plugin.id, plugin.detail, plugin.plugin?.developer ?? "",
        plugin.plugin?.category ?? "",
      ].contains { $0.localizedCaseInsensitiveContains(search) }
  }
  var body: some View {
    let visible = installed.filter(matches)
    Group {
      if let notice {
        Section {
          Label(notice, systemImage: warning ? "exclamationmark.triangle" : "checkmark.circle")
            .font(.footnote).foregroundStyle(warning ? Color.orange : .secondary)
        }
      }
      Section("已装载插件 (\(visible.count))") {
        if visible.isEmpty {
          Text(search.isEmpty ? "暂无已安装插件" : "未找到匹配的插件").font(.subheadline).foregroundStyle(
            .secondary)
        }
        ForEach(visible) { p in
          PluginRow(plugin: p, working: working == p.id) { op in
            choice = PluginChoice(plugin: p, action: op)
          }
        }
      }
      if permissions.packages {
        Section {
          if loading {
            HStack {
              ProgressView().controlSize(.small)
              Text("正在读取主机插件市场…").font(.footnote)
            }
          } else if let marketplace {
            let available = marketplace.filter(matches)
            if available.isEmpty {
              Text(search.isEmpty ? "没有更多可安装的插件" : "未找到匹配的插件").font(.footnote).foregroundStyle(
                .secondary)
            }
            ForEach(available) { p in
              PluginRow(plugin: p, working: working == p.id) { op in
                choice = PluginChoice(plugin: p, action: op)
              }
            }
          } else {
            Button {
              Task { await browse() }
            } label: {
              Label(
                search.isEmpty ? "浏览主机上的插件市场" : "在插件市场中搜索「\(search)」", systemImage: "bag.badge.plus"
              )
              .font(.system(size: 13.5, weight: .medium)).foregroundColor(.indigo)
            }.accessibilityIdentifier("plugins.market")
          }
        } header: {
          HStack {
            Text(search.isEmpty ? "插件市场" : "插件市场搜索结果")
            Spacer()
            if marketplace != nil {
              Button("刷新市场") { Task { await browse() } }.font(.system(size: 11.5, weight: .medium))
            }
          }
        }
      }
    }
    .disabled(loading || working != nil)
    .confirmationDialog(
      "更改主机上的插件", isPresented: Binding(get: { choice != nil }, set: { if !$0 { choice = nil } }),
      titleVisibility: .visible, presenting: choice
    ) { selected in
      Button(
        selected.action.confirmTitle,
        role: selected.action == .uninstallPlugin ? .destructive : nil
      ) {
        Task { await perform(selected) }
      }
      Button("取消", role: .cancel) {}
    } message: { selected in
      Text(selected.action.confirmMessage(name: selected.plugin.name, id: selected.plugin.id))
    }
  }
  @MainActor private func browse(clear: Bool = true) async {
    guard !loading, permissions.packages else { return }
    loading = true
    if clear { notice = nil }
    defer { loading = false }
    do {
      let items = try await API.library(device, "market")
      if !Task.isCancelled && permissions.packages { marketplace = items }
    } catch {
      marketplace = nil
      warning = true
      notice = String(localized: "无法读取主机的插件市场，请在电脑上核对来源与连接。")
    }
  }
  @MainActor private func perform(_ picked: PluginChoice) async {
    guard working == nil, let revision = picked.plugin.version else { return }
    working = picked.plugin.id
    notice = nil
    defer { working = nil }
    let op = picked.action
    let mutation = Mutation(kind: op.rawValue, entry: picked.plugin.id, version: revision)
    do {
      let receipt = try await API.mutate(device, mutation)
      warning = receipt.needsLogin == true
      notice = op.completedNotice(name: picked.plugin.name, needsLogin: warning)
    } catch {
      warning = true
      switch error as? LinkFailure {
      case .changed: notice = String(localized: "主机上的插件或配置已变化。请核对刷新后的状态。")
      case .denied: notice = String(localized: "当前无法修改插件状态，请更新电脑端 Modex 网关后重试。")
      default: notice = String(localized: "无法确认更改结果。请先核对电脑上的插件状态，避免重复操作。")
      }
    }
    await refresh()
    if marketplace != nil { await browse(clear: false) }
  }
}

private struct PluginRow: View {
  let plugin: Resource
  let working: Bool
  let choose: (PluginAction) -> Void
  private var info: PluginInfo? { plugin.plugin }
  private var installed: Bool { info?.installed != false }
  private var badgeTitle: String {
    if let reason = info?.restriction { return reason }
    return installed
      ? (plugin.enabled ? String(localized: "已启用") : String(localized: "已停用"))
      : String(localized: "可安装")
  }
  private var badgeColor: Color {
    if info?.restriction != nil { return .orange }
    if !installed { return .indigo }
    return plugin.enabled ? .green : .secondary
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .center, spacing: 8) {
        Text(plugin.name).font(.system(size: 15, weight: .bold)).lineLimit(1).minimumScaleFactor(
          0.9)
        Spacer(minLength: 8)
        if working {
          ProgressView().controlSize(.small)
        } else if info?.package == true && !installed {
          Button("安装") { choose(.installPlugin) }.accessibilityIdentifier("plugins.install")
        } else if installed {
          if info?.toggle == true {
            Button(plugin.enabled ? "停用" : "启用") {
              choose(plugin.enabled ? .disablePlugin : .enablePlugin)
            }.accessibilityIdentifier("plugins.toggleplugin")
          }
          if info?.package == true {
            Button {
              choose(.uninstallPlugin)
            } label: {
              Image(systemName: "trash")
            }.foregroundColor(.secondary).accessibilityLabel("卸载插件").accessibilityIdentifier(
              "plugins.uninstall")
          }
        }
      }.font(.system(size: 12, weight: .semibold)).buttonStyle(.borderless)
      HStack(spacing: 6) {
        Text(badgeTitle).font(.system(size: 10.5, weight: .medium)).lineLimit(1).fixedSize(
          horizontal: true, vertical: false
        )
        .foregroundColor(badgeColor).padding(.horizontal, 6).padding(.vertical, 1.5).background(
          badgeColor.opacity(0.12)
        ).clipShape(Capsule())
        if let version = info?.release ?? info?.available, !version.isEmpty {
          Text("v\(version)").font(.system(size: 10.5, design: .monospaced)).foregroundColor(
            .secondary
          ).lineLimit(1)
        }
        Text(plugin.id).font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
          .lineLimit(1).truncationMode(.middle)
      }
      if !plugin.detail.isEmpty {
        Text(plugin.detail).font(.system(size: 12.5)).foregroundColor(.secondary).lineLimit(3)
      }
      if let developer = info?.developer, !developer.isEmpty {
        Label(developer, systemImage: "person.crop.circle").font(.caption2).foregroundStyle(
          .secondary)
      }
    }.padding(.vertical, 4)
      .contextMenu {
        if installed && info?.package == true {
          Button(role: .destructive) {
            choose(.uninstallPlugin)
          } label: {
            Label("卸载插件", systemImage: "trash")
          }
        }
      }
  }
}
