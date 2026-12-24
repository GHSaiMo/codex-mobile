// Adapted from Multigravity's CollapsedNavigationTitleView. See ../Multigravity-LICENSE.txt.
import SwiftUI

struct HostTitle: View {
  let hosts: PairedHosts
  let title: String
  let state: HostPickerState
  let actions: HostActions
  @State private var pressed = false
  @State private var frame = CGRect.zero

  var body: some View {
    HStack(spacing: 4) {
      Text(title).font(.system(size: 16.5, weight: .semibold)).lineLimit(1).truncationMode(.tail)
      Image(systemName: "chevron.down").font(.system(size: 10.5, weight: .bold))
        .foregroundStyle(.secondary).fixedSize()
        .rotationEffect(.degrees(state.isPresented ? 180 : 0))
        .animation(.spring(response: 0.25, dampingFraction: 0.82), value: state.isPresented)
    }
    .padding(.horizontal, 14).padding(.vertical, 8)
    .frame(minWidth: 108, maxWidth: 190, minHeight: 36)
    .opacity(pressed ? 0.55 : 1).animation(.easeOut(duration: 0.10), value: pressed)
    .onGeometryChange(for: CGRect.self) {
      $0.frame(in: .global)
    } action: {
      frame = $0
    }
    .overlay {
      HostTitleGestures(
        isEnabled: true,
        onPressChanged: { pressed = $0 },
        onTap: { anchor, size in state.openInteractive(anchorRect: anchor, containerSize: size) },
        canBeginLongPress: { !state.isPresented },
        onLongPressBegan: { anchor, size in
          state.containerSize = size
          state.open(anchorRect: anchor)
        },
        onLongPressChanged: { state.updateDrag(at: $0, profileCount: hosts.devices.count) },
        onLongPressEnded: {
          state.endDrag(
            profiles: hosts.devices, onSelectProfile: actions.select, onAddGateway: actions.add)
        },
        onLongPressCancelled: { state.dismiss() },
        canHorizontalSwipe: { !state.isPresented },
        onHorizontalSwipe: move)
    }
    .accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton)
    .accessibilityLabel("当前主机 \(title)").accessibilityIdentifier("home.hosts")
    .accessibilityHint("轻点展开主机列表，左右轻扫或长按下滑切换")
    .accessibilityAction { state.openInteractive(anchorRect: frame) }
    .accessibilityAdjustableAction { direction in move(direction == .increment ? 1 : -1) }
  }
  private func move(_ step: Int) {
    guard hosts.devices.count > 1,
      let index = hosts.devices.firstIndex(where: { $0.id == hosts.activeID })
    else { return }
    actions.select(hosts.devices[(index + step + hosts.devices.count) % hosts.devices.count])
  }
}

// Only retain counts while the picker is open. No inactive-account quota,
// transcripts or account-management calls are needed for this view.
struct HostStatus: View {
  let device: Device
  let selected: Bool
  let activeSnapshot: Snapshot?
  private struct Counts {
    let running, action, unread: Int
    let connected, partial, paused: Bool
    init(_ snapshot: Snapshot) {
      running = snapshot.chats.filter { $0.category == .running }.count
      action = snapshot.chats.filter { $0.category == .attention }.count
      unread = snapshot.chats.filter { $0.unread == true }.count
      connected = snapshot.connected
      paused = snapshot.accountChanged == true
      partial = !(snapshot.cursor ?? "").isEmpty
    }
  }
  @State private var other: Counts?
  @State private var failed = false
  var body: some View {
    Group {
      let value = selected ? activeSnapshot.map(Counts.init) : other
      if value?.paused == true {
        pill("授权已暂停", .orange)
      } else if let value, value.connected {
        if value.action > 0 || value.running > 0 || value.unread > 0 {
          HStack(spacing: 4) {
            let more = value.partial ? "+" : ""
            if value.action > 0 { pill("\(value.action)\(more) 待确认", .orange) }
            if value.running > 0 { pill("\(value.running)\(more) 工作中", .blue) }
            if value.unread > 0 && value.action == 0 { pill("\(value.unread)\(more) 未读", .indigo) }
          }
        } else {
          Text(value.partial ? "已连接" : "空闲").font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.secondary)
        }
      } else if !selected && !failed && other == nil {
        ProgressView().controlSize(.mini)
      } else {
        pill("未连接", .secondary)
      }
    }
    .task(id: device.id) {
      guard !selected else { return }
      do {
        let summary = try await API.snapshot(device)
        guard !Task.isCancelled else { return }
        other = Counts(summary)
      } catch { if !Task.isCancelled { failed = true } }
    }
  }
  private func pill(_ label: String, _ color: Color) -> some View {
    Text(label).font(.system(size: 10.5, weight: .semibold).monospacedDigit())
      .foregroundStyle(color).lineLimit(1).fixedSize().padding(.horizontal, 5)
      .padding(.vertical, 2.5).background(color.opacity(0.14), in: Capsule())
  }
}
