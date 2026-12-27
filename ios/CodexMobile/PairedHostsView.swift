// Adapted from Multigravity's PairedHostsSettingsView and CollapsedNavigationTitleView.
// See ../Multigravity-LICENSE.txt.
import AVFoundation
import SwiftUI

struct HostActions {
  let select: (Device) -> Void
  let rename: (Device, String) -> Void
  let remove: (Device) -> Void
  let add: () -> Void
}

private enum PairedHostPlatform {
  static func iconName(for raw: String?) -> String {
    switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "darwin", "macos", "mac": return "desktopcomputer"
    case "windows", "win": return "pc"
    case "linux": return "server.rack"
    default: return "desktopcomputer"
    }
  }

  static func displayLabel(for raw: String?) -> String? {
    switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "darwin", "macos", "mac": return "macOS"
    case "windows", "win": return "Windows"
    case "linux": return "Linux"
    default: return nil
    }
  }
}

private struct PairedHostProbeSummary: Equatable {
  let platform: String?
  let connected: Bool
  let paused: Bool
  let actionCount: Int
  let runningCount: Int
  let unreadCount: Int
  let partial: Bool

  init(_ snapshot: Snapshot) {
    platform = snapshot.platform
    connected = snapshot.connected
    paused = snapshot.accountChanged == true
    let localAttention = snapshot.chats.filter { $0.category == .attention }.count
    actionCount = max(localAttention, snapshot.pendingAttention ?? 0)
    runningCount = snapshot.chats.filter { $0.category == .running }.count
    unreadCount = snapshot.chats.filter { $0.unread == true }.count
    partial = !(snapshot.cursor ?? "").isEmpty
  }
}

struct PairedHostsView: View {
  let hosts: PairedHosts
  let actions: HostActions
  var activeSnapshot: Snapshot? = nil
  @State private var edit = HostEdits()
  @State private var refreshTick = 0

  private var cameraRestricted: Bool {
    AVCaptureDevice.authorizationStatus(for: .video) == .restricted
  }

  var body: some View {
    let isMulti = hosts.devices.count > 1
    Form {
      Section {
        ForEach(hosts.devices) { device in
          let current = device.id == hosts.activeID
          PairedHostRow(
            device: device,
            isCurrent: current,
            activeSnapshot: current ? activeSnapshot : nil,
            refreshTick: refreshTick,
            onSelect: {
              guard !current else { return }
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              actions.select(device)
            },
            onRename: { edit.rename(device) },
            onCopyID: { copyDeviceID(device.id) },
            onRemove: { edit.removing = device }
          )
        }
      } header: {
        Text(isMulti ? "已配对主机（\(hosts.devices.count)）" : "已配对主机")
      } footer: {
        Text(
          isMulti
            ? "轻点主机即可切换当前连接；点击右侧「⋯」或长按行可重命名、复制设备 ID 或移除该主机。切换后，原主机的任务仍在电脑上执行。"
            : "当前已连接此电脑。点击右侧「⋯」或长按行可重命名主机、复制设备 ID 或移除配对。"
        )
      }

      Section {
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          actions.add()
        } label: {
          HStack(spacing: 10) {
            Image(systemName: "plus.circle.fill")
              .font(.system(size: 18, weight: .semibold))
              .foregroundStyle(.indigo)
            Text("添加新主机")
              .font(.system(size: 16, weight: .medium))
              .foregroundStyle(.indigo)
              .lineLimit(1)
              .layoutPriority(1)
            Spacer(minLength: 8)
            Text(cameraRestricted ? "链接配对" : "扫码或链接配对")
              .font(.footnote)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          .padding(.vertical, 2)
          .contentShape(Rectangle())
        }
        .accessibilityIdentifier("hosts.add")
      } footer: {
        Text(
          isMulti
            ? "绑定多台主机后，在首页长按或左右轻扫顶部标题也可快速切换主机。"
            : "一台手机可同时配对多台电脑。添加第 2 台主机后，在首页长按或左右轻扫顶部标题即可快速切换。"
        )
      }
    }
    .navigationTitle("已配对主机")
    .navigationBarTitleDisplayMode(.inline)
    .refreshable {
      refreshTick += 1
    }
    .modifier(HostDialogs(actions: actions, edit: $edit))
  }

  private func copyDeviceID(_ id: String) {
    UIPasteboard.general.string = id
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    CopiedHUD.show(String(localized: "已复制设备 ID"))
  }
}

private struct PairedHostRow: View {
  let device: Device
  let isCurrent: Bool
  let activeSnapshot: Snapshot?
  let refreshTick: Int
  let onSelect: () -> Void
  let onRename: () -> Void
  let onCopyID: () -> Void
  let onRemove: () -> Void

  @State private var probed: PairedHostProbeSummary?
  @State private var probeFailed = false
  @State private var probing = false

  private var resolvedPlatform: String? {
    isCurrent ? activeSnapshot?.platform : probed?.platform
  }

  private var hasE2EERelay: Bool {
    device.e2eeKeyData != nil && !(device.host.relayURL ?? "").isEmpty
  }

  private var endpointSubtitle: String {
    let endpoint = device.host.displayEndpoint.isEmpty ? device.name : device.host.displayEndpoint
    if let os = PairedHostPlatform.displayLabel(for: resolvedPlatform) {
      return "\(os) · \(endpoint)"
    }
    return endpoint
  }

  private func abbreviatedID(_ raw: String) -> String {
    guard raw.count > 18 else { return raw }
    return "\(raw.prefix(10))...\(raw.suffix(4))"
  }

  var body: some View {
    HStack(spacing: 10) {
      Button(action: onSelect) {
        HStack(spacing: 12) {
          ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
              .fill(isCurrent ? Color.indigo.opacity(0.16) : Color.primary.opacity(0.06))
              .frame(width: 34, height: 34)
            Image(systemName: PairedHostPlatform.iconName(for: resolvedPlatform))
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(isCurrent ? Color.indigo : .secondary)
          }

          VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
              Text(device.displayName)
                .font(.system(size: 15.5, weight: isCurrent ? .semibold : .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
              if isCurrent {
                Image(systemName: "checkmark")
                  .font(.system(size: 11, weight: .bold))
                  .foregroundStyle(.indigo)
              }
            }

            Text(endpointSubtitle)
              .font(.system(size: 12))
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.middle)

            HStack(spacing: 6) {
              if !device.id.isEmpty {
                Text("设备 ID: \(abbreviatedID(device.id))")
                  .font(.system(size: 11, design: .monospaced))
                  .foregroundStyle(.secondary.opacity(0.88))
                  .lineLimit(1)
              }

              transportBadge
            }
          }

          Spacer(minLength: 4)

          if isCurrent {
            Text("当前")
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(.green)
              .padding(.horizontal, 7)
              .padding(.vertical, 2.5)
              .background(Color.green.opacity(0.14), in: Capsule())
              .fixedSize()
          } else {
            inactiveStatusBadge
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(isCurrent)
      .accessibilityIdentifier(isCurrent ? "hosts.current" : "hosts.select")

      Image(systemName: "ellipsis")
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(.secondary)
        .frame(width: 28, height: 32)
        .accessibilityHidden(true)
        .overlay {
          Menu {
            Button("重命名", systemImage: "pencil", action: onRename)
            if !device.id.isEmpty {
              Button("复制设备 ID", systemImage: "doc.on.doc", action: onCopyID)
            }
            Divider()
            Button("移除主机", systemImage: "trash", role: .destructive, action: onRemove)
          } label: {
            Color.primary.opacity(0.001)
              .frame(width: 28, height: 32)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .frame(width: 28, height: 32)
          .accessibilityLabel("管理 \(device.displayName)")
          .accessibilityIdentifier("hosts.menu")
        }
        .frame(width: 28, height: 32)
        .fixedSize()
        .layoutPriority(1)
    }
    .padding(.vertical, 3)
    .contextMenu {
      if !device.id.isEmpty {
        Button("复制设备 ID", systemImage: "doc.on.doc", action: onCopyID)
      }
      Button("重命名", systemImage: "pencil", action: onRename)
      Divider()
      Button("移除主机", systemImage: "trash", role: .destructive, action: onRemove)
    }
    .task(id: "\(device.id)-\(isCurrent)-\(refreshTick)") {
      guard !isCurrent else { return }
      probing = true
      probeFailed = false
      defer { probing = false }
      do {
        let snap = try await API.snapshot(device)
        guard !Task.isCancelled else { return }
        probed = PairedHostProbeSummary(snap)
      } catch {
        guard !Task.isCancelled else { return }
        probed = nil
        probeFailed = true
      }
    }
  }

  @ViewBuilder private var transportBadge: some View {
    if hasE2EERelay {
      HStack(spacing: 3) {
        Image(systemName: "lock.shield.fill")
          .font(.system(size: 9))
        Text("E2EE 中继")
          .font(.system(size: 10, weight: .medium))
      }
      .foregroundStyle(.teal)
      .padding(.horizontal, 5.5)
      .padding(.vertical, 1.5)
      .background(Color.teal.opacity(0.12), in: Capsule())
      .fixedSize()
    } else if !device.host.addresses.isEmpty {
      Text("局域网 TLS")
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 5.5)
        .padding(.vertical, 1.5)
        .background(Color.primary.opacity(0.06), in: Capsule())
        .fixedSize()
    }
  }

  @ViewBuilder private var inactiveStatusBadge: some View {
    if let summary = probed {
      if summary.paused {
        pill("账号已切换", .orange)
      } else if !summary.connected {
        offlinePill
      } else if summary.actionCount > 0 {
        let more = summary.partial ? "+" : ""
        pill("\(summary.actionCount)\(more) 待确认", .orange)
      } else if summary.runningCount > 0 {
        let more = summary.partial ? "+" : ""
        pill("\(summary.runningCount)\(more) 运行中", .blue)
      } else if summary.unreadCount > 0 {
        let more = summary.partial ? "+" : ""
        pill("\(summary.unreadCount)\(more) 未读", .indigo)
      } else {
        Text(summary.partial ? "已连接" : "空闲")
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(.secondary)
          .fixedSize()
      }
    } else if probing {
      ProgressView().controlSize(.mini).tint(.secondary)
    } else if probeFailed {
      offlinePill
    }
  }

  private var offlinePill: some View {
    Text("离线")
      .font(.system(size: 11, weight: .medium))
      .foregroundStyle(.secondary)
      .padding(.horizontal, 6.5)
      .padding(.vertical, 2)
      .background(Color.primary.opacity(0.06), in: Capsule())
      .fixedSize()
  }

  private func pill(_ text: LocalizedStringKey, _ color: Color) -> some View {
    Text(text)
      .font(.system(size: 11, weight: .semibold).monospacedDigit())
      .foregroundStyle(color)
      .padding(.horizontal, 6.5)
      .padding(.vertical, 2.5)
      .background(color.opacity(0.14), in: Capsule())
      .fixedSize()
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
        Text("将清除「\(device.displayName)」的本机配对信息，并尝试通知电脑网关移除该设备。若电脑离线，请稍后在网关管理页手动移除。")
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
