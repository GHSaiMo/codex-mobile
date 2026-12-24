// Adapted from Multigravity's PairedHostsSettingsView and CollapsedNavigationTitleView.
// See ../Multigravity-LICENSE.txt.
import SwiftUI

struct HostActions {
  let select: (Device) -> Void
  let rename: (Device, String) -> Void
  let remove: (Device) -> Void
  let add: () -> Void
}

struct PairedHostsView: View {
  let hosts: PairedHosts
  let actions: HostActions
  @State private var edit = HostEdits()
  var body: some View {
    List {
      Section {
        ForEach(hosts.devices) { device in
          let current = device.id == hosts.activeID
          HStack(spacing: 12) {
            Button {
              if !current { actions.select(device) }
            } label: {
              HStack(spacing: 12) {
                Image(systemName: current ? "checkmark.circle.fill" : "desktopcomputer")
                  .foregroundStyle(current ? Color.green : .secondary).frame(width: 24)
                VStack(alignment: .leading, spacing: 4) {
                  Text(device.displayName).font(.body.weight(.medium)).lineLimit(1)
                  Text(device.host.displayEndpoint.isEmpty ? device.name : device.host.displayEndpoint).font(.caption.monospaced())
                    .foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if current { Text("使用中").font(.caption).foregroundStyle(.secondary) }
              }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(current)
              .accessibilityIdentifier(current ? "hosts.current" : "hosts.select")
            Menu {
              Button("重命名", systemImage: "pencil") {
                edit.rename(device)
              }
              Button("移除主机", systemImage: "trash", role: .destructive) { edit.removing = device }
            } label: {
              Image(systemName: "ellipsis.circle").font(.title3).frame(width: 36, height: 40)
            }.accessibilityLabel("管理 \(device.displayName)").accessibilityIdentifier("hosts.menu")
          }
        }
      } header: {
        Text("已配对主机 (\(hosts.devices.count))")
      } footer: {
        Text("选择主机即可切换。每台电脑独立配对、授权和保存常用模型。切换后，原主机的任务仍在电脑上执行。")
      }
      Section {
        Button(action: actions.add) {
          HStack {
            Label("添加新主机", systemImage: "plus.circle.fill")
            Spacer()
            Text("扫码或链接配对").font(.footnote).foregroundStyle(.secondary)
          }
        }.accessibilityIdentifier("hosts.add")
      }
    }.navigationTitle("已配对主机").navigationBarTitleDisplayMode(.inline)
      .modifier(HostDialogs(actions: actions, edit: $edit))
  }
}

struct HostEdits {
  var removing, renaming: Device?
  var alias = ""
  mutating func rename(_ device: Device) {
    alias = device.alias ?? ""
    renaming = device
  }
}

struct HostDialogs: ViewModifier {
  let actions: HostActions
  @Binding var edit: HostEdits
  func body(content: Content) -> some View {
    content
      .alert(
        "重命名主机",
        isPresented: Binding(
          get: { edit.renaming != nil }, set: { if !$0 { edit.renaming = nil } }),
        presenting: edit.renaming
      ) { device in
        TextField(device.name, text: $edit.alias)
        Button("取消", role: .cancel) {}
        Button("保存") { actions.rename(device, edit.alias) }.disabled(edit.alias.count > 48)
      } message: { _ in
        Text("仅在此设备显示，清空后恢复电脑名称。")
      }
      .confirmationDialog(
        "移除已配对主机？",
        isPresented: Binding(
          get: { edit.removing != nil }, set: { if !$0 { edit.removing = nil } }),
        titleVisibility: .visible, presenting: edit.removing
      ) { device in
        Button("移除主机", role: .destructive) { actions.remove(device) }
        Button("取消", role: .cancel) {}
      } message: { device in
        Text("将清除「\(device.displayName)」的本机配对信息，并尝试通知网关撤销授权。若电脑离线，请稍后在网关手动撤销。")
      }
  }
}

struct AddHostPage: View {
  let pairing: Bool
  let error: String?
  let accept: (String) -> Void
  var body: some View {
    NavigationStack {
      OnboardingGuide(pairing: pairing, message: error, accept: accept)
        .navigationTitle("添加新主机").navigationBarTitleDisplayMode(.inline)
    }
    .interactiveDismissDisabled(pairing)
    .modexPage()
  }
}
