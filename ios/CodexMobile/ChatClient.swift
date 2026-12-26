import Observation
import QuartzCore
import SwiftUI

struct ChatItem: Codable, Identifiable, Equatable {
  let id, role: String
  var text: String
  var status: String?
  var changes: Bool?
  var images: [ChatImageRef]?
}
struct ChatTurn: Codable, Identifiable, Equatable {
  let id: String
  var status: String
  let startedAt: Int
  var items: [ChatItem]
}
struct ChatPage: Decodable {
  let turns: [ChatTurn]
  let cursor: String
}
struct ChatSettings: Codable, Equatable {
  let mode, model, effort: String
  var speed: String?
}
struct ModeChange: Encodable { let from, to: String }
struct ChatEvent: Decodable, @unchecked Sendable {
  let textStart: Bool?
  let settings: ChatSettings?
  let canSwitchMode, canFork, isFork: Bool?
  let steps: [PlanStep]?
  let kind: String
  let history: ChatPage?
  let turn: ChatTurn?
  let turnId: String?
  let item: ChatItem?
  let tokens, window: Int?
  let review: ReviewPrompt?
  let reviewID: String?
  let canReadWorkspace, canReadDocuments: Bool?
  let canReadChanges, canSearchFiles, canCompact: Bool?
  let input, cached, output, reasoning, total: Int?
}
struct Mutation: Encodable {
  let kind: String
  var thread = ""
  var turn = ""
  var text = ""
  var model = ""
  var effort = ""
  var project = ""
  var entry = ""
  var version = ""
  var schedule: ScheduleDraft? = nil
  var skills: [String] = []
  var images: [Data] = []
  var reply: ReviewReply? = nil
  var mode: ModeChange? = nil
  var goal: GoalMutation? = nil
  var speed: TurnSpeed? = nil
  let requestId = UUID().uuidString
}
struct Receipt: Decodable {
  let thread, turn: String
  let needsLogin: Bool?
}
struct Resource: Decodable, Identifiable {
  let id, name, detail: String
  let enabled: Bool
  let options: [String]?
  let preferred: String?
  let images: Bool?
  let speeds: [String]?
  let skillScope, version: String?
  let server: MCPInventory?
  let plugin: PluginInfo?
  let memory: MemoryProfile?
}
extension API {
  static func path(_ name: String, _ items: [String: String]) -> String {
    var c = URLComponents()
    c.queryItems = items.map { URLQueryItem(name: $0.key, value: $0.value) }
    return name + "?" + (c.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
  }
  static func fetch<T: Decodable>(_ type: T.Type, _ device: Device, _ path: String) async throws
    -> T
  {
    let (data, _) = try await call(device, path: path, grantVersion: device.grantVersion)
    return try JSONDecoder().decode(type, from: data)
  }
  static func history(_ device: Device, _ id: String, cursor: String = "") async throws -> ChatPage
  {
    try await fetch(ChatPage.self, device, path("history", ["thread": id, "cursor": cursor]))
  }
  static func library(_ device: Device, _ kind: String) async throws -> [Resource] {
    try await fetch([Resource].self, device, path("library", ["kind": kind]))
  }
  static func mutate(_ device: Device, _ request: Mutation) async throws -> Receipt {
    let (data, _) = try await call(
      device, path: "action", method: "POST", body: JSONEncoder().encode(request),
      grantVersion: device.grantVersion)
    guard let result = try? JSONDecoder().decode(Receipt.self, from: data) else {
      throw LinkFailure.unknown
    }
    return result
  }
}
/// Isolated high-frequency transcript model so streaming text updates only invalidate
/// the message list (never `ChatComposer` or unrelated controls), and typing in `draft`
/// never invalidates the message list.
@Observable
@MainActor
final class TranscriptState {
  var turns: [ChatTurn] = [] {
    didSet {
      let nextLive = turns.last?.status == "inProgress"
      if isLive != nextLive { isLive = nextLive }
      let nextCurrent = turns.last?.id ?? ""
      if currentTurnID != nextCurrent { currentTurnID = nextCurrent }
      let nextIDs = turns.map(\.id)
      if turnIDs != nextIDs { turnIDs = nextIDs }
    }
  }
  var steps: [String: [PlanStep]] = [:]
  var revision: Int = 0
  private(set) var isLive: Bool = false
  private(set) var currentTurnID: String = ""
  private(set) var turnIDs: [String] = []
}

/// Frame-fenced VSync coalescer adapted from Multigravity's `StreamDisplayLinkFence`.
/// Accumulates rapid streaming `delta` tokens and applies them at most once per 50ms (~20Hz)
/// aligned to CoreAnimation VSync, while flushing immediately ahead of structural/urgent events.
@MainActor
final class StreamEventCoalescer {
  private final class WeakProxy: NSObject {
    weak var owner: StreamEventCoalescer?
    init(_ owner: StreamEventCoalescer) { self.owner = owner }
    @objc func handleVSync(_ link: CADisplayLink) {
      if let owner {
        MainActor.assumeIsolated { owner.onVSync(link) }
      } else {
        link.invalidate()
      }
    }
  }

  private struct PendingDelta {
    let turnId: String
    let itemId: String
    let role: String
    var text: String
    var status: String?
    var changes: Bool?
    var images: [ChatImageRef]?
  }

  private var displayLink: CADisplayLink?
  private var isFrameLocked = false
  private var lastApplyAt: CFTimeInterval = 0
  private var pendingDeltas: [PendingDelta] = []
  private var pendingDeltaIndex: [String: Int] = [:]
  private let coalesceInterval: CFTimeInterval = 0.05

  var onApplyDeltas: (([(turnId: String, item: ChatItem)]) -> Void)?

  deinit {
    displayLink?.invalidate()
  }

  func enqueueDelta(turnId: String, item: ChatItem) {
    let key = turnId + "\u{0}" + item.id
    if let idx = pendingDeltaIndex[key] {
      pendingDeltas[idx].text += item.text
      if let s = item.status { pendingDeltas[idx].status = s }
      if let c = item.changes { pendingDeltas[idx].changes = c }
      if let imgs = item.images { pendingDeltas[idx].images = imgs }
    } else {
      pendingDeltaIndex[key] = pendingDeltas.count
      pendingDeltas.append(
        PendingDelta(
          turnId: turnId, itemId: item.id, role: item.role, text: item.text,
          status: item.status, changes: item.changes, images: item.images))
    }

    let now = CACurrentMediaTime()
    if !isFrameLocked && (now - lastApplyAt) >= coalesceInterval {
      flushLocked(now: now)
      return
    }
    ensureDisplayLink()
  }

  func flushImmediately() {
    guard !pendingDeltas.isEmpty else { return }
    flushLocked(now: CACurrentMediaTime())
  }

  func reset() {
    displayLink?.invalidate()
    displayLink = nil
    isFrameLocked = false
    pendingDeltas.removeAll(keepingCapacity: false)
    pendingDeltaIndex.removeAll(keepingCapacity: false)
  }

  private func flushLocked(now: CFTimeInterval) {
    guard !pendingDeltas.isEmpty else { return }
    let batch = pendingDeltas.map { d in
      (
        turnId: d.turnId,
        item: ChatItem(
          id: d.itemId, role: d.role, text: d.text, status: d.status,
          changes: d.changes, images: d.images)
      )
    }
    pendingDeltas.removeAll(keepingCapacity: true)
    pendingDeltaIndex.removeAll(keepingCapacity: true)
    isFrameLocked = true
    lastApplyAt = now
    ensureDisplayLink()
    onApplyDeltas?(batch)
  }

  private func ensureDisplayLink() {
    guard displayLink == nil else { return }
    let proxy = WeakProxy(self)
    let link = CADisplayLink(target: proxy, selector: #selector(WeakProxy.handleVSync(_:)))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 60, preferred: 60)
    link.add(to: .main, forMode: .common)
    displayLink = link
  }

  private func onVSync(_ link: CADisplayLink) {
    isFrameLocked = false
    guard !pendingDeltas.isEmpty else {
      link.invalidate()
      if displayLink === link { displayLink = nil }
      return
    }
    let now = CACurrentMediaTime()
    if (now - lastApplyAt) >= coalesceInterval {
      flushLocked(now: now)
    }
  }
}

private final class WeakConversationBox: @unchecked Sendable {
  weak var value: Conversation?
  init(_ value: Conversation) { self.value = value }
}

@MainActor
final class Conversation: ObservableObject {
  let transcript = TranscriptState()
  var turns: [ChatTurn] {
    get { transcript.turns }
    set { transcript.turns = newValue }
  }
  var steps: [String: [PlanStep]] {
    get { transcript.steps }
    set { transcript.steps = newValue }
  }
  var revision: Int {
    get { transcript.revision }
    set { transcript.revision = newValue }
  }
  @Published var draft = ""
  var draftDefault: ModelChoice?
  var onCreated: ((Snapshot.Chat) -> Void)?
  @Published var quotes: [QuotedText] = []
  @Published var error: String?
  @Published var streaming = false
  @Published var isShowingCached = false
  @Published var denied = false
  @Published var busy = false
  @Published var paging = false
  @Published var cursor = ""
  @Published var earlier: [OutlineRow]?
  @Published var canReadWorkspace = false
  @Published var canReadDocuments = false
  @Published var canSearchFiles = false
  @Published var canReadChanges = false
  @Published var reviews: [ReviewPrompt] = []
  @Published var awaiting: Set<String> = []
  @Published var photos: [PhotoDraft] = []
  @Published var importing = false
  @Published var selectedSkills: [Resource] = []
  @Published var settings: ChatSettings?
  @Published var canFork = false
  @Published var canSwitchMode = false
  @Published var proposedMode: String?
  @Published var nextSpeed: TurnSpeed?
  var effectiveMode: String { proposedMode ?? settings?.mode ?? "" }
  var modelLabel: String {
    if !model.isEmpty { return effort.isEmpty ? model : model + " · " + effort }
    if let s = settings, !s.model.isEmpty { return s.model }
    return chat.model.flatMap { $0.isEmpty ? nil : $0 } ?? "默认模型"
  }
  func changeMode() {
    guard canSwitchMode, streaming, !live, !busy, let current = settings?.mode,
      ["plan", "default"].contains(current)
    else { return }
    let next = effectiveMode == "plan" ? "default" : "plan"
    proposedMode = next == current ? nil : next
  }
  private func updateSettings(_ s: ChatSettings?) {
    if let s, s.mode == proposedMode { proposedMode = nil }
    if let s, !model.isEmpty, s.model == model, s.effort == effort {
      model = ""
      effort = ""
    }
    if settings != s { settings = s }
  }
  @Published var model = "" {
    didSet { if !model.isEmpty && nextSpeed?.model != model { nextSpeed = nil } }
  }
  @Published var effort = ""
  @Published var usage: ContextUsage?
  @Published var canCompact = false
  @Published var compactRequest: String?
  @Published var queue: PendingQueue?
  @Published var queueRevision = 0
  @Published var detailsRevision = 0
  let device: Device
  let chat: Snapshot.Chat
  var live: Bool { transcript.isLive }
  var current: String { transcript.currentTurnID }
  private let streamCoalescer = StreamEventCoalescer()

  init(_ device: Device, _ chat: Snapshot.Chat) {
    self.device = device
    self.chat = chat
    streamCoalescer.onApplyDeltas = { [weak self] batch in
      self?.applyCoalescedDeltas(batch)
    }
    // Instant O(1) L1 memory hydration for zero-blank entry (mirroring Multigravity CacheManager).
    if !chat.localDraft,
      let cached = ModexSessionCache.shared.loadMemory(deviceID: device.id, threadID: chat.id),
      !cached.turns.isEmpty
    {
      hydrateFromCache(cached)
    }
  }

  private func hydrateFromCache(_ cached: CachedModexSession) {
    guard turns.isEmpty else { return }
    turns = cached.turns
    cursor = cached.cursor
    earlier = cached.earlier
    settings = cached.settings
    canReadWorkspace = cached.canReadWorkspace
    canReadDocuments = cached.canReadDocuments
    canSearchFiles = cached.canSearchFiles
    canReadChanges = cached.canReadChanges
    canFork = cached.canFork
    canSwitchMode = cached.canSwitchMode
    canCompact = cached.canCompact
    isShowingCached = true
    revision += 1
  }

  private func persistSessionSnapshot() {
    guard !chat.localDraft, !denied, !turns.isEmpty else { return }
    let snapshot = CachedModexSession(
      deviceID: device.id,
      threadID: chat.id,
      turns: turns,
      cursor: cursor,
      earlier: earlier,
      settings: settings,
      canReadWorkspace: canReadWorkspace,
      canReadDocuments: canReadDocuments,
      canSearchFiles: canSearchFiles,
      canReadChanges: canReadChanges,
      canFork: canFork,
      canSwitchMode: canSwitchMode,
      canCompact: canCompact,
      savedAt: Date()
    )
    ModexSessionCache.shared.save(snapshot, isStreaming: live)
  }

  func loadOlder() async {
    guard !cursor.isEmpty, !paging else { return }
    paging = true
    defer { paging = false }
    do {
      let page = try await API.history(device, chat.id, cursor: cursor)
      guard !denied, !Task.isCancelled else { return }
      let existing = Set(turns.map(\.id))
      turns.insert(contentsOf: page.turns.filter { !existing.contains($0.id) }, at: 0)
      if let earlier {
        let loaded = Set(page.turns.map(\.id))
        self.earlier = earlier.filter { !loaded.contains($0.id) }
      }
      cursor = page.cursor
      if cursor.isEmpty { earlier = nil }
      persistSessionSnapshot()
    } catch { self.error = error.localizedDescription }
  }
  func apply(_ page: ChatPage) {
    let nextTurns: [ChatTurn]
    var nextCursor = cursor
    var resetEarlier = false
    if let first = page.turns.first, let offset = turns.firstIndex(where: { $0.id == first.id }),
      offset > 0
    {
      nextTurns = Array(turns.prefix(offset)) + page.turns
    } else {
      if turns.first?.id != page.turns.first?.id || page.cursor.isEmpty { resetEarlier = true }
      nextTurns = page.turns
      nextCursor = page.cursor
    }
    if resetEarlier && earlier != nil { earlier = nil }
    if cursor != nextCursor { cursor = nextCursor }
    if turns != nextTurns {
      turns = nextTurns
      revision += 1
    }
    persistSessionSnapshot()
  }

  private func applyCoalescedDeltas(_ batch: [(turnId: String, item: ChatItem)]) {
    guard !batch.isEmpty, !denied else { return }
    var mutated = false
    var updated = turns
    for entry in batch {
      let tid = entry.turnId
      let item = entry.item
      if !updated.contains(where: { $0.id == tid }) {
        updated.append(
          ChatTurn(
            id: tid, status: "inProgress", startedAt: Int(Date().timeIntervalSince1970), items: []))
      }
      guard let turnIdx = updated.lastIndex(where: { $0.id == tid }) else { continue }
      if let itemIdx = updated[turnIdx].items.firstIndex(where: { $0.id == item.id }) {
        updated[turnIdx].items[itemIdx].text += item.text
      } else {
        updated[turnIdx].items.append(item)
      }
      mutated = true
    }
    if mutated {
      turns = updated
      revision += 1
      persistSessionSnapshot()
    }
  }

  func receive(_ event: ChatEvent) {
    if event.kind == "delta" {
      guard let tid = event.turnId, let item = event.item else { return }
      streamCoalescer.enqueueDelta(turnId: tid, item: item)
      return
    }
    // Preserve exact event ordering before applying any non-delta event.
    streamCoalescer.flushImmediately()

    switch event.kind {
    case "snapshot":
      if let history = event.history {
        if history.turns.last?.id != turns.last?.id || history.turns.last?.status == "inProgress" {
          nextSpeed = nil
        }
        if !reviews.isEmpty { reviews = [] }
        if !awaiting.isEmpty { awaiting = [] }
        let nextCompact = event.canCompact == true
        if canCompact != nextCompact { canCompact = nextCompact }
        let nextWorkspace = event.canReadWorkspace == true
        if canReadWorkspace != nextWorkspace { canReadWorkspace = nextWorkspace }
        let nextDocs = event.canReadDocuments == true
        if canReadDocuments != nextDocs { canReadDocuments = nextDocs }
        let nextSearch = event.canSearchFiles == true
        if canSearchFiles != nextSearch { canSearchFiles = nextSearch }
        let nextChanges = event.canReadChanges == true
        if canReadChanges != nextChanges { canReadChanges = nextChanges }
        let nextFork = event.canFork == true
        if canFork != nextFork { canFork = nextFork }
        if event.isFork == true { BranchHints.record(device, chat.id) }
        let nextSwitch = event.canSwitchMode == true
        if canSwitchMode != nextSwitch { canSwitchMode = nextSwitch }
        updateSettings(event.settings)
        if !steps.isEmpty { steps = [:] }
        apply(history)
        if !streaming { streaming = true }
        if isShowingCached { isShowingCached = false }
        if denied { denied = false }
        queueRevision += 1
        detailsRevision += 1
      }
    case "settings":
      if let next = event.settings, settings?.model != next.model { usage = nil }
      updateSettings(event.settings)
    case "plan":
      if let id = event.turnId, id == current, let items = event.steps {
        if steps[id] != items {
          steps[id] = items
          revision += 1
        }
      }
    case "review":
      guard let r = event.review, live, r.turn == current else { return }
      reviews.removeAll { $0.id == r.id }
      reviews.append(r)
      revision += 1
    case "resolved":
      if let id = event.reviewID { resolve(id) }
    case "turn":
      guard let t = event.turn else { return }
      if t.status != "inProgress" {
        detailsRevision += 1
        reviews.removeAll { $0.turn == t.id }
      } else {
        nextSpeed = nil
        reviews.removeAll { $0.turn != t.id }
      }
      if let index = turns.firstIndex(where: { $0.id == t.id }) {
        // Notifications may contain only the final answer or the latest tool call.
        var copy = turns[index]
        copy.status = t.status
        for item in t.items {
          if let position = copy.items.firstIndex(where: { $0.id == item.id }) {
            copy.items[position] = item
          } else {
            copy.items.append(item)
          }
        }
        if turns[index] != copy {
          turns[index] = copy
          revision += 1
        }
      } else {
        turns.append(t)
        revision += 1
      }
      persistSessionSnapshot()
    case "textStart", "item":
      guard let tid = event.turnId, let item = event.item else { return }
      if event.kind == "textStart" || event.textStart == true {
        // A restarted reply belongs after the new steering message. Never
        // rewrite another turn, a user message, or a settled transcript.
        if let turn = turns.lastIndex(where: { $0.id == tid }) {
          guard turns[turn].status == "inProgress" else { return }
          if let index = turns[turn].items.firstIndex(where: { $0.id == item.id }) {
            guard item.role == "assistant" || item.role == "plan",
              turns[turn].items[index].role == item.role
            else { return }
            turns[turn].items.remove(at: index)
            revision += 1
          }
        }
        if item.text.isEmpty { return }
      }
      if !turns.contains(where: { $0.id == tid }) {
        turns.append(
          ChatTurn(
            id: tid, status: "inProgress", startedAt: Int(Date().timeIntervalSince1970), items: []))
      }
      guard let turn = turns.lastIndex(where: { $0.id == tid }) else { return }
      if let index = turns[turn].items.firstIndex(where: { $0.id == item.id }) {
        if turns[turn].items[index] != item {
          turns[turn].items[index] = item
          revision += 1
        }
      } else {
        turns[turn].items.append(item)
        revision += 1
      }
      persistSessionSnapshot()
    case "queue": queueRevision += 1
    case "goal": detailsRevision += 1
    case "usage":
      if event.turnId == nil || event.turnId == current {
        let next = ContextUsage(event)
        if usage != next { usage = next }
      }
    default: break
    }
  }
  private var reconciliation: Task<Void, Never>?
  private var readSyncTask: Task<Void, Never>?
  private var hasMarkedInitialRead = false
  private var subscriptionID = UUID()
  private var isCurrentChecker: (() -> Bool)?
  private var streamRetry = 0
  var onMarkRead: (() -> Void)?

  private func scheduleTurnReadSync(serial: UUID) {
    readSyncTask?.cancel()
    readSyncTask = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
      guard let self, serial == self.subscriptionID, self.streaming, !self.denied,
        self.isCurrentChecker?() == true
      else { return }
      self.onMarkRead?()
    }
  }

  // Merge completed turns in one read after a burst. Keep the event reader
  // free to receive new text, requests or a desktop interruption meanwhile.
  private func scheduleHistoryRefresh() {
    reconciliation?.cancel()
    reconciliation = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
      guard let self, streaming, !denied else { return }
      guard let page = try? await API.history(device, chat.id), !Task.isCancelled, streaming,
        !denied
      else { return }
      var changed = false
      for settled in page.turns where settled.status != "inProgress" {
        guard let i = turns.lastIndex(where: { $0.id == settled.id }),
          turns[i].status != "inProgress", turns[i] != settled
        else { continue }
        turns[i] = settled
        changed = true
      }
      if changed {
        revision += 1
        persistSessionSnapshot()
      }
    }
  }
  private func disconnected() {
    streamCoalescer.reset()
    reconciliation?.cancel()
    reconciliation = nil
    readSyncTask?.cancel()
    readSyncTask = nil
    if streaming { streaming = false }
    usage = nil
    canCompact = false
    if !reviews.isEmpty { reviews = [] }
    if !awaiting.isEmpty { awaiting = [] }
  }
  private func handleStreamEvent(_ event: ChatEvent, serial: UUID) {
    guard serial == subscriptionID, !Task.isCancelled, isCurrentChecker?() == true else {
      return
    }
    receive(event)
    if event.kind == "snapshot" {
      streamRetry = 0
      if error != nil { error = nil }
      if !hasMarkedInitialRead && !chat.localDraft && !denied {
        hasMarkedInitialRead = true
        onMarkRead?()
      }
    }
    if let finished = event.turn, finished.status != "inProgress" {
      scheduleHistoryRefresh()
      scheduleTurnReadSync(serial: serial)
    }
  }
  func subscribe(while isCurrent: @escaping () -> Bool) async {
    guard isCurrent(), !Task.isCancelled else { return }
    let serial = UUID()
    subscriptionID = serial
    isCurrentChecker = isCurrent
    streamRetry = 0
    disconnected()
    defer {
      if serial == subscriptionID {
        isCurrentChecker = nil
        disconnected()
      }
    }

    // Warm from L2 disk cache off-main-thread while SSE establishes if L1 memory missed.
    if !chat.localDraft && turns.isEmpty {
      let devID = device.id
      let tid = chat.id
      Task { @MainActor [weak self] in
        guard let self, self.turns.isEmpty, !self.denied else { return }
        if let disk = await ModexSessionCache.shared.loadAsync(deviceID: devID, threadID: tid),
          self.turns.isEmpty, !self.denied, !self.streaming, serial == self.subscriptionID
        {
          self.hydrateFromCache(disk)
        }
      }
    }

    let weakBox = WeakConversationBox(self)
    while !Task.isCancelled && serial == subscriptionID && isCurrent() {
      do {
        try await API.events(device, chat.id) { event in
          await MainActor.run {
            weakBox.value?.handleStreamEvent(event, serial: serial)
          }
        }
      } catch let e as LinkFailure where e == .denied || e == .revoked {
        guard serial == subscriptionID else { return }
        self.error = e.localizedDescription
        denied = true
        isShowingCached = false
        steps = [:]
        settings = nil
        proposedMode = nil
        nextSpeed = nil
        canSwitchMode = false
        canReadWorkspace = false
        canReadDocuments = false
        canSearchFiles = false
        canReadChanges = false
        canFork = false
        turns = []
        cursor = ""
        earlier = nil
        usage = nil
        queue = nil
        selectedSkills = []
        draft = ""
        quotes = []
        photos = []
        ModexSessionCache.shared.clearThread(deviceID: device.id, threadID: chat.id)
        if e == .revoked {
          ModexSessionCache.shared.clear(deviceID: device.id)
          ModexMediaDiskCache.shared.clear(deviceID: device.id)
        }
        return
      } catch {
        if Task.isCancelled || serial != subscriptionID { return }
        self.error = "连接中断，正在恢复…"
      }
      guard serial == subscriptionID else { return }
      disconnected()
      streamRetry = min(streamRetry + 1, 5)
      try? await Task.sleep(for: .seconds(streamRetry))
    }
  }
  func submit(_ kind: String, expected: String) async {
    guard current == expected, live == (kind != "start") else {
      error = LinkFailure.changed.localizedDescription
      return
    }
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !denied, !busy, streaming,
      kind == "interrupt" || (!importing && (!photos.isEmpty || !text.isEmpty))
    else { return }
    if chat.localDraft {
      guard kind == "start", let onCreated else { return }
      busy = true
      error = nil
      defer { busy = false }
      let choice = model.isEmpty ? draftDefault : ModelChoice(model: model, effort: effort)
      let req = Mutation(
        kind: chat.project.isEmpty ? "standalone" : "create", text: text,
        model: choice?.model ?? "", effort: choice?.effort ?? "", project: chat.project,
        images: photos.map(\.data), speed: nextSpeed)
      nextSpeed = nil
      do {
        let receipt = try await API.mutate(device, req)
        guard !receipt.thread.isEmpty, !receipt.turn.isEmpty else { throw LinkFailure.unknown }
        onCreated(
          .init(
            id: receipt.thread, title: text.isEmpty ? "图片" : String(text.prefix(48)),
            project: chat.project, active: true, updated: Int(Date().timeIntervalSince1970),
            model: choice?.model))
      } catch { self.error = error.localizedDescription }
      return
    }
    let prev = current
    let msg = draft
    let sentQuotes = quotes
    let composed = kind == "interrupt" ? "" : composing(text)
    guard composed.utf8.count <= 64000 else {
      error = "内容过长，请缩短消息或移除部分引用。"
      return
    }
    let sentPhotoIDs = Set(photos.map(\.id))
    var mode: ModeChange?
    if kind == "start", let next = proposedMode {
      guard let from = settings?.mode, canSwitchMode, ["plan", "default"].contains(from) else {
        error = LinkFailure.changed.localizedDescription
        return
      }
      mode = ModeChange(from: from, to: next)
    }
    let request = Mutation(
      kind: kind, thread: chat.id, turn: prev, text: composed,
      model: kind == "start" ? model : "", effort: kind == "start" ? effort : "",
      skills: kind == "interrupt" ? [] : selectedSkills.map(\.id),
      images: kind == "interrupt" ? [] : photos.map(\.data), mode: mode,
      speed: kind == "start" ? nextSpeed : nil)
    if kind == "start" { nextSpeed = nil }
    busy = true
    error = nil
    defer { busy = false }
    do {
      let ok = try await API.mutate(device, request)
      guard ok.thread == chat.id, kind == "start" ? !ok.turn.isEmpty : ok.turn == prev else {
        throw LinkFailure.changed
      }
      if let mode {
        if let s = settings, s.mode == mode.from {
          updateSettings(
            ChatSettings(
              mode: mode.to, model: request.model.isEmpty ? s.model : request.model,
              effort: request.effort.isEmpty ? s.effort : request.effort, speed: s.speed))
        }
        proposedMode = nil
      }
      if kind != "interrupt" {
        quotes.removeAll { sentQuotes.contains($0) }
        photos.removeAll { sentPhotoIDs.contains($0.id) }
      }
      if kind != "interrupt" && draft == msg {
        draft = ""
        selectedSkills.removeAll { request.skills.contains($0.id) }
      }
      if kind == "start" && current == prev {
        turns.append(
          ChatTurn(
            id: ok.turn, status: "inProgress", startedAt: Int(Date().timeIntervalSince1970),
            items: []))
      }
    } catch { self.error = error.localizedDescription }
  }
}
