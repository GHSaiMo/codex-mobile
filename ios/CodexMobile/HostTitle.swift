// Adapted from Multigravity's CollapsedNavigationTitleView. See ../Multigravity-LICENSE.txt.
import SwiftUI

/// Shared lightweight cache of per-host runtime summaries (platform OS, active counts, pending actions)
/// populated from active snapshots and background probes of inactive hosts.
@MainActor
final class HostSummaryCache: ObservableObject {
  struct Entry: Equatable {
    let running: Int
    let action: Int
    let unread: Int
    let connected: Bool
    let partial: Bool
    let paused: Bool
    let platform: String?
    let failed: Bool
    let updatedAt: Date

    init(_ snapshot: Snapshot) {
      running = snapshot.chats.filter { $0.category == .running }.count
      let loadedAttention = snapshot.chats.filter { $0.category == .attention }.count
      action = max(loadedAttention, snapshot.pendingAttention ?? 0)
      unread = snapshot.chats.filter { $0.unread == true }.count
      connected = snapshot.connected
      paused = snapshot.accountChanged == true
      partial = !(snapshot.cursor ?? "").isEmpty
      platform = snapshot.platform
      failed = false
      updatedAt = Date()
    }

    init(failed: Bool, previousPlatform: String? = nil) {
      running = 0
      action = 0
      unread = 0
      connected = false
      partial = false
      paused = false
      platform = previousPlatform
      self.failed = failed
      updatedAt = Date()
    }
  }

  static let shared = HostSummaryCache()
  @Published private(set) var entries: [String: Entry] = [:]
  private var inFlight: Set<String> = []

  private init() {}

  func summary(for deviceID: String) -> Entry? {
    entries[deviceID]
  }

  func record(_ snapshot: Snapshot, for deviceID: String) {
    entries[deviceID] = Entry(snapshot)
  }

  func recordFailure(for deviceID: String) {
    let previousPlatform = entries[deviceID]?.platform
    entries[deviceID] = Entry(failed: true, previousPlatform: previousPlatform)
  }

  func hasPendingActionOnInactiveHost(in hosts: PairedHosts) -> Bool {
    guard hosts.devices.count > 1 else { return false }
    return hosts.devices.contains { device in
      device.id != hosts.activeID && (entries[device.id]?.action ?? 0) > 0
    }
  }

  func refreshInactive(hosts: PairedHosts, force: Bool = false) async {
    let targets = hosts.devices.filter { device in
      guard device.id != hosts.activeID else { return false }
      if inFlight.contains(device.id) { return false }
      if !force, let existing = entries[device.id],
        Date().timeIntervalSince(existing.updatedAt) < 25
      {
        return false
      }
      return true
    }
    guard !targets.isEmpty else { return }
    for target in targets { inFlight.insert(target.id) }
    await withTaskGroup(of: (String, Snapshot?).self) { group in
      for target in targets {
        group.addTask {
          let snap = try? await API.snapshot(target)
          return (target.id, snap)
        }
      }
      for await (deviceID, snap) in group {
        inFlight.remove(deviceID)
        if let snap {
          record(snap, for: deviceID)
        } else {
          recordFailure(for: deviceID)
        }
      }
    }
  }

  static func platformIconName(for platform: String?) -> String {
    guard let normalized = platform?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
      !normalized.isEmpty
    else { return "desktopcomputer" }
    if normalized.contains("win") { return "pc" }
    if normalized.contains("linux") { return "server.rack" }
    return "desktopcomputer"
  }
}

struct HostTitle: View {
  @Environment(\.scenePhase) private var scenePhase
  let hosts: PairedHosts
  let title: String
  let state: HostPickerState
  let actions: HostActions
  @ObservedObject private var summaryCache = HostSummaryCache.shared
  @State private var pressed = false
  @State private var frame = CGRect.zero

  private var hasPendingAction: Bool {
    summaryCache.hasPendingActionOnInactiveHost(in: hosts)
  }

  var body: some View {
    HStack(spacing: 4) {
      Text(title)
        .font(.system(size: 16.5, weight: .semibold))
        .lineLimit(1)
        .truncationMode(.tail)
      Image(systemName: "chevron.down")
        .font(.system(size: 10.5, weight: .bold))
        .foregroundStyle(.secondary)
        .fixedSize()
        .rotationEffect(.degrees(state.isPresented ? 180 : 0))
        .animation(.spring(response: 0.25, dampingFraction: 0.82), value: state.isPresented)
      if hasPendingAction {
        Circle()
          .fill(Color.orange)
          .frame(width: 5.5, height: 5.5)
          .fixedSize()
          .transition(.scale.combined(with: .opacity))
          .accessibilityLabel("其他主机有待处理请求")
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
    .frame(minWidth: 108, maxWidth: 196, minHeight: 36)
    .opacity(pressed ? 0.55 : 1)
    .animation(.easeOut(duration: 0.10), value: pressed)
    .animation(.snappy(duration: 0.22), value: hasPendingAction)
    .onGeometryChange(for: CGRect.self) {
      $0.frame(in: .global)
    } action: {
      frame = $0
    }
    .task(id: scenePhase == .active ? "\(hosts.activeID ?? "")|\(hosts.devices.count)" : nil) {
      guard scenePhase == .active, hosts.devices.count > 1 else { return }
      while !Task.isCancelled {
        await summaryCache.refreshInactive(hosts: hosts)
        do { try await Task.sleep(for: .seconds(45)) } catch { break }
      }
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
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(.isButton)
    .accessibilityLabel(hasPendingAction ? "当前主机 \(title)，其他主机有待处理" : "当前主机 \(title)")
    .accessibilityIdentifier("home.hosts")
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
  @ObservedObject private var summaryCache = HostSummaryCache.shared

  var body: some View {
    Group {
      let value = selected ? activeSnapshot.map(HostSummaryCache.Entry.init) : summaryCache.summary(for: device.id)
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
          Text(value.partial ? "已连接" : "空闲")
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.secondary)
        }
      } else if !selected && value == nil {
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
        summaryCache.record(summary, for: device.id)
      } catch {
        if !Task.isCancelled {
          summaryCache.recordFailure(for: device.id)
        }
      }
    }
  }

  private func pill(_ label: String, _ color: Color) -> some View {
    Text(label)
      .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
      .foregroundStyle(color)
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, 5)
      .padding(.vertical, 2.5)
      .background(color.opacity(0.14), in: Capsule())
  }
}
