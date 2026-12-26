import SwiftUI

extension Notification.Name {
  static let modexThreadMarkedRead = Notification.Name("modexThreadMarkedRead")
  static let modexRequestReconnect = Notification.Name("modexRequestReconnect")
}

@main struct MobileApp: App {
  init() {
    _ = ModexSwipeActionAdjuster.activateOnce
  }
  var body: some Scene { WindowGroup { MainView().tint(.indigo) } }
}

struct MainView: View {
  @State private var catalog = try? Keychain.read()
  private var peer: Device? {
    var device = catalog?.current
    device?.grantVersion = snapshot?.grantVersion
    return device
  }
  @State private var picker = HostPickerState()
  @State private var addingHost = false
  @State private var pendingAdd = false
  @State private var pairingMessage: String?
  @State private var hostError: String?
  @AppStorage("home.hostTitle") private var useHostTitle = true
  @AppStorage("ui.theme") private var theme = MobileTheme.system
  private var hasPairedHost: Bool { peer != nil && !(catalog?.devices.isEmpty ?? true) }
  private var rootTitle: String {
    guard let peer else { return "" }
    guard useHostTitle else { return "Modex" }
    let name = peer.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? "Modex" : name
  }
  @State private var snapshot: Snapshot?
  @State private var requestNumber = 0
  @State private var accessEpoch = 0
  @State private var message: String?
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
          await refresh()
        }
      } catch {
        recentMarkReadAt.removeValue(forKey: threadId)
        // Best-effort read-receipt sync; subsequent overview refresh reconciles server truth.
      }
    }
  }
  @Environment(\.scenePhase) var phase
  var body: some View {
    NavigationStack(path: $path) {
      Group {
        if catalog == nil {
          ContentUnavailableView {
            Label("无法读取已配对主机", systemImage: "lock")
          } description: {
            Text("请解锁此设备再试，原有配对不会被覆盖。")
          } actions: {
            Button("重试") { catalog = try? Keychain.read() }
          }
        } else if let peer {
          HomeView(
            device: peer, snapshot: snapshot, error: message,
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
            refresh: refresh)
        } else {
          welcome
        }
      }
      .navigationTitle(rootTitle)
      .navigationBarTitleDisplayMode(hasPairedHost ? .inline : .automatic)
      .navigationDestination(for: Route.self) { destination in
        if let peer, peer.id == destination.owner, accessEpoch == destination.epoch {
          let chat = destination.chat
          if chat.localDraft {
            DraftConversation(device: peer, target: chat, authorized: snapshot?.full == true) {
              created in
              guard self.peer?.id == peer.id, path.last == destination, snapshot?.full == true
              else {
                return
              }
              path[path.count - 1] = route(created, on: peer)
              Task { await refresh() }
            }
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
              Task { await refresh() }
            }
          }
        }
      }
      .toolbar {
        if let catalog, hasPairedHost && path.isEmpty {
          ToolbarItem(placement: .principal) {
            HostTitle(hosts: catalog, title: rootTitle, state: picker, actions: hostActions)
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
    .task(id: phase == .active ? (peer?.id ?? "welcome") : nil) {
      ModexE2EE.shared.setPersistHandler { updated in
        Task { @MainActor in persistRelayUpdate(updated) }
      }
      guard phase == .active else { return }
      ModexConnectionPool.shared.clearRouteCache()
      if catalog == nil { catalog = try? Keychain.read() }
      guard peer != nil else { return }
      while !Task.isCancelled {
        await refresh()
        // Slow down home-list background polling while actively inside a chat so
        // root snapshot updates don't compete with chat scrolling or streaming.
        let interval: Int = path.isEmpty ? 6 : 20
        try? await Task.sleep(for: .seconds(interval))
      }
    }
    .sheet(isPresented: $settings, onDismiss: finishHostSheet) {
      if let peer, let catalog {
        MobileSettings(
          device: peer, snapshot: snapshot, hosts: catalog,
          actions: path.isEmpty ? hostActions : nil,
          openTask: { item in
            guard self.peer?.id == peer.id, snapshot?.full == true else { return }
            settings = false
            if path.last?.chat.id != item.id { path.append(route(item, on: peer)) }
          }
        ).modexPage()
      }
    }
    .overlay {
      if let catalog, hasPairedHost, path.isEmpty {
        HostSlidePicker(
          state: picker, hosts: catalog, actions: hostActions,
          current: message == nil ? snapshot : nil)
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: .modexRequestReconnect)) { _ in
      ModexConnectionPool.shared.clearRouteCache()
      Task { await refresh() }
    }
    .onChange(of: phase) { _, value in
      if value != .active { picker.dismiss() }
    }
    .onChange(of: path.isEmpty) { wasEmpty, isEmpty in
      if !wasEmpty && isEmpty {
        Task { await refresh() }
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
    .environmentObject(models)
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
    guard let catalog else { throw LinkFailure.keychain }
    try Keychain.save(updated, replacing: catalog)
    let changed = updated.activeID != catalog.activeID
    if changed {
      requestNumber += 1
      snapshot = nil
      message = nil
      picker.dismiss()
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
    guard changed else { return }
    next.devices[idx] = target
    try? replace(next)
  }
  @MainActor private func remove(_ device: Device, notify: Bool) {
    guard var next = catalog, next.devices.contains(where: { $0.id == device.id }) else { return }
    ModexE2EE.shared.forgetDevice(device.id)
    ModexConnectionPool.shared.invalidate(pin: device.host.pin)
    ModexSessionCache.shared.clear(deviceID: device.id)
    ModexMediaDiskCache.shared.clear(deviceID: device.id)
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
          hostError = "已从本机移除，请在「\(device.displayName)」的网关核对撤销结果。"
        }
      }
    } else {
      hostError = "「\(device.displayName)」已撤销此设备的配对。"
    }
  }
  private var welcome: some View {
    OnboardingGuide(
      pairing: pairing, message: message,
      accept: { text in Task { await pair(text) } })
  }
  @MainActor private func pair(_ text: String) async {
    guard !pairing, catalog != nil else { return }
    pairing = true
    pairingMessage = nil
    if peer == nil { message = nil }
    defer { pairing = false }
    do {
      #if targetEnvironment(simulator)
        let deviceName = "iPhone 模拟器"
      #else
        let deviceName = UIDevice.current.model
      #endif
      let (candidate, _) = try Host.parse(text)
      if catalog?.contains(candidate) == true { throw LinkFailure.duplicate }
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
        message = error.localizedDescription
      }
    }
  }
  @MainActor private func clearPrivateViews() {
    path = []
    settings = false
    pendingMarkRead.removeAll()
    recentMarkReadAt.removeAll()
    pendingRenames.removeAll()
    accessEpoch += 1
    MarkdownBlockCache.shared.clearAll()
    InlineMarkdownCache.shared.clearAll()
    CodeSyntaxHighlighter.clearCache()
    ModexImageCache.shared.clearAll()
    DocumentLinkCache.shared.clearAll()
    ModexSessionCache.shared.clearMemoryOnly()
  }
  @MainActor private func refresh() async {
    guard let device = peer else { return }
    requestNumber += 1
    let ticket = requestNumber
    do {
      let next = try await API.snapshot(device)
      guard ticket == requestNumber && peer?.id == device.id && !Task.isCancelled else { return }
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
        || (snapshot?.turnSpeed == true && next.turnSpeed != true)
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
      if snapshot != reconciled {
        snapshot = reconciled
      }
      if message != nil {
        message = nil
      }

    } catch {
      guard ticket == requestNumber && peer?.id == device.id && !Task.isCancelled else { return }
      if case LinkFailure.revoked = error {
        remove(device, notify: false)
        return
      }
      message = error.localizedDescription
    }
  }
}
