import Observation
import SwiftUI

extension Notification.Name {
  static let modexThreadMarkedRead = Notification.Name("modexThreadMarkedRead")
  static let modexRequestReconnect = Notification.Name("modexRequestReconnect")
  static let modexUpdateGrantVersion = Notification.Name("modexUpdateGrantVersion")
  static let modexClearExtraCaches = Notification.Name("modexClearExtraCaches")
  static let modexSnapshotUpdated = Notification.Name("modexSnapshotUpdated")
}

struct ModexSnapshotUpdate {
  let deviceID: String
  let deviceName: String
  let device: Device
  let isMultiHost: Bool
  let snapshot: Snapshot
  let activeThreadID: String?
}

@Observable
@MainActor
final class ModexNavTitleCollapseState {
  var isCollapsed = false
  var isPressed = false
}

@objc protocol ModexLaunchHook: AnyObject {
  @objc static func activateOnLaunch()
}

@main struct MobileApp: App {
  init() {
    _ = ModexSwipeActionAdjuster.activateOnce
    ShareInbox.shared.cleanupStale()
    if let hook = NSClassFromString("ModexNotificationBootstrap") as? ModexLaunchHook.Type {
      hook.activateOnLaunch()
    }
  }
  var body: some Scene { WindowGroup { MainView().tint(.indigo) } }
}

struct MainView: View {
  @State private var catalog = try? Keychain.read()
  @State private var isDemoMode = ModexDemoGateway.hasLaunchDemoFlag()
  @State private var overrideGrantVersion: (deviceID: String, version: String)?
  private var effectiveCatalog: PairedHosts? {
    if isDemoMode {
      let demo = ModexDemoGateway.shared.demoDevice
      return PairedHosts(devices: [demo], activeID: demo.id)
    }
    return catalog
  }
  private var peer: Device? {
    if isDemoMode {
      var device = ModexDemoGateway.shared.demoDevice
      device.grantVersion = snapshot?.grantVersion ?? "demo-v1"
      return device
    }
    var device = catalog?.current
    if let id = device?.id, let override = overrideGrantVersion, override.deviceID == id {
      device?.grantVersion = override.version
    } else {
      device?.grantVersion = snapshot?.grantVersion
    }
    return device
  }
  @State private var picker = HostPickerState()
  @State private var navTitleCollapse = ModexNavTitleCollapseState()
  @State private var addingHost = false
  @State private var pendingAdd = false
  @State private var pairingMessage: String?
  @State private var hostError: String?
  @AppStorage("home.hostTitle") private var useHostTitle = false
  @AppStorage("ui.theme") private var theme = MobileTheme.system
  private var hasPairedHost: Bool { peer != nil && !(effectiveCatalog?.devices.isEmpty ?? true) }
  private var rootTitle: String {
    guard let peer else { return "" }
    guard useHostTitle else { return "Modex" }
    let name = peer.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? "Modex" : name
  }
  private var collapsedTitle: String {
    guard let peer, let activeCatalog = effectiveCatalog, activeCatalog.devices.count > 1 else {
      return rootTitle
    }
    let name = peer.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? rootTitle : name
  }
  @State private var snapshot: Snapshot?
  @State private var requestNumber = 0
  @State private var accessEpoch = 0
  @State private var newChatDrafts = NewChatDrafts()
  @State private var message: String?
  @State private var failureKind: LinkFailure?
  @State private var pollDebouncer = PollOfflineDebouncer()
  @State private var pairing = false
  @State private var settings = false
  @StateObject private var models = ModelDeck()
  // NavigationStack can rebuild a retiring destination during a host switch
  // or a permission downgrade. Never resolve a previous chat under a new peer.
  private struct Route: Hashable {
    let owner: String
    let epoch: Int
    let chat: Snapshot.Chat
  }
  @State private var path: [Route] = []
  @State private var shareInbox = ShareInbox.shared
  @State private var pendingShareRoute: Route?
  @State private var shareAlertMessage: String?
  @State private var pendingOpenThread: (deviceID: String, threadID: String, sourceID: String?)?
  @State private var pendingMarkRead: Set<String> = []
  @State private var recentMarkReadAt: [String: Date] = [:]
  @State private var pendingRenames: [String: String] = [:]
  private func route(_ chat: Snapshot.Chat, on device: Device) -> Route {
    Route(owner: device.id, epoch: accessEpoch, chat: chat)
  }
  @MainActor private func beginOptimisticRename(_ threadId: String, title: String) {
    pendingRenames[threadId] = title
    if var current = snapshot, let idx = current.chats.firstIndex(where: { $0.id == threadId }) {
      current.chats[idx].title = title
      snapshot = current
    }
  }
  @MainActor private func commitOptimisticRename(_ threadId: String) {
    pendingRenames.removeValue(forKey: threadId)
  }
  @MainActor private func revertOptimisticRename(_ threadId: String, originalTitle: String) {
    pendingRenames.removeValue(forKey: threadId)
    if var current = snapshot, let idx = current.chats.firstIndex(where: { $0.id == threadId }) {
      current.chats[idx].title = originalTitle
      snapshot = current
    }
  }
  @MainActor private func markThreadRead(
    _ threadId: String, for device: Device, force: Bool = false
  ) {
    guard !threadId.isEmpty, peer?.id == device.id, snapshot?.full == true else { return }
    if var current = snapshot,
      let idx = current.chats.firstIndex(where: { $0.id == threadId }),
      current.chats[idx].unread == true
    {
      current.chats[idx].unread = false
      snapshot = current
    }
    NotificationCenter.default.post(name: .modexThreadMarkedRead, object: threadId)
    guard !pendingMarkRead.contains(threadId) else { return }
    if !force, let last = recentMarkReadAt[threadId], Date().timeIntervalSince(last) < 2.0 {
      return
    }
    pendingMarkRead.insert(threadId)
    recentMarkReadAt[threadId] = Date()
    Task {
      defer { pendingMarkRead.remove(threadId) }
      do {
        _ = try await API.mutate(device, Mutation(kind: "markRead", thread: threadId))
        if peer?.id == device.id && path.isEmpty {
          await refresh(manual: false)
        }
      } catch {
        recentMarkReadAt.removeValue(forKey: threadId)
        // Best-effort read-receipt sync; subsequent overview refresh reconciles server truth.
      }
    }
  }
  @Environment(\.scenePhase) var phase
  @ViewBuilder
  private var rootContent: some View {
    if isDemoMode, let peer {
      HomeView(
        device: peer, snapshot: snapshot, error: message, errorKind: failureKind,
        open: { chat in
          guard self.peer?.id == peer.id else { return }
          if !chat.localDraft && chat.isArchived != true && chat.unread == true {
            markThreadRead(chat.id, for: peer, force: true)
          }
          path.append(route(chat, on: peer))
        },
        onBeginRename: { id, title in beginOptimisticRename(id, title: title) },
        onCommitRename: { id in commitOptimisticRename(id) },
        onRevertRename: { id, original in revertOptimisticRename(id, originalTitle: original) },
        refresh: { await refresh(manual: true) },
        onExitDemo: { exitDemoMode() })
    } else if catalog == nil {
      ContentUnavailableView {
        Label("无法读取已配对主机", systemImage: "lock")
      } description: {
        Text("请解锁此设备再试，原有配对不会被覆盖。")
      } actions: {
        Button("重试") { catalog = try? Keychain.read() }
      }
    } else if let peer {
      HomeView(
        device: peer, snapshot: snapshot, error: message, errorKind: failureKind,
        open: { chat in
          guard self.peer?.id == peer.id else { return }
          if !chat.localDraft && chat.isArchived != true && chat.unread == true {
            markThreadRead(chat.id, for: peer, force: true)
          }
          path.append(route(chat, on: peer))
        },
        onBeginRename: { id, title in beginOptimisticRename(id, title: title) },
        onCommitRename: { id in commitOptimisticRename(id) },
        onRevertRename: { id, original in revertOptimisticRename(id, originalTitle: original) },
        refresh: { await refresh(manual: true) })
    } else {
      welcome
    }
  }

  @ViewBuilder
  private func routeDestination(_ destination: Route) -> some View {
    if let peer, peer.id == destination.owner, accessEpoch == destination.epoch {
      let chat = destination.chat
      if chat.localDraft {
        DraftConversation(
          device: peer, target: chat, drafts: newChatDrafts, authorized: snapshot?.full == true
        ) { created in
          guard self.peer?.id == peer.id, path.last == destination, snapshot?.full == true
          else {
            return
          }
          path[path.count - 1] = route(created, on: peer)
          Task { await refresh(manual: false) }
        }
        .id(chat.id)
      } else if snapshot?.permits(chat) == true {
        let archived = chat.isArchived == true
        ChatScreen(
          peer, chat, full: snapshot?.full == true,
          isArchived: archived,
          isCurrent: {
            self.peer?.id == destination.owner && accessEpoch == destination.epoch
              && snapshot?.permits(chat) == true && path.last == destination
          },
          showSettings: { settings = true },
          openTask: { item in
            guard self.peer?.id == peer.id, snapshot?.full == true, path.last == destination
            else { return }
            var target = item
            if target.localDraft && !target.project.isEmpty,
              let matched = snapshot?.projects.first(where: { $0.id == target.project })
            {
              target.title = matched.name
            }
            if !target.localDraft && target.isArchived != true && target.unread == true {
              markThreadRead(target.id, for: peer, force: true)
            }
            path.append(route(target, on: peer))
          },
          onMarkRead: {
            guard !archived else { return }
            markThreadRead(chat.id, for: peer)
          }
        ) { branch in
          guard self.peer?.id == peer.id, path.last == destination, snapshot?.full == true
          else {
            return
          }
          BranchHints.record(peer, branch.id)
          path.append(route(branch, on: peer))
          Task { await refresh(manual: false) }
        }
        // Replacing a route at the same depth must also replace its Conversation state.
        .id(chat.id)
      }
    }
  }
  private var rootNavigationStack: some View {
    NavigationStack(path: $path) {
      rootContent
        .navigationTitle(rootTitle)
        .navigationBarTitleDisplayMode(hasPairedHost ? .large : .automatic)
        .navigationDestination(for: Route.self, destination: routeDestination)
        .toolbar {
          if let activeCatalog = effectiveCatalog, hasPairedHost && path.isEmpty {
            ToolbarItem(placement: .principal) {
              HostTitle(hosts: activeCatalog, title: collapsedTitle, state: picker, actions: hostActions)
                .environment(navTitleCollapse)
            }
          }
          if peer != nil {
            ToolbarItem(placement: .topBarLeading) {
              Button {
                settings = true
              } label: {
                Image(systemName: "gearshape").foregroundStyle(Color.indigo)
              }.accessibilityLabel("设置").accessibilityIdentifier("home.settings")
            }
          }
        }
    }
    .id(accessEpoch)
    .preferredColorScheme(theme.scheme)
  }

  @ViewBuilder
  private var shareTargetSheetContent: some View {
    if let peer {
      ShareTargetSheet(
        inbox: shareInbox,
        snapshot: snapshot,
        currentConversationId: path.last?.owner == peer.id ? path.last?.chat.id : nil,
        onSelectProject: { project in
          guard self.peer?.id == peer.id, snapshot?.full == true else { return }
          let draftChat = Snapshot.Chat(
            id: UUID().uuidString,
            title: project.name,
            project: project.id,
            active: false,
            localDraft: true
          )
          pendingShareRoute = route(draftChat, on: peer)
          shareInbox.deliver(to: draftChat.id, notifyImmediately: false)
        },
        onSelectConversation: { chat in
          guard self.peer?.id == peer.id, snapshot?.permits(chat) == true else { return }
          if path.last?.owner == peer.id && path.last?.chat.id == chat.id {
            pendingShareRoute = nil
            shareInbox.deliver(to: chat.id, notifyImmediately: true)
          } else {
            if !chat.localDraft && chat.isArchived != true && chat.unread == true {
              markThreadRead(chat.id, for: peer, force: true)
            }
            pendingShareRoute = route(chat, on: peer)
            shareInbox.deliver(to: chat.id, notifyImmediately: false)
          }
        }
      )
    }
  }

  private func applyRootPresentation<V: View>(to content: V) -> some View {
    content
      .task(id: phase == .active ? (peer?.id ?? "welcome") : nil) {
        ModexE2EE.shared.setPersistHandler { updated in
          Task { @MainActor in persistRelayUpdate(updated) }
        }
        guard phase == .active else { return }
        ModexConnectionPool.shared.clearRouteCache()
        pollDebouncer.reset()
        if !isDemoMode && catalog == nil { catalog = try? Keychain.read() }
        if isDemoMode { ModexDemoGateway.shared.ensureSeeded() }
        guard peer != nil else { return }
        shareInbox.receiveFromAppGroup()
        while !Task.isCancelled {
          await refresh(manual: false)
          // Slow down home-list background polling while actively inside a chat so
          // root snapshot updates don't compete with chat scrolling or streaming.
          let interval: Int = pollDebouncer.nextPollIntervalSeconds(
            inChat: !path.isEmpty,
            hasError: message != nil
          )
          try? await Task.sleep(for: .seconds(interval))
        }
      }
      .sheet(isPresented: $settings, onDismiss: finishHostSheet) {
        if let peer, let activeCatalog = effectiveCatalog {
          MobileSettings(
            device: peer, snapshot: snapshot, hosts: activeCatalog,
            actions: (!isDemoMode && path.isEmpty) ? hostActions : nil,
            openTask: { item in
              guard self.peer?.id == peer.id, snapshot?.full == true else { return }
              settings = false
              if path.last?.chat.id != item.id { path.append(route(item, on: peer)) }
            },
            onExitDemo: isDemoMode ? { exitDemoMode() } : nil
          ).modexPage()
        }
      }
      .overlay {
        if let activeCatalog = effectiveCatalog, hasPairedHost, path.isEmpty, !isDemoMode {
          HostSlidePicker(
            state: picker, hosts: activeCatalog, actions: hostActions,
            current: message == nil ? snapshot : nil)
        }
      }
      .sheet(isPresented: $addingHost, onDismiss: { pairingMessage = nil }) {
        AddHostPage(pairing: pairing, error: pairingMessage) { text in
          Task { await pair(text) }
        }
      }
      .alert(
        "主机配对",
        isPresented: Binding(
          get: { hostError != nil }, set: { if !$0 { hostError = nil } })
      ) {
        Button("知道了", role: .cancel) {}
      } message: {
        Text(hostError ?? "")
      }
  }

  private func applyRootShareOverlays<V: View>(to content: V) -> some View {
    content
      .overlay(alignment: .bottom) {
        if shareInbox.hasStagedContent && !shareInbox.showSheet && path.isEmpty && hasPairedHost {
          SharePendingDeliveryPill(
            fileCount: shareInbox.files.count,
            hasSharedText: !(shareInbox.sharedText?.isEmpty ?? true),
            onTap: { shareInbox.showSheet = true }
          )
          .transition(.move(edge: .bottom).combined(with: .opacity))
        }
      }
      .onOpenURL { url in
        if let threadID = ThreadLink.threadID(from: url) {
          handleOpenThread(threadID: threadID, deviceID: nil)
        } else {
          handleIncomingShareURL(url)
        }
      }
      .sheet(
        isPresented: $shareInbox.showSheet,
        onDismiss: {
          if let target = pendingShareRoute {
            pendingShareRoute = nil
            if path.last != target {
              path = [target]
            }
            shareInbox.notifyDeliveryReady()
          }
        }
      ) {
        shareTargetSheetContent
      }
      .alert(
        "外部分享",
        isPresented: Binding(
          get: { shareAlertMessage != nil },
          set: { if !$0 { shareAlertMessage = nil } }
        )
      ) {
        Button("知道了", role: .cancel) {}
      } message: {
        Text(shareAlertMessage ?? "")
      }
  }

  private func applyRootEvents<V: View>(to content: V) -> some View {
    content
      .onReceive(NotificationCenter.default.publisher(for: .modexRequestReconnect)) { _ in
        ModexConnectionPool.shared.clearRouteCache()
        pollDebouncer.reset()
        Task { await refresh(manual: true) }
      }
      .onReceive(NotificationCenter.default.publisher(for: .modexUpdateGrantVersion)) { note in
        let version =
          (note.userInfo?["grantVersion"] as? String)
          ?? (note.object as? String)
        let targetDeviceID = (note.userInfo?["deviceId"] as? String) ?? peer?.id
        if let version, !version.isEmpty, let targetDeviceID {
          overrideGrantVersion = (deviceID: targetDeviceID, version: version)
        }
        Task { await refresh(manual: false) }
      }
      // A notification can arrive before the window exists or the Keychain unlocks.
      .onChange(
        of: phase == .active && hasPairedHost && !pairing
          ? ModexNotificationManager.shared.pendingNotification : nil,
        initial: true
      ) { _, target in
        guard let target else { return }
        ModexNotificationManager.shared.pendingNotification = nil
        handleOpenThread(threadID: target.threadID, deviceID: target.deviceID)
      }
      .onChange(of: phase) { _, value in
        if value != .active {
          picker.dismiss()
        }
      }
      .onChange(of: path.last?.chat.id) { previous, current in
        ModexNotificationManager.shared.viewingThread(current)
        if pendingOpenThread?.sourceID != current { pendingOpenThread = nil }
        if previous != nil && current == nil {
          Task { await refresh(manual: false) }
        }
      }
  }

  private func applyRootEnvironment<V: View>(to content: V) -> some View {
    content
      .environment(navTitleCollapse)
      .environmentObject(models)
      .environment(\.permissionAccess, PermissionAccess(snapshot))
      .environment(\.canChooseSpeed, snapshot?.full == true && snapshot?.turnSpeed == true)
      .task(id: snapshot?.full == true ? peer : nil) {
        await models.load(snapshot?.full == true ? peer : nil)
      }
      .environment(
        \.pluginPermissions,
        PluginPermissions(
          admin: snapshot?.pluginAdmin == true, packages: snapshot?.pluginLifecycle == true)
      )
      .environment(\.mcpAdmin, snapshot?.mcpAdmin == true)
      .environment(\.memoryAdmin, snapshot?.memoryAdmin == true)
      .environment(
        \.scheduleAccess,
        ScheduleAccess(read: snapshot?.schedules == true, manage: snapshot?.scheduleAdmin == true)
      )
  }

  var body: some View {
    let presented = applyRootPresentation(to: rootNavigationStack)
    let shared = applyRootShareOverlays(to: presented)
    let wired = applyRootEvents(to: shared)
    return applyRootEnvironment(to: wired)
  }
  private var hostActions: HostActions {
    .init(
      select: select, rename: rename, remove: { remove($0, notify: true) },
      add: {
        guard path.isEmpty else { return }
        if settings {
          pendingAdd = true
          settings = false
        } else {
          addingHost = true
        }
      })
  }
  private func finishHostSheet() {
    if pendingAdd {
      pendingAdd = false
      addingHost = true
    }
  }
  @MainActor private func replace(_ updated: PairedHosts) throws {
    guard !isDemoMode else { return }
    guard let catalog else { throw LinkFailure.keychain }
    try Keychain.save(updated, replacing: catalog)
    let changed = updated.activeID != catalog.activeID
    if changed {
      pendingOpenThread = nil
      requestNumber += 1
      snapshot = nil
      overrideGrantVersion = nil
      message = nil
      failureKind = nil
      pollDebouncer.reset()
      picker.dismiss()
      navTitleCollapse.isCollapsed = false
      navTitleCollapse.isPressed = false
      addingHost = false
      clearPrivateViews()
    }
    self.catalog = updated
  }
  @MainActor private func select(_ device: Device) {
    guard !pairing, path.isEmpty, var next = catalog,
      next.devices.contains(device), next.activeID != device.id
    else { return }
    next.activeID = device.id
    do {
      try replace(next)
      UISelectionFeedbackGenerator().selectionChanged()
    } catch { hostError = error.localizedDescription }
  }
  @MainActor private func rename(_ device: Device, _ name: String) {
    guard var next = catalog, let index = next.devices.firstIndex(of: device) else { return }
    let alias = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard alias.count <= 48 else { return }
    next.devices[index].alias = alias.isEmpty ? nil : alias
    do { try replace(next) } catch { hostError = error.localizedDescription }
  }
  @MainActor private func persistRelayUpdate(_ updated: Device) {
    guard !updated.isDemo else { return }
    guard var next = catalog,
      let idx = next.devices.firstIndex(where: { $0.id == updated.id && $0.host.pin == updated.host.pin })
    else { return }
    var target = next.devices[idx]
    var changed = false
    if let k = updated.e2eeKey, target.e2eeKey != k {
      target.e2eeKey = k
      changed = true
    }
    if let r = updated.host.relayURL, target.host.relayURL != r {
      target.host.relayURL = r
      changed = true
    }
    if let pk = updated.host.e2eePub, target.host.e2eePub != pk {
      target.host.e2eePub = pk
      changed = true
    }
    if let gw = updated.host.gatewayID, target.host.gatewayID != gw {
      target.host.gatewayID = gw
      changed = true
    }
    let validLAN = updated.host.addresses.filter(Host.lan)
    if !validLAN.isEmpty && validLAN.count <= 6 && target.host.addresses != validLAN {
      target.host.addresses = validLAN
      changed = true
    }
    if (1024...65535).contains(updated.host.port) && target.host.port != updated.host.port {
      target.host.port = updated.host.port
      changed = true
    }
    guard changed else { return }
    next.devices[idx] = target
    try? replace(next)
  }
  @MainActor private func remove(_ device: Device, notify: Bool) {
    if device.isDemo {
      exitDemoMode()
      return
    }
    guard var next = catalog, next.devices.contains(where: { $0.id == device.id }) else { return }
    ModexE2EE.shared.forgetDevice(device.id)
    ModexE2EE.shared.clearCapabilities(
      hostOrURL: device.host.relayURL, gatewayID: device.host.expectedGatewayID)
    ModexConnectionPool.shared.invalidate(pin: device.host.pin)
    ModexSessionCache.shared.clear(deviceID: device.id)
    ModexMediaDiskCache.shared.clear(deviceID: device.id)
    AttachmentPreviewTempStore.clearAllPreviewFiles()
    ModexImageCache.shared.clearAll()
    DocumentLinkCache.shared.clearAll()
    InlineMarkdownCache.shared.clearAll()
    next.remove(device.id)
    do {
      try replace(next)
    } catch {
      if !notify {
        snapshot = nil
        clearPrivateViews()
      }
      hostError = error.localizedDescription
      return
    }
    BranchHints.clear(device)
    ProjectOrder.clear(device)
    UserDefaults.standard.removeObject(forKey: "pinned-" + BranchHints.digest(device.id))
    UserDefaults.standard.removeObject(forKey: "favorite.models." + device.id)
    if notify {
      Task {
        do { try await API.remove(device) } catch LinkFailure.revoked {} catch {
          hostError = String(localized: "已从本机移除，请在「\(device.displayName)」的网关核对撤销结果。")
        }
      }
    } else {
      hostError = String(localized: "「\(device.displayName)」已撤销此设备的配对。")
    }
  }
  private var welcome: some View {
    OnboardingGuide(
      pairing: pairing, message: message,
      accept: { text in Task { await pair(text) } },
      onDemoTapped: { enterDemoMode() })
  }
  @MainActor private func enterDemoMode() {
    guard !pairing else { return }
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    cleanupDemoEphemeralState()
    ModexDemoGateway.shared.reset()
    requestNumber += 1
    snapshot = nil
    overrideGrantVersion = nil
    message = nil
    failureKind = nil
    pollDebouncer.reset()
    picker.dismiss()
    navTitleCollapse.isCollapsed = false
    navTitleCollapse.isPressed = false
    addingHost = false
    clearPrivateViews()
    isDemoMode = true
  }
  @MainActor private func exitDemoMode() {
    guard isDemoMode else { return }
    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    isDemoMode = false
    requestNumber += 1
    snapshot = nil
    overrideGrantVersion = nil
    message = nil
    failureKind = nil
    pollDebouncer.reset()
    picker.dismiss()
    navTitleCollapse.isCollapsed = false
    navTitleCollapse.isPressed = false
    addingHost = false
    clearPrivateViews()
    cleanupDemoEphemeralState()
    ModexDemoGateway.shared.reset()
  }
  @MainActor private func cleanupDemoEphemeralState() {
    let demo = ModexDemoGateway.shared.demoDevice
    ModexConnectionPool.shared.invalidate(pin: demo.host.pin)
    ModexSessionCache.shared.clear(deviceID: demo.id)
    ModexMediaDiskCache.shared.clear(deviceID: demo.id)
    AttachmentPreviewTempStore.clearAllPreviewFiles()
    BranchHints.clear(demo)
    ProjectOrder.clear(demo)
    UserDefaults.standard.removeObject(forKey: "pinned-" + BranchHints.digest(demo.id))
    UserDefaults.standard.removeObject(forKey: "favorite.models." + demo.id)
  }
  @MainActor private func pair(_ text: String) async {
    guard !pairing, catalog != nil else { return }
    pairing = true
    pairingMessage = nil
    if peer == nil {
      message = nil
      failureKind = nil
    }
    defer { pairing = false }
    do {
      #if targetEnvironment(simulator)
        let deviceName = String(localized: "iPhone 模拟器")
      #else
        let deviceName = UIDevice.current.model
      #endif
      let (candidate, _) = try Host.parse(text)
      if let existingDevice = catalog?.devices.first(where: { $0.host.pin == candidate.pin }) {
        let existing = ModexE2EE.shared.latestDevice(existingDevice)
        let newLAN = candidate.addresses.filter(Host.lan)
        guard !newLAN.isEmpty else { throw LinkFailure.duplicate }

        let verified = try await API.verifyLANAddresses(
          Host(addresses: newLAN, port: candidate.port, pin: existing.host.pin),
          token: existing.token
        )
        guard var updated = catalog,
          let existingIdx = updated.devices.firstIndex(where: {
            $0.id == existing.id && $0.host.pin == existing.host.pin
          })
        else { throw LinkFailure.keychain }
        var seen = Set<String>()
        var refreshedAddrs: [String] = []
        for ip in ([verified.verifiedIP] + verified.syncedAddresses + newLAN) where Host.lan(ip) {
          if seen.insert(ip).inserted {
            refreshedAddrs.append(ip)
            if refreshedAddrs.count == 6 { break }
          }
        }
        var refreshed = ModexE2EE.shared.latestDevice(updated.devices[existingIdx])
        let oldHost = refreshed.host
        refreshed.host.addresses = refreshedAddrs
        refreshed.host.port = candidate.port
        if let r = verified.relayURL ?? candidate.relayURL, RelayPoolResolver.isValidRelayURL(r) {
          refreshed.host.relayURL = r
        }
        if refreshed.host.e2eePub == nil, let pk = candidate.e2eePub {
          refreshed.host.e2eePub = pk
        }
        if refreshed.host.gatewayID == nil, let gw = candidate.gatewayID {
          refreshed.host.gatewayID = gw
        }
        updated.devices[existingIdx] = refreshed
        try replace(updated)
        ModexConnectionPool.shared.invalidateLANRoute(for: oldHost)
        ModexConnectionPool.shared.invalidateLANRoute(for: refreshed.host)
        ModexE2EE.shared.updateDevice(refreshed)
        addingHost = false
        if updated.activeID == refreshed.id {
          message = nil
          failureKind = nil
          pollDebouncer.reset()
          Task { await refresh(manual: true) }
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        CopiedHUD.show(String(localized: "已更新主机局域网地址"))
        return
      }
      let next = try await API.pair(text, name: deviceName)
      do {
        guard var updated = catalog else { throw LinkFailure.keychain }
        try updated.add(next)
        try replace(updated)
      } catch {
        // A credential the device cannot retain should not leave a paired entry.
        try? await API.remove(next)
        throw error
      }
      UINotificationFeedbackGenerator().notificationOccurred(.success)
    } catch {
      if addingHost {
        pairingMessage = error.localizedDescription
      } else {
        failureKind = error as? LinkFailure
        message = error.localizedDescription
      }
    }
  }
  @MainActor private func handleIncomingShareURL(_ url: URL) {
    if url.isFileURL {
      guard hasPairedHost else {
        // Remove orphaned Documents/Inbox copy if user is not paired yet.
        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
          let inboxDir = docs.appendingPathComponent("Inbox", isDirectory: true)
          if ShareExtensionHandoff.isPathContained(url, inside: inboxDir, resolveSymlinks: true) {
            try? FileManager.default.removeItem(at: url)
          }
        }
        shareAlertMessage = String(localized: "请先配对电脑端网关（或进入演示模式），再分享文件到 Modex。")
        return
      }
      shareInbox.receive([url])
      return
    }
    let scheme = url.scheme?.lowercased() ?? ""
    guard (scheme == ShareExtensionHandoff.deepLinkScheme || scheme == "codexmobile"),
      url.host?.lowercased() == ShareExtensionHandoff.deepLinkHost
    else { return }
    guard hasPairedHost else {
      shareInbox.discardAppGroupInbox()
      shareAlertMessage = String(localized: "请先配对电脑端网关（或进入演示模式），再分享内容到 Modex。")
      return
    }
    let batchID = URLComponents(url: url, resolvingAgainstBaseURL: false)?
      .queryItems?
      .first(where: { $0.name == "batch" })?
      .value
    shareInbox.receiveFromAppGroup(preferredBatchId: batchID)
  }

  @MainActor private func handleOpenThread(threadID: String, deviceID: String?) {
    let cleanThread = threadID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanThread.isEmpty, !pairing else { return }
    if let deviceID, !deviceID.isEmpty, peer?.id != deviceID {
      guard var next = catalog, next.devices.contains(where: { $0.id == deviceID }) else { return }
      next.activeID = deviceID
      do {
        try replace(next)
        pendingOpenThread = (deviceID: deviceID, threadID: cleanThread, sourceID: nil)
        Task { await refresh(manual: false) }
      } catch {
        hostError = error.localizedDescription
      }
      return
    }
    guard let activePeer = peer else { return }
    if let snap = snapshot, let chat = snap.chats.first(where: { $0.id == cleanThread }) {
      // A later tap can resolve immediately while the previous one awaits a refresh.
      pendingOpenThread = nil
      openThreadFromNotification(chat, on: activePeer, in: snap)
    } else {
      pendingOpenThread = (deviceID: activePeer.id, threadID: cleanThread, sourceID: path.last?.chat.id)
      Task { await refresh(manual: false) }
    }
  }
  @MainActor private func openThreadFromNotification(
    _ chat: Snapshot.Chat, on device: Device, in snap: Snapshot
  ) {
    guard peer?.id == device.id, snap.permits(chat) else { return }
    settings = false
    picker.dismiss()
    addingHost = false
    if path.last?.chat.id == chat.id && path.last?.owner == device.id
      && path.last?.epoch == accessEpoch
    {
      return
    }
    if !chat.localDraft && chat.isArchived != true && chat.unread == true {
      markThreadRead(chat.id, for: device, force: true)
    }
    path = [route(chat, on: device)]
  }
  @MainActor private func clearPrivateViews() {
    ModexNotificationManager.shared.resetActiveHost()
    path = []
    settings = false
    pendingMarkRead.removeAll()
    recentMarkReadAt.removeAll()
    pendingRenames.removeAll()
    accessEpoch += 1
    newChatDrafts = NewChatDrafts()
    MarkdownBlockCache.shared.clearAll()
    InlineMarkdownCache.shared.clearAll()
    CodeSyntaxHighlighter.clearCache()
    ModexImageCache.shared.clearAll()
    DocumentLinkCache.shared.clearAll()
    ModexSessionCache.shared.clearMemoryOnly()
    NotificationCenter.default.post(name: .modexClearExtraCaches, object: nil)
  }
  @MainActor private func refresh(manual: Bool = true) async {
    guard let device = peer else { return }
    requestNumber += 1
    let ticket = requestNumber
    do {
      let next = try await API.snapshot(device)
      guard ticket == requestNumber && peer?.id == device.id && !Task.isCancelled else { return }
      pollDebouncer.recordSuccess()
      let rebound =
        !(snapshot?.scope ?? "").isEmpty
        && (snapshot?.grantVersion ?? "legacy") != (next.grantVersion ?? "legacy")
      if rebound || (snapshot?.goals == true && next.goals != true)
        || (snapshot?.review == true && next.review != true)
        || (snapshot?.mcpAdmin == true && next.mcpAdmin != true)
        || (snapshot?.mcpDetails == true && next.mcpDetails != true)
        || (snapshot?.terminalCommands == true && next.terminalCommands != true)
        || (snapshot?.terminalStop == true && next.terminalStop != true)
        || (snapshot?.memoryAdmin == true && next.memoryAdmin != true)
        || (snapshot?.schedules == true && next.schedules != true)
        || (snapshot?.scheduleAdmin == true && next.scheduleAdmin != true)
        || (snapshot?.cockpitQuotas == true && next.cockpitQuotas != true)
        || (snapshot?.accountSwitch == true && next.accountSwitch != true)
        || (snapshot?.resetCredit == true && next.resetCredit != true)
        || (snapshot?.turnSpeed == true && next.turnSpeed != true)
        || (snapshot?.permissionModes == true && next.permissionModes != true)
        || (snapshot?.fullAccess == true && next.fullAccess != true)
        || (snapshot?.usageHistory == true && next.usageHistory != true)
        || (snapshot?.pluginLifecycle == true && next.pluginLifecycle != true)
        || (snapshot?.pluginAdmin == true && next.pluginAdmin != true)
        || (snapshot?.compact == true && next.compact != true)
        || (snapshot?.skillAdmin == true && next.skillAdmin != true)
        || (snapshot?.documents == true && next.documents != true)
        || (snapshot?.workspace == true && next.workspace != true)
        || (snapshot?.files == true && next.files != true)
        || (snapshot?.patchApproval == true && next.patchApproval != true)
        || (snapshot?.changes == true && next.changes != true)
      {
        clearPrivateViews()
      } else if let old = snapshot?.scope, !old.isEmpty, old != next.scope && next.scope != "*" {
        clearPrivateViews()
      }
      var reconciled = next
      for idx in reconciled.chats.indices {
        let tid = reconciled.chats[idx].id
        if pendingMarkRead.contains(tid) {
          reconciled.chats[idx].unread = false
        } else if reconciled.chats[idx].unread == true {
          recentMarkReadAt.removeValue(forKey: tid)
        }
        if let pendingTitle = pendingRenames[tid] {
          reconciled.chats[idx].title = pendingTitle
        }
      }
      if overrideGrantVersion?.deviceID == device.id {
        overrideGrantVersion = nil
      }
      if snapshot != reconciled {
        snapshot = reconciled
      }
      let isOfficialRelay = device.host.relayURL.map(RelayPoolResolver.isOfficialRelayHost) ?? false
      AttachmentRules.syncUploadLimits(
        maxUploadMB: reconciled.maxUploadMB,
        relayMaxUploadMB: reconciled.relayMaxUploadMB,
        officialRelayHost: isOfficialRelay)
      if message != nil || failureKind != nil {
        message = nil
        failureKind = nil
      }
      let activeThreadID = path.last?.owner == device.id ? path.last?.chat.id : nil
      let isMultiHost = (effectiveCatalog?.devices.count ?? 1) > 1
      let update = ModexSnapshotUpdate(
        deviceID: device.id,
        deviceName: device.displayName,
        device: device,
        isMultiHost: isMultiHost,
        snapshot: reconciled,
        activeThreadID: activeThreadID
      )
      var info: [String: Any] = [
        "deviceId": device.id,
        "deviceName": device.displayName,
        "snapshot": reconciled,
      ]
      if let activeThreadID {
        info["activeThreadId"] = activeThreadID
      }
      NotificationCenter.default.post(
        name: .modexSnapshotUpdated,
        object: update,
        userInfo: info
      )
      if let pending = pendingOpenThread, pending.deviceID == device.id {
        var chat = reconciled.chats.first(where: { $0.id == pending.threadID })
        if chat == nil, reconciled.full, let current = peer {
          // A new thread can reach Bark before the cached overview updates.
          let page = try? await API.fetch(ChatBrowser.Page.self, current, "threads")
          guard ticket == requestNumber, !Task.isCancelled, peer?.id == device.id,
            pendingOpenThread?.threadID == pending.threadID
          else { return }
          chat = page?.chats.first(where: { $0.id == pending.threadID })
        }
        pendingOpenThread = nil
        if let chat {
          openThreadFromNotification(chat, on: device, in: reconciled)
        }
      }

    } catch {
      guard ticket == requestNumber && peer?.id == device.id && !Task.isCancelled else { return }
      if case LinkFailure.revoked = error {
        pollDebouncer.reset()
        remove(device, notify: false)
        return
      }
      let isTransientOffline: Bool = {
        if case LinkFailure.offline = error { return true }
        return false
      }()
      let shouldSurface = pollDebouncer.recordFailure(
        isTransientOffline: isTransientOffline,
        hasActiveSession: snapshot != nil,
        currentlyShowingIssue: message != nil,
        manual: manual
      )
      if shouldSurface {
        failureKind = error as? LinkFailure
        message = error.localizedDescription
      }
    }
  }
}
