import CryptoKit
import Observation
import QuartzCore
import SwiftUI

enum ModexFontScale {
  static func multiplier(for key: String) -> CGFloat {
    switch key {
    case "compact": return 0.90
    case "comfortable": return 1.15
    case "large": return 1.30
    default: return 1.00
    }
  }
}

enum ModexDraftStore {
  private static let prefix = "modex.draft.v1."
  private static let indexKey = "modex.draft.v1.keys"
  private static let maxStoredDrafts = 60

  private static func storageKey(deviceID: String, threadID: String) -> String {
    let raw = deviceID + "|" + threadID
    let digest = SHA256.hash(data: Data(raw.utf8))
    let hex = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    return prefix + hex
  }

  static func load(deviceID: String, threadID: String) -> String {
    guard !deviceID.isEmpty, !threadID.isEmpty else { return "" }
    return UserDefaults.standard.string(forKey: storageKey(deviceID: deviceID, threadID: threadID))
      ?? ""
  }

  static func needsConfirmation(deviceID: String, threadID: String) -> Bool {
    UserDefaults.standard.bool(forKey: storageKey(deviceID: deviceID, threadID: threadID) + ".confirm")
  }

  // Never persist a permission preset or a reusable preview version.
  static func save(_ text: String, deviceID: String, threadID: String, confirm: Bool = false) {
    guard !deviceID.isEmpty, !threadID.isEmpty else { return }
    let key = storageKey(deviceID: deviceID, threadID: threadID)
    let defaults = UserDefaults.standard
    if confirm {
      defaults.set(true, forKey: key + ".confirm")
    } else {
      defaults.removeObject(forKey: key + ".confirm")
    }
    if !confirm && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      defaults.removeObject(forKey: key)
      var keys = defaults.stringArray(forKey: indexKey) ?? []
      if let idx = keys.firstIndex(of: key) {
        keys.remove(at: idx)
        defaults.set(keys, forKey: indexKey)
      }
      return
    }
    defaults.set(text, forKey: key)
    var keys = defaults.stringArray(forKey: indexKey) ?? []
    if let idx = keys.firstIndex(of: key) { keys.remove(at: idx) }
    keys.append(key)
    while keys.count > maxStoredDrafts {
      let oldest = keys.removeFirst()
      defaults.removeObject(forKey: oldest)
      defaults.removeObject(forKey: oldest + ".confirm")
    }
    defaults.set(keys, forKey: indexKey)
  }

  static func clear(deviceID: String, threadID: String) {
    save("", deviceID: deviceID, threadID: threadID)
  }
}

struct SendingPreview: Equatable {
  let id: String
  let text: String
  let thumbnails: [UIImage]
  let files: [AttachmentRules.ParsedFile]
  let kind: String
  var turnId: String?
  var confirming: Bool

  init(
    id: String,
    text: String,
    thumbnails: [UIImage],
    files: [AttachmentRules.ParsedFile] = [],
    kind: String,
    turnId: String? = nil,
    confirming: Bool = false
  ) {
    self.id = id
    self.text = text
    self.thumbnails = thumbnails
    self.files = files
    self.kind = kind
    self.turnId = turnId
    self.confirming = confirming
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.id == rhs.id && lhs.text == rhs.text && lhs.thumbnails.count == rhs.thumbnails.count
      && lhs.files == rhs.files
      && lhs.kind == rhs.kind && lhs.turnId == rhs.turnId && lhs.confirming == rhs.confirming
  }
}

struct ChatItem: Codable, Identifiable, Equatable {
  let id, role: String
  var text: String
  var status: String?
  var changes: Bool?
  var images: [ChatImageRef]?
  var toolKind: String?
  var toolDetail: String?
  var toolOutput: String?
  var toolExitCode: Int?
  var toolDurationMs: Int?
  var toolQuery: String?
  var outputDeferred: Bool?
  var unansweredQuestion: Bool?

  init(
    id: String,
    role: String,
    text: String,
    status: String? = nil,
    changes: Bool? = nil,
    images: [ChatImageRef]? = nil,
    toolKind: String? = nil,
    toolDetail: String? = nil,
    toolOutput: String? = nil,
    toolExitCode: Int? = nil,
    toolDurationMs: Int? = nil,
    toolQuery: String? = nil,
    outputDeferred: Bool? = nil,
    unansweredQuestion: Bool? = nil
  ) {
    self.id = id
    self.role = role
    self.text = text
    self.status = status
    self.changes = changes
    self.images = images
    self.toolKind = toolKind
    self.toolDetail = toolDetail
    self.toolOutput = toolOutput
    self.toolExitCode = toolExitCode
    self.toolDurationMs = toolDurationMs
    self.toolQuery = toolQuery
    self.outputDeferred = outputDeferred
    self.unansweredQuestion = unansweredQuestion
  }
}
struct ChatTurn: Codable, Identifiable, Equatable {
  let id: String
  var status: String
  let startedAt: Int
  var items: [ChatItem]
  var errorKind: String?
  var hasMoreItems: Bool?
  var itemsCursor: String?

  init(
    id: String,
    status: String,
    startedAt: Int,
    items: [ChatItem],
    errorKind: String? = nil,
    hasMoreItems: Bool? = nil,
    itemsCursor: String? = nil
  ) {
    self.id = id
    self.status = status
    self.startedAt = startedAt
    self.items = items
    self.errorKind = errorKind
    self.hasMoreItems = hasMoreItems
    self.itemsCursor = itemsCursor
  }
}
struct ChatPage: Decodable {
  let turns: [ChatTurn]
  let cursor: String
  let itemsRevision: String?
}
struct TurnItemsPage: Decodable {
  let turnId: String
  let items: [ChatItem]
  let cursor: String
  let hasMore: Bool
}
struct ChatSettings: Codable, Equatable {
  let mode, model, effort: String
  var speed: String?
  var permission: String?
}
struct ModeChange: Encodable { let from, to: String }
struct ChatEvent: Decodable, @unchecked Sendable {
  let threadId, suggestion: String?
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
  let title: String?
  let forkParentId: String?
  let itemsRevision: String?
  let unchanged: Bool?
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
  var attachments: [String] = []
  var reply: ReviewReply? = nil
  var mode: ModeChange? = nil
  var goal: GoalMutation? = nil
  var speed: TurnSpeed? = nil
  var permission: PermissionChange? = nil
  let requestId = UUID().uuidString
}
struct Receipt: Decodable {
  let thread, turn: String
  let needsLogin: Bool?
  let grantVersion: String?
  let outcome: String?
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
  static func history(
    _ device: Device, _ id: String, cursor: String = "", archived: Bool = false
  ) async throws -> ChatPage {
    var args = ["thread": id, "cursor": cursor]
    if archived { args["archived"] = "1" }
    return try await fetch(ChatPage.self, device, path("history", args))
  }
  static func turnItems(
    _ device: Device, thread: String, turn: String, cursor: String = "", before: String = "",
    limit: Int = 120
  ) async throws -> TurnItemsPage {
    var args = ["thread": thread, "turn": turn, "limit": String(limit)]
    if !cursor.isEmpty { args["cursor"] = cursor }
    if !before.isEmpty { args["before"] = before }
    return try await fetch(TurnItemsPage.self, device, path("items", args))
  }
  static func readItem(
    _ device: Device, thread: String, turn: String, item: String
  ) async throws -> ChatItem {
    try await fetch(ChatItem.self, device, path("item", ["thread": thread, "turn": turn, "item": item]))
  }
  static func library(_ device: Device, _ kind: String) async throws -> [Resource] {
    try await fetch([Resource].self, device, path("library", ["kind": kind]))
  }
  static func mutate(_ device: Device, _ request: Mutation) async throws -> Receipt {
    let lang =
      Bundle.main.preferredLocalizations.first ?? Locale.preferredLanguages.first ?? "zh-Hans"
    let (data, _) = try await call(
      device, path: "action", method: "POST", body: JSONEncoder().encode(request),
      extraHeaders: ["X-Modex-Lang": lang],
      grantVersion: device.grantVersion)
    guard let result = try? JSONDecoder().decode(Receipt.self, from: data) else {
      throw LinkFailure.unknown
    }
    return result
  }
}
/// Isolated high-frequency draft text model so typing and streaming voice dictation
/// only invalidate `ChatComposer` (never `ChatScreen`, `DraftConversationContent`,
/// or `ModelMenu` via `Conversation.objectWillChange`).
@Observable
@MainActor
final class DraftTextState {
  var text: String = ""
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
    var toolKind: String?
    var toolDetail: String?
    var toolOutput: String?
    var toolExitCode: Int?
    var toolDurationMs: Int?
    var toolQuery: String?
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
      if let tk = item.toolKind { pendingDeltas[idx].toolKind = tk }
      if let td = item.toolDetail { pendingDeltas[idx].toolDetail = td }
      if let to = item.toolOutput {
        pendingDeltas[idx].toolOutput = (pendingDeltas[idx].toolOutput ?? "") + to
      }
      if let te = item.toolExitCode { pendingDeltas[idx].toolExitCode = te }
      if let tm = item.toolDurationMs { pendingDeltas[idx].toolDurationMs = tm }
      if let tq = item.toolQuery { pendingDeltas[idx].toolQuery = tq }
    } else {
      pendingDeltaIndex[key] = pendingDeltas.count
      pendingDeltas.append(
        PendingDelta(
          turnId: turnId, itemId: item.id, role: item.role, text: item.text,
          status: item.status, changes: item.changes, images: item.images,
          toolKind: item.toolKind, toolDetail: item.toolDetail, toolOutput: item.toolOutput,
          toolExitCode: item.toolExitCode, toolDurationMs: item.toolDurationMs,
          toolQuery: item.toolQuery))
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
          changes: d.changes, images: d.images,
          toolKind: d.toolKind, toolDetail: d.toolDetail, toolOutput: d.toolOutput,
          toolExitCode: d.toolExitCode, toolDurationMs: d.toolDurationMs,
          toolQuery: d.toolQuery)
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
    set {
      if permissionDraft.change != nil,
        newValue.last?.id != current || newValue.last?.status == "inProgress"
      {
        permissionDraft.invalidate()
      }
      if let prediction = composerPrediction,
        newValue.last?.id != prediction.key.turnID || newValue.last?.status != "completed"
          || newValue.last?.errorKind != nil
      {
        composerPrediction = nil
      }
      transcript.turns = newValue
    }
  }
  var steps: [String: [PlanStep]] {
    get { transcript.steps }
    set { transcript.steps = newValue }
  }
  var revision: Int {
    get { transcript.revision }
    set { transcript.revision = newValue }
  }
  let draftState = DraftTextState()
  var draft: String {
    get { draftState.text }
    set {
      let oldValue = draftState.text
      draftState.text = newValue
      newChatDraft?.text = newValue
      guard newValue != oldValue, !chat.localDraft, !isArchived, editingQueueItem == nil else {
        return
      }
      scheduleDraftPersist()
    }
  }
  @Published var liveTitle: String
  @Published private(set) var composerPrediction: ComposerPrediction?

  private func receivePrediction(_ event: ChatEvent) {
    guard streaming, !isShowingCached, !denied, !isArchived, !chat.localDraft,
      let last = turns.last, last.status == "completed", last.errorKind == nil
    else { return }
    let next = ComposerPrediction.update(
      composerPrediction, latest: .init(deviceID: device.id, threadID: chat.id, turnID: last.id),
      threadID: event.threadId, turnID: event.turnId, suggestion: event.suggestion)
    guard next?.id != composerPrediction?.id else { return }
    composerPrediction = next
  }

  func dismissPrediction(_ prediction: ComposerPrediction) {
    guard composerPrediction?.id == prediction.id else { return }
    prediction.dismiss()
    composerPrediction = nil
  }

  @Published var forkParentId: String?
  @Published var requestedForkTurnID: String?
  @Published var sendingPreview: SendingPreview?
  @Published var editingQueueItem: QueueItem?
  var editingQueueExpectedTurn: String = ""
  @Published var liveTasks: [BackgroundTask] = []
  @Published var activeTaskCount = 0
  @Published var liveDiffCount = 0
  @Published var liveDiffAdded = 0
  @Published var liveDiffRemoved = 0
  @Published var archivedLoaded = false
  var draftDefault: ModelChoice?
  var onCreated: ((Snapshot.Chat) -> Void)?
  @Published var quotes: [QuotedText] = []
  @Published var error: String?
  @Published var streaming = false
  @Published var isShowingCached = false
  @Published var imageReloadEpoch = 0
  @Published var denied = false
  @Published var busy = false
  @Published var paging = false
  @Published var loadingTurnItems: Set<String> = []
  @Published var cursor = ""
  var itemsRevision: String?
  @Published var earlier: [OutlineRow]?
  @Published var canReadWorkspace = false
  @Published var canReadDocuments = false
  @Published var canSearchFiles = false
  @Published var canReadChanges = false
  @Published var reviews: [ReviewPrompt] = []
  @Published var awaiting: Set<String> = []
  @Published var photos: [PhotoDraft] = []
  @Published var files: [DraftFile] = []
  @Published var attachmentNotice: String? = nil
  @Published var importing = false
  private var fileUploadTasks: [String: Task<Void, Never>] = [:]
  var draftStorageKey: String {
    "\(device.id)_\(chat.localDraft ? "draft_\(chat.project)" : chat.id)"
  }
  var hasUploadingFiles: Bool {
    files.contains { $0.state == .pending || $0.state == .uploading }
  }
  var hasFailedFiles: Bool {
    files.contains { $0.state == .failed }
  }
  var uploadedAttachmentIDs: [String] {
    files.compactMap { $0.state == .done ? $0.attachmentId : nil }
  }
  @Published var selectedSkills: [Resource] = []
  @Published var settings: ChatSettings?
  @Published var canFork = false
  @Published var canSwitchMode = false
  @Published var proposedMode: String?
  @Published var permissionDraft = PermissionDraft.inherit {
    didSet {
      if permissionDraft != oldValue {
        newChatDraft?.needsConfirmation = permissionDraft != .inherit
        flushDraftNow()
        if !files.isEmpty { persistDraftFiles() }
      }
    }
  }
  @Published var nextSpeed: TurnSpeed?
  var effectiveMode: String { proposedMode ?? settings?.mode ?? "" }
  var modelLabel: String {
    if !model.isEmpty { return effort.isEmpty ? model : model + " · " + effort }
    if let s = settings, !s.model.isEmpty { return s.model }
    return chat.model.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "默认模型")
  }
  func changeMode() {
    guard canSwitchMode, streaming, !live, !busy, let current = settings?.mode,
      ["plan", "default"].contains(current)
    else { return }
    let next = effectiveMode == "plan" ? "default" : "plan"
    proposedMode = next == current ? nil : next
  }
  private func updateSettings(_ s: ChatSettings?) {
    if settings?.permission != s?.permission { permissionDraft.invalidate() }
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
  let isArchived: Bool
  var live: Bool { transcript.isLive }
  var current: String { transcript.currentTurnID }
  private let streamCoalescer = StreamEventCoalescer()
  private var draftPersistTask: Task<Void, Never>?
  private let newChatDraft: NewChatDrafts.Draft?

  init(
    _ device: Device, _ chat: Snapshot.Chat, isArchived: Bool = false,
    newChatDraft: NewChatDrafts.Draft? = nil
  ) {
    self.device = device
    self.chat = chat
    self.isArchived = isArchived
    self.newChatDraft = newChatDraft
    self.liveTitle = chat.title
    streamCoalescer.onApplyDeltas = { [weak self] batch in
      self?.applyCoalescedDeltas(batch)
    }
    if let newChatDraft {
      self.draftState.text = newChatDraft.text
      if newChatDraft.needsConfirmation {
        self._permissionDraft = Published(initialValue: .expired)
      }
    } else if !chat.localDraft && !isArchived {
      let savedDraft = ModexDraftStore.load(deviceID: device.id, threadID: chat.id)
      if !savedDraft.isEmpty {
        self.draftState.text = savedDraft
      }
      let restoredFiles = DraftFileStore.shared.loadMetadata(key: "\(device.id)_\(chat.id)")
      if (!savedDraft.isEmpty || !restoredFiles.isEmpty),
        restoredFiles.contains(where: { $0.needsPermissionConfirmation == true })
          || ModexDraftStore.needsConfirmation(deviceID: device.id, threadID: chat.id)
      {
        self._permissionDraft = Published(initialValue: .expired)
      }
      if !restoredFiles.isEmpty {
        self._files = Published(initialValue: restoredFiles)
      }
    }
    // Instant O(1) L1 memory hydration for zero-blank entry (mirroring Multigravity CacheManager).
    if !chat.localDraft && !isArchived,
      let cached = ModexSessionCache.shared.loadMemory(deviceID: device.id, threadID: chat.id),
      !cached.turns.isEmpty
    {
      hydrateFromCache(cached)
    }
    if !files.isEmpty {
      let pendingIDs = files.filter { $0.state == .pending || $0.state == .uploading }.map(\.id)
      if !pendingIDs.isEmpty {
        Task { @MainActor [weak self] in
          for fid in pendingIDs {
            self?.startFileUpload(for: fid)
          }
        }
      }
    }
  }

  deinit {
    for task in fileUploadTasks.values {
      task.cancel()
    }
    draftPersistTask?.cancel()
    reconciliation?.cancel()
    readSyncTask?.cancel()
  }

  func persistDraftFiles() {
    guard !chat.localDraft, !isArchived, !denied else { return }
    DraftFileStore.shared.saveMetadata(files, key: draftStorageKey, confirm: permissionDraft != .inherit)
  }

  func addFiles(
    from urls: [URL],
    onCopied: (([URL]) -> Void)? = nil,
    onFinished: (() -> Void)? = nil
  ) {
    guard !urls.isEmpty, !denied, !isArchived else {
      onFinished?()
      return
    }
    let key = draftStorageKey
    let isRelay = API.isRelayUploadActive(for: device)
    let prepared: [(url: URL, name: String, scoped: Bool)] = urls.map { url in
      let scoped = url.startAccessingSecurityScopedResource()
      return (url: url, name: url.lastPathComponent, scoped: scoped)
    }

    Task { @MainActor [weak self] in
      defer { onFinished?() }
      let copied: [(source: URL, name: String, stored: String, size: Int64)?] = await Task.detached(
        priority: .userInitiated
      ) {
        prepared.map { item in
          defer { if item.scoped { item.url.stopAccessingSecurityScopedResource() } }
          guard
            let res = DraftFileStore.shared.copyIntoDraft(
              from: item.url, displayName: item.name, key: key)
          else { return nil }
          return (source: item.url, name: item.name, stored: res.fileName, size: res.size)
        }
      }.value

      guard let self, !self.denied else { return }
      var firstError: String? = nil
      var addedIDs: [String] = []
      var copiedSources: [URL] = []

      for entry in copied {
        guard let entry else {
          if firstError == nil { firstError = String(localized: "无法读取所选文件") }
          continue
        }
        copiedSources.append(entry.source)
        if let reason = AttachmentRules.validate(
          name: entry.name, size: entry.size, existing: self.files, isRelay: isRelay)
        {
          let temp = DraftFile(name: entry.name, size: entry.size, fileName: entry.stored)
          DraftFileStore.shared.removeFile(temp, key: key)
          if firstError == nil { firstError = reason }
          continue
        }
        let draftFile = DraftFile(
          name: entry.name,
          size: entry.size,
          fileName: entry.stored,
          state: .pending,
          progress: 0
        )
        self.files.append(draftFile)
        addedIDs.append(draftFile.id)
      }

      if !copiedSources.isEmpty {
        onCopied?(copiedSources)
      }
      if let firstError {
        self.attachmentNotice = firstError
      } else if !addedIDs.isEmpty {
        self.attachmentNotice = nil
      }
      self.persistDraftFiles()
      for id in addedIDs {
        self.startFileUpload(for: id)
      }
    }
  }

  func removeFile(_ id: String) {
    fileUploadTasks[id]?.cancel()
    fileUploadTasks.removeValue(forKey: id)
    if let removed = files.first(where: { $0.id == id }) {
      DraftFileStore.shared.removeFile(removed, key: draftStorageKey)
    }
    files.removeAll { $0.id == id }
    if files.isEmpty { attachmentNotice = nil }
    persistDraftFiles()
  }

  func retryFile(_ id: String) {
    guard let idx = files.firstIndex(where: { $0.id == id }) else { return }
    files[idx].state = .pending
    files[idx].progress = 0
    files[idx].error = nil
    attachmentNotice = nil
    persistDraftFiles()
    startFileUpload(for: id)
  }

  func clearDraftFiles() {
    for task in fileUploadTasks.values { task.cancel() }
    fileUploadTasks.removeAll()
    files.removeAll()
    attachmentNotice = nil
    DraftFileStore.shared.clearDraft(key: draftStorageKey)
  }

  func adoptDraftFiles(from other: Conversation) {
    guard !other.files.isEmpty else { return }
    let oldKey = other.draftStorageKey
    let newKey = self.draftStorageKey
    var adopted: [DraftFile] = []
    var restartIDs: [String] = []
    for var file in other.files {
      other.fileUploadTasks[file.id]?.cancel()
      if file.isUploaded {
        adopted.append(file)
      } else {
        let oldURL = DraftFileStore.shared.localURL(for: file, key: oldKey)
        if let copied = DraftFileStore.shared.copyIntoDraft(
          from: oldURL, displayName: file.name, key: newKey)
        {
          file.fileName = copied.fileName
          file.size = copied.size
          file.state = .pending
          file.progress = 0
          file.error = nil
          adopted.append(file)
          restartIDs.append(file.id)
        }
      }
    }
    other.fileUploadTasks.removeAll()
    other.files.removeAll()
    self.files = adopted
    self.attachmentNotice = other.attachmentNotice
    for id in restartIDs {
      self.startFileUpload(for: id)
    }
  }

  private func startFileUpload(for fileID: String) {
    fileUploadTasks[fileID]?.cancel()
    guard let idx = files.firstIndex(where: { $0.id == fileID }) else { return }
    let file = files[idx]
    if file.isUploaded { return }
    let key = draftStorageKey
    let localURL = DraftFileStore.shared.localURL(for: file, key: key)
    guard FileManager.default.fileExists(atPath: localURL.path) else {
      files[idx].state = .failed
      files[idx].error = String(localized: "本地缓存文件已失效，请重新添加")
      persistDraftFiles()
      return
    }
    files[idx].state = .uploading
    files[idx].progress = 0.02
    files[idx].error = nil

    let dev = device
    let displayName = file.name
    let task = Task { @MainActor [weak self] in
      do {
        let uploaded = try await API.uploadAttachment(
          dev,
          fileURL: localURL,
          displayName: displayName,
          onProgress: { [weak self] fraction in
            Task { @MainActor [weak self] in
              guard let self,
                let i = self.files.firstIndex(where: { $0.id == fileID }),
                self.files[i].state == .uploading
              else { return }
              if fraction > self.files[i].progress {
                self.files[i].progress = fraction
              }
            }
          }
        )
        guard !Task.isCancelled, let self,
          let i = self.files.firstIndex(where: { $0.id == fileID })
        else { return }
        self.files[i].state = .done
        self.files[i].progress = 1.0
        self.files[i].attachmentId = uploaded.id
        self.files[i].line = uploaded.line
        self.files[i].estimatedTokens = uploaded.estimatedTokens
        self.files[i].mimeType = uploaded.mime
        self.files[i].sha256 = uploaded.sha256
        self.files[i].gatewayPath = uploaded.path
        self.files[i].kind = uploaded.kind
        self.files[i].error = nil
        DraftFileStore.shared.removeFile(self.files[i], key: key)
        self.fileUploadTasks.removeValue(forKey: fileID)
        self.persistDraftFiles()
      } catch {
        if Task.isCancelled { return }
        guard let self, let i = self.files.firstIndex(where: { $0.id == fileID }) else { return }
        self.files[i].state = .failed
        self.files[i].progress = 0
        self.files[i].error = error.localizedDescription
        self.attachmentNotice = error.localizedDescription
        self.fileUploadTasks.removeValue(forKey: fileID)
        self.persistDraftFiles()
      }
    }
    fileUploadTasks[fileID] = task
  }

  private func scheduleDraftPersist() {
    draftPersistTask?.cancel()
    let text = draft
    let confirm = permissionDraft != .inherit
    let devID = device.id
    let tid = chat.id
    draftPersistTask = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(250))
      guard !Task.isCancelled else { return }
      ModexDraftStore.save(text, deviceID: devID, threadID: tid, confirm: confirm)
    }
  }

  func flushDraftNow() {
    draftPersistTask?.cancel()
    draftPersistTask = nil
    guard !chat.localDraft, !isArchived, !denied, editingQueueItem == nil else { return }
    ModexDraftStore.save(draft, deviceID: device.id, threadID: chat.id, confirm: permissionDraft != .inherit)
  }

  func beginEditingQueueItem(_ item: QueueItem, expectedTurn: String) {
    guard !busy, streaming else { return }
    flushDraftNow()
    editingQueueItem = item
    editingQueueExpectedTurn = expectedTurn
    draft = item.text
  }

  func cancelEditingQueueItem() {
    editingQueueItem = nil
    editingQueueExpectedTurn = ""
    draft = ModexDraftStore.load(deviceID: device.id, threadID: chat.id)
  }

  func commitEditingQueueItem() async {
    guard let item = editingQueueItem else { return }
    let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    let expected = editingQueueExpectedTurn.isEmpty ? current : editingQueueExpectedTurn
    await changeQueue("editQueued", expected: expected, entry: item, text: draft)
    if error == nil {
      editingQueueItem = nil
      editingQueueExpectedTurn = ""
      draft = ModexDraftStore.load(deviceID: device.id, threadID: chat.id)
    }
  }

  func loadArchivedHistory() async {
    guard isArchived, !paging else { return }
    paging = true
    error = nil
    defer { paging = false }
    do {
      let page = try await API.history(device, chat.id, cursor: "", archived: true)
      guard !Task.isCancelled else { return }
      apply(page)
      archivedLoaded = true
    } catch {
      if !Task.isCancelled { self.error = error.localizedDescription }
    }
  }

  private var hubRefreshInFlight = false
  private var lastHubRefreshAt: CFTimeInterval = 0

  func refreshHubSummary(force: Bool = false) async {
    guard !chat.localDraft, !isArchived, streaming, !denied else { return }
    let now = CACurrentMediaTime()
    if hubRefreshInFlight { return }
    if !force && (now - lastHubRefreshAt) < 1.5 { return }
    hubRefreshInFlight = true
    defer {
      hubRefreshInFlight = false
      lastHubRefreshAt = CACurrentMediaTime()
    }
    do {
      let details = try await API.fetch(
        ChatDetails.self, device, API.path("details", ["thread": chat.id]))
      guard !Task.isCancelled, !denied else { return }
      let tasks = details.tasks ?? []
      liveTasks = tasks
      activeTaskCount = tasks.count
    } catch {
      // Best-effort hub telemetry
    }
    if canReadChanges {
      struct QuickChangePage: Decodable {
        struct Row: Decodable { let added, removed: Int }
        let items: [Row]
      }
      if let page = try? await API.fetch(
        QuickChangePage.self, device,
        API.path("changes", ["thread": chat.id, "scope": "conversation", "cursor": ""]))
      {
        guard !Task.isCancelled, !denied else { return }
        liveDiffCount = page.items.count
        liveDiffAdded = page.items.reduce(0) { $0 + $1.added }
        liveDiffRemoved = page.items.reduce(0) { $0 + $1.removed }
      }
    }
  }

  func revertTurn(_ turnId: String) async {
    guard !isArchived, !denied, !busy, streaming, !live else {
      error = LinkFailure.changed.localizedDescription
      return
    }
    busy = true
    error = nil
    defer { busy = false }
    do {
      let receipt = try await API.mutate(
        device, Mutation(kind: "revert", thread: chat.id, turn: turnId))
      guard receipt.thread == chat.id else { throw LinkFailure.unknown }
      if let idx = turns.firstIndex(where: { $0.id == turnId }) {
        turns = Array(turns.prefix(idx))
        revision += 1
        persistSessionSnapshot()
      }
      scheduleHistoryRefresh()
    } catch {
      self.error = error.localizedDescription
    }
  }

  private func hydrateFromCache(_ cached: CachedModexSession) {
    guard turns.isEmpty else { return }
    turns = cached.turns
    cursor = cached.cursor
    itemsRevision = cached.itemsRevision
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
    guard !chat.localDraft, !isArchived, !denied, !turns.isEmpty else { return }
    let snapshot = CachedModexSession(
      deviceID: device.id,
      threadID: chat.id,
      turns: turns,
      cursor: cursor,
      itemsRevision: itemsRevision,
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

  private func currentSyncParams() -> StreamSyncParams {
    let window = 200
    // Only reuse cached turns for incremental sync if they carry a windowed itemsRevision
    // and haven't bloated beyond 600 items in memory (old unwindowed 9MB caches cleanly
    // re-window to the newest 200 items on first open after upgrade).
    let totalItems = turns.reduce(0) { $0 + $1.items.count }
    // An earlier image view may have completed during a disconnect. A tail
    // sync from the last item would skip its newly available reference.
    guard let rev = itemsRevision, !rev.isEmpty, !turns.isEmpty, totalItems <= 600,
      let lastTurn = turns.last,
      lastTurn.status != "inProgress" || !lastTurn.items.contains(where: {
        $0.role == "activity"
          && ($0.text == "查看图像" || $0.text == "生成图像")
          && ($0.images ?? []).isEmpty
      })
    else {
      return StreamSyncParams(itemWindow: window, sinceRev: nil, anchorTurn: nil, anchorItem: nil)
    }
    let anchorItem = lastTurn.items.last(where: { !$0.id.hasSuffix("-error") })?.id
    return StreamSyncParams(
      itemWindow: window,
      // A turn can finish without a new item. Recheck its status and pending questions.
      sinceRev: lastTurn.status == "inProgress" ? nil : rev,
      anchorTurn: lastTurn.id,
      anchorItem: anchorItem
    )
  }

  func loadOlderItems(in turnID: String) async {
    guard !isArchived, !denied, !loadingTurnItems.contains(turnID),
      let idx = turns.firstIndex(where: { $0.id == turnID }),
      turns[idx].hasMoreItems == true
    else { return }
    loadingTurnItems.insert(turnID)
    defer { loadingTurnItems.remove(turnID) }
    let currentTurn = turns[idx]
    let storedCursor = currentTurn.itemsCursor ?? ""
    var beforeID = ""
    // If we have no opaque cursor yet:
    // - A summary-only earlier turn (<= 2 items, user+assistant) fetches its newest page (before="").
    // - A mid-turn window cut (multiple items) pages before its oldest non-leading-user item.
    if storedCursor.isEmpty {
      let nonUserItems = currentTurn.items.filter { $0.role != "user" && !$0.id.hasSuffix("-error") }
      if nonUserItems.count > 1, let firstNonUser = nonUserItems.first {
        beforeID = firstNonUser.id
      }
    }
    do {
      let page = try await API.turnItems(
        device, thread: chat.id, turn: turnID, cursor: storedCursor, before: beforeID, limit: 120)
      guard !denied, !Task.isCancelled,
        let targetIdx = turns.firstIndex(where: { $0.id == turnID })
      else { return }
      var copy = turns[targetIdx]
      let pageIDs = Set(page.items.map(\.id))
      if storedCursor.isEmpty && beforeID.isEmpty {
        // Hydrating a summary-only turn with its newest page of items.
        var merged: [ChatItem] = []
        if page.hasMore, let leadingUser = copy.items.first(where: { $0.role == "user" }),
          !pageIDs.contains(leadingUser.id)
        {
          merged.append(leadingUser)
        }
        merged.append(contentsOf: page.items)
        for existing in copy.items where existing.id.hasSuffix("-error") && !pageIDs.contains(existing.id) {
          merged.append(existing)
        }
        copy.items = merged
      } else {
        // Prepending older items ahead of the already-loaded tail, keeping any leading user prompt pinned first.
        var leadingUsers: [ChatItem] = []
        var tailStart = 0
        if let first = copy.items.first, first.role == "user", !pageIDs.contains(first.id) {
          leadingUsers.append(first)
          tailStart = 1
        }
        let existingTail = Array(copy.items[tailStart...])
        let existingIDs = Set(existingTail.map(\.id))
        let freshOlder = page.items.filter { !existingIDs.contains($0.id) }
        copy.items = leadingUsers + freshOlder + existingTail
      }
      copy.itemsCursor = page.cursor
      copy.hasMoreItems = page.hasMore
      turns[targetIdx] = copy
      revision += 1
      persistSessionSnapshot()
    } catch {
      if !Task.isCancelled { self.error = error.localizedDescription }
    }
  }

  func loadItemOutput(turnID: String, itemID: String) async -> String? {
    guard !isArchived, !denied else { return nil }
    do {
      let full = try await API.readItem(device, thread: chat.id, turn: turnID, item: itemID)
      guard !denied, !Task.isCancelled else { return nil }
      if let tIdx = turns.firstIndex(where: { $0.id == turnID }),
        let iIdx = turns[tIdx].items.firstIndex(where: { $0.id == itemID })
      {
        turns[tIdx].items[iIdx].toolOutput = full.toolOutput
        turns[tIdx].items[iIdx].outputDeferred = false
        if let d = full.toolDetail, !d.isEmpty {
          turns[tIdx].items[iIdx].toolDetail = d
        }
        revision += 1
        persistSessionSnapshot()
      }
      return full.toolOutput
    } catch {
      return nil
    }
  }

  func loadOlder() async {
    guard !cursor.isEmpty, !paging else { return }
    paging = true
    defer { paging = false }
    do {
      let page = try await API.history(device, chat.id, cursor: cursor, archived: isArchived)
      guard !denied, !Task.isCancelled else { return }
      let existing = Set(turns.map(\.id))
      turns.insert(contentsOf: page.turns.filter { !existing.contains($0.id) }, at: 0)
      if let earlier {
        let loaded = Set(page.turns.map(\.id))
        self.earlier = earlier.filter { !loaded.contains($0.id) }
      }
      cursor = page.cursor
      if cursor.isEmpty { earlier = nil }
      if !isArchived { persistSessionSnapshot() }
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
        if let s = item.status { updated[turnIdx].items[itemIdx].status = s }
        if let c = item.changes { updated[turnIdx].items[itemIdx].changes = c }
        if let imgs = item.images { updated[turnIdx].items[itemIdx].images = imgs }
        if let tk = item.toolKind { updated[turnIdx].items[itemIdx].toolKind = tk }
        if let td = item.toolDetail { updated[turnIdx].items[itemIdx].toolDetail = td }
        if let to = item.toolOutput {
          updated[turnIdx].items[itemIdx].toolOutput =
            (updated[turnIdx].items[itemIdx].toolOutput ?? "") + to
        }
        if let te = item.toolExitCode { updated[turnIdx].items[itemIdx].toolExitCode = te }
        if let tm = item.toolDurationMs { updated[turnIdx].items[itemIdx].toolDurationMs = tm }
        if let tq = item.toolQuery { updated[turnIdx].items[itemIdx].toolQuery = tq }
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

  private func applyEventCapabilities(_ event: ChatEvent) {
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
    if let parentId = event.forkParentId, !parentId.isEmpty, forkParentId != parentId {
      forkParentId = parentId
    }
    if let newTitle = event.title?.trimmingCharacters(in: .whitespacesAndNewlines),
      !newTitle.isEmpty, liveTitle != newTitle
    {
      liveTitle = newTitle
    }
    let nextSwitch = event.canSwitchMode == true
    if canSwitchMode != nextSwitch { canSwitchMode = nextSwitch }
    updateSettings(event.settings)
  }

  private static func mergingDeferredToolOutput(incoming: ChatItem, existing: ChatItem) -> ChatItem {
    var merged = incoming
    if merged.outputDeferred == true, let existingOut = existing.toolOutput, !existingOut.isEmpty {
      merged.toolOutput = existingOut
      merged.outputDeferred = false
    }
    return merged
  }

  func receive(_ event: ChatEvent) {
    if event.kind == "delta" {
      guard let tid = event.turnId, let item = event.item else { return }
      if tid != current && permissionDraft.change != nil { permissionDraft.invalidate() }
      streamCoalescer.enqueueDelta(turnId: tid, item: item)
      return
    }
    // Preserve exact event ordering before applying any non-delta event.
    streamCoalescer.flushImmediately()

    switch event.kind {
    case "composerPrediction":
      receivePrediction(event)
    case "sync":
      if let rev = event.itemsRevision, !rev.isEmpty {
        itemsRevision = rev
      }
      applyEventCapabilities(event)
      if event.unchanged != true, let delta = event.turn {
        if let idx = turns.firstIndex(where: { $0.id == delta.id }) {
          var copy = turns[idx]
          copy.status = delta.status
          if let ek = delta.errorKind { copy.errorKind = ek }
          for item in delta.items {
            if let pos = copy.items.firstIndex(where: { $0.id == item.id }) {
              copy.items[pos] = Self.mergingDeferredToolOutput(
                incoming: item, existing: copy.items[pos])
            } else {
              copy.items.append(item)
            }
          }
          if turns[idx] != copy {
            turns[idx] = copy
            revision += 1
          }
        } else {
          turns.append(delta)
          revision += 1
        }
        if let preview = sendingPreview,
          delta.items.contains(where: { $0.role == "user" })
            || (preview.turnId == delta.id && delta.status != "inProgress")
        {
          sendingPreview = nil
        }
        persistSessionSnapshot()
      }
      let wasNotStreaming = !streaming
      if !streaming { streaming = true }
      if isShowingCached { isShowingCached = false }
      if denied { denied = false }
      if wasNotStreaming { imageReloadEpoch += 1 }
      queueRevision += 1
      if wasNotStreaming || event.unchanged != true {
        detailsRevision += 1
      }
    case "snapshot":
      if let history = event.history {
        if let rev = event.itemsRevision ?? history.itemsRevision, !rev.isEmpty {
          itemsRevision = rev
        }
        if history.turns.last?.id != turns.last?.id || history.turns.last?.status == "inProgress" {
          nextSpeed = nil
        }
        applyEventCapabilities(event)
        if !steps.isEmpty { steps = [:] }
        apply(history)
        if let preview = sendingPreview,
          history.turns.last(where: { preview.turnId == nil || $0.id == preview.turnId })?.items
            .contains(where: { $0.role == "user" }) == true
        {
          sendingPreview = nil
        }
        let wasNotStreaming = !streaming
        if !streaming { streaming = true }
        if isShowingCached { isShowingCached = false }
        if denied { denied = false }
        if wasNotStreaming { imageReloadEpoch += 1 }
        queueRevision += 1
        detailsRevision += 1
      }
    case "changed":
      if let newTitle = event.title?.trimmingCharacters(in: .whitespacesAndNewlines),
        !newTitle.isEmpty, liveTitle != newTitle
      {
        liveTitle = newTitle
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
      let wasTurnInProgress =
        turns.first(where: { $0.id == t.id })?.status == "inProgress"
      if t.status != "inProgress" {
        detailsRevision += 1
        reviews.removeAll { $0.turn == t.id }
        if wasTurnInProgress { imageReloadEpoch += 1 }
      } else {
        nextSpeed = nil
        reviews.removeAll { $0.turn != t.id }
      }
      if let index = turns.firstIndex(where: { $0.id == t.id }) {
        // Notifications may contain only the final answer or the latest tool call.
        var copy = turns[index]
        copy.status = t.status
        if let ek = t.errorKind { copy.errorKind = ek }
        for item in t.items {
          if let position = copy.items.firstIndex(where: { $0.id == item.id }) {
            copy.items[position] = Self.mergingDeferredToolOutput(
              incoming: item, existing: copy.items[position])
          } else if !(copy.hasMoreItems == true && item.unansweredQuestion == true) {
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
      if let preview = sendingPreview,
        t.items.contains(where: { $0.role == "user" })
          || (preview.turnId == t.id && t.status != "inProgress")
      {
        sendingPreview = nil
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
        let merged = Self.mergingDeferredToolOutput(
          incoming: item, existing: turns[turn].items[index])
        if turns[turn].items[index] != merged {
          turns[turn].items[index] = merged
          revision += 1
        }
      } else {
        turns[turn].items.append(item)
        revision += 1
      }
      if item.role == "user" && sendingPreview != nil {
        sendingPreview = nil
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
  private var receivedStreamFrameInSession = false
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

  // Reconcile a single settled turn via lightweight /v1/items instead of pulling
  // 12 full turns (28+ MB on giant threads). Falls back to /v1/history for older gateways.
  private func scheduleHistoryRefresh(turnID: String? = nil) {
    reconciliation?.cancel()
    reconciliation = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
      guard let self, streaming, !denied else { return }
      if let tid = turnID, !tid.isEmpty,
        let page = try? await API.turnItems(device, thread: chat.id, turn: tid, limit: 200),
        !Task.isCancelled, streaming, !denied,
        let i = turns.lastIndex(where: { $0.id == tid }), turns[i].status != "inProgress"
      {
        var copy = turns[i]
        let pageIDs = Set(page.items.map(\.id))
        var merged = page.items
        if page.hasMore, let leadingUser = copy.items.first(where: { $0.role == "user" }),
          !pageIDs.contains(leadingUser.id)
        {
          merged.insert(leadingUser, at: 0)
        }
        for existing in copy.items where existing.id.hasSuffix("-error") && !pageIDs.contains(existing.id) {
          merged.append(existing)
        }
        copy.items = merged
        copy.hasMoreItems = page.hasMore
        copy.itemsCursor = page.cursor
        if turns[i] != copy {
          turns[i] = copy
          revision += 1
          persistSessionSnapshot()
        }
        return
      }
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
  private func prepareSeamlessRenewal() {
    composerPrediction = nil
    permissionDraft.invalidate()
    streamCoalescer.flushImmediately()
    reconciliation?.cancel()
    reconciliation = nil
    readSyncTask?.cancel()
    readSyncTask = nil
  }
  private func disconnected() {
    composerPrediction = nil
    permissionDraft.invalidate()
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
    if event.kind == "snapshot" || event.kind == "sync" {
      receivedStreamFrameInSession = true
      streamRetry = 0
      if error != nil { error = nil }
      if !hasMarkedInitialRead && !chat.localDraft && !denied {
        hasMarkedInitialRead = true
        onMarkRead?()
      }
    }
    if let finished = event.turn, finished.status != "inProgress" {
      scheduleHistoryRefresh(turnID: finished.id)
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

    // Warm from L2 disk cache off-main-thread before opening SSE if L1 memory missed
    // so cold launches render immediately AND send sinceRev/anchor for incremental sync.
    if !chat.localDraft && turns.isEmpty {
      if let disk = await ModexSessionCache.shared.loadAsync(deviceID: device.id, threadID: chat.id),
        self.turns.isEmpty, !self.denied, !self.streaming, serial == self.subscriptionID,
        isCurrent(), !Task.isCancelled
      {
        self.hydrateFromCache(disk)
      }
    }

    let weakBox = WeakConversationBox(self)
    var rapidCleanEOF = 0
    while !Task.isCancelled && serial == subscriptionID && isCurrent() {
      let syncParams = currentSyncParams()
      let streamOpenedAt = ProcessInfo.processInfo.systemUptime
      receivedStreamFrameInSession = false
      var cleanEOF = false
      do {
        try await API.events(device, chat.id, sync: syncParams) { event in
          await MainActor.run {
            weakBox.value?.handleStreamEvent(event, serial: serial)
          }
        }
        cleanEOF = true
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
        itemsRevision = nil
        earlier = nil
        usage = nil
        queue = nil
        selectedSkills = []
        draft = ""
        ModexDraftStore.clear(deviceID: device.id, threadID: chat.id)
        quotes = []
        photos = []
        clearDraftFiles()
        sendingPreview = nil
        ModexSessionCache.shared.clearThread(deviceID: device.id, threadID: chat.id)
        if e == .revoked {
          ModexSessionCache.shared.clear(deviceID: device.id)
          ModexMediaDiskCache.shared.clear(deviceID: device.id)
        }
        return
      } catch {
        if Task.isCancelled || serial != subscriptionID { return }
        self.error = String(localized: "连接中断，正在恢复…")
      }
      guard serial == subscriptionID else { return }
      if cleanEOF && receivedStreamFrameInSession {
        // Server 12-min renewal boundary: keep UI connected without flickering while
        // still invalidating permission drafts and flushing deltas before incremental sync.
        prepareSeamlessRenewal()
        let openDuration = ProcessInfo.processInfo.systemUptime - streamOpenedAt
        rapidCleanEOF = openDuration >= 5.0 ? 0 : min(rapidCleanEOF + 1, 5)
        streamRetry = 0
        try? await Task.sleep(for: rapidCleanEOF == 0 ? .milliseconds(150) : .seconds(rapidCleanEOF))
      } else {
        disconnected()
        rapidCleanEOF = 0
        streamRetry = min(streamRetry + 1, 5)
        try? await Task.sleep(for: .seconds(streamRetry))
      }
    }
  }
  func submit(_ kind: String, expected: String) async {
    guard kind == "interrupt" || permissionDraft == .inherit || (kind == "start" && permissionDraft.change != nil),
      current == expected, live == (kind != "start")
    else {
      error = LinkFailure.changed.localizedDescription
      return
    }
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !denied, !busy, streaming,
      kind == "interrupt" || (!importing && (!photos.isEmpty || !files.isEmpty || !text.isEmpty))
    else { return }
    if kind != "interrupt" {
      if hasUploadingFiles {
        error = String(localized: "附件正在上传，请稍候再发送。")
        return
      }
      if hasFailedFiles {
        error = String(localized: "有附件上传失败，请点按重试或移除后再发送。")
        return
      }
    }
    let sentFiles = kind == "interrupt" ? [] : files
    let sentFileIDs = Set(sentFiles.map(\.id))
    let attachmentIDs = sentFiles.compactMap { $0.state == .done ? $0.attachmentId : nil }
    let msg = draft
    if chat.localDraft {
      guard kind == "start", let onCreated else { return }
      busy = true
      error = nil
      defer { busy = false }
      let choice = model.isEmpty ? draftDefault : ModelChoice(model: model, effort: effort)
      let req = Mutation(
        kind: chat.project.isEmpty ? "standalone" : "create", text: text,
        model: choice?.model ?? "", effort: choice?.effort ?? "", project: chat.project,
        images: photos.map(\.data), attachments: attachmentIDs, speed: nextSpeed,
        permission: permissionDraft.change)
      nextSpeed = nil
      do {
        let receipt = try await API.mutate(device, req)
        guard !receipt.thread.isEmpty, !receipt.turn.isEmpty else { throw LinkFailure.unknown }
        ModexNotificationManager.shared.recordStart(
          device: device, threadID: receipt.thread, turnID: receipt.turn)
        permissionDraft = .inherit
        if draft == msg { draft = "" }
        files.removeAll { sentFileIDs.contains($0.id) }
        DraftFileStore.shared.clearDraft(key: draftStorageKey)
        let fallbackTitle = sentFiles.first?.name ?? String(localized: "图片")
        onCreated(
          .init(
            id: receipt.thread,
            title: text.isEmpty ? fallbackTitle : String(text.prefix(48)),
            project: chat.project, active: true, updated: Int(Date().timeIntervalSince1970),
            model: choice?.model))
      } catch {
        if req.permission != nil { permissionDraft = .expired }
        self.error = error.localizedDescription
      }
      return
    }
    let prev = current
    let sentQuotes = quotes
    let composed = kind == "interrupt" ? "" : composing(text)
    guard composed.utf8.count <= 64000 else {
      error = String(localized: "内容过长，请缩短消息或移除部分引用。")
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
      images: kind == "interrupt" ? [] : photos.map(\.data),
      attachments: kind == "interrupt" ? [] : attachmentIDs,
      mode: mode,
      speed: kind == "start" ? nextSpeed : nil,
      permission: kind == "start" ? permissionDraft.change : nil)
    if kind == "start" { nextSpeed = nil }
    busy = true
    error = nil
    let previewID = UUID().uuidString
    if kind != "interrupt" {
      let previewFiles: [AttachmentRules.ParsedFile] = sentFiles.map { f in
        let ext = (f.name as NSString).pathExtension.lowercased()
        return AttachmentRules.ParsedFile(
          path: f.gatewayPath ?? f.name,
          attachmentId: f.attachmentId,
          name: f.name,
          ext: ext,
          sizeLabel: AttachmentRules.formatFileSize(f.size)
        )
      }
      sendingPreview = SendingPreview(
        id: previewID,
        text: composed,
        thumbnails: photos.map(\.thumbnail),
        files: previewFiles,
        kind: kind,
        turnId: nil,
        confirming: false
      )
    }
    defer { busy = false }
    do {
      let ok = try await API.mutate(device, request)
      guard ok.thread == chat.id, kind == "start" ? !ok.turn.isEmpty : ok.turn == prev else {
        throw LinkFailure.changed
      }
      if kind == "start" {
        ModexNotificationManager.shared.recordStart(device: device, threadID: ok.thread, turnID: ok.turn)
      }
      if request.permission != nil { permissionDraft = .inherit }
      if let mode {
        if let s = settings, s.mode == mode.from {
          updateSettings(
            ChatSettings(
              mode: mode.to, model: request.model.isEmpty ? s.model : request.model,
              effort: request.effort.isEmpty ? s.effort : request.effort, speed: s.speed,
              permission: s.permission))
        }
        proposedMode = nil
      }
      if kind != "interrupt" {
        quotes.removeAll { sentQuotes.contains($0) }
        photos.removeAll { sentPhotoIDs.contains($0.id) }
        files.removeAll { sentFileIDs.contains($0.id) }
        if !sentFileIDs.isEmpty {
          attachmentNotice = nil
          persistDraftFiles()
        }
      }
      if kind != "interrupt" && draft == msg {
        draft = ""
        ModexDraftStore.clear(deviceID: device.id, threadID: chat.id)
        selectedSkills.removeAll { request.skills.contains($0.id) }
      }
      if kind == "start" && current == prev {
        turns.append(
          ChatTurn(
            id: ok.turn, status: "inProgress", startedAt: Int(Date().timeIntervalSince1970),
            items: []))
      }
      if kind != "interrupt", var preview = sendingPreview, preview.id == previewID {
        let alreadyHasUser =
          turns.last(where: { $0.id == ok.turn })?.items.contains(where: { $0.role == "user" })
          == true
        if alreadyHasUser {
          sendingPreview = nil
        } else {
          preview.turnId = ok.turn
          preview.confirming = true
          sendingPreview = preview
          Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if self?.sendingPreview?.id == previewID {
              self?.sendingPreview = nil
            }
          }
        }
      }
    } catch {
      if request.permission != nil { permissionDraft = .expired }
      if sendingPreview?.id == previewID { sendingPreview = nil }
      self.error = error.localizedDescription
    }
  }
}
