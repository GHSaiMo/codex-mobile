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
struct ChatSettings: Decodable, Equatable {
  let mode, model, effort: String
  var speed: String?
  var permission: String?
}
struct ModeChange: Encodable { let from, to: String }
struct ChatEvent: Decodable {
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
  var permission: PermissionChange? = nil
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
@MainActor
final class Conversation: ObservableObject {
  @Published var turns: [ChatTurn] = []
  @Published var draft = ""
  var draftDefault: ModelChoice?
  var onCreated: ((Snapshot.Chat) -> Void)?
  @Published var quotes: [QuotedText] = []
  @Published var error: String?
  @Published var streaming = false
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
  @Published var permissionDraft = PermissionDraft.inherit
  @Published var nextSpeed: TurnSpeed?
  @Published var steps: [String: [PlanStep]] = [:]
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
    if settings?.permission != s?.permission { permissionDraft.invalidate() }
    if let s, s.mode == proposedMode { proposedMode = nil }
    if let s, !model.isEmpty, s.model == model, s.effort == effort {
      model = ""
      effort = ""
    }
    settings = s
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
  @Published var revision = 0
  let device: Device
  let chat: Snapshot.Chat
  var live: Bool { turns.last?.status == "inProgress" }
  var current: String { turns.last?.id ?? "" }
  init(_ device: Device, _ chat: Snapshot.Chat) {
    self.device = device
    self.chat = chat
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
    } catch { self.error = error.localizedDescription }
  }
  func apply(_ page: ChatPage) {
    if let first = page.turns.first, let offset = turns.firstIndex(where: { $0.id == first.id }),
      offset > 0
    {
      turns = Array(turns.prefix(offset)) + page.turns
    } else {
      if turns.first?.id != page.turns.first?.id || page.cursor.isEmpty { earlier = nil }
      turns = page.turns
      cursor = page.cursor
    }
    revision += 1
  }
  func receive(_ event: ChatEvent) {
    // A new turn may first appear in a delta, a completed turn or a snapshot.
    // Never carry an unsent permission choice over to that turn.
    let previous = current
    defer {
      if permissionDraft.change != nil && (current != previous || live) {
        permissionDraft.invalidate()
      }
    }
    switch event.kind {
    case "snapshot":
      if let history = event.history {
        if history.turns.last?.id != turns.last?.id || history.turns.last?.status == "inProgress" {
          nextSpeed = nil
        }
        reviews = []
        awaiting = []
        canCompact = event.canCompact == true
        canReadWorkspace = event.canReadWorkspace == true
        canReadDocuments = event.canReadDocuments == true
        canSearchFiles = event.canSearchFiles == true
        canReadChanges = event.canReadChanges == true
        canFork = event.canFork == true
        if event.isFork == true { BranchHints.record(device, chat.id) }
        canSwitchMode = event.canSwitchMode == true
        updateSettings(event.settings)
        steps = [:]
        apply(history)
        streaming = true
        denied = false
        queueRevision += 1
        detailsRevision += 1
      }
    case "settings":
      if let next = event.settings, settings?.model != next.model { usage = nil }
      updateSettings(event.settings)
    case "plan":
      if let id = event.turnId, id == current, let items = event.steps {
        steps[id] = items
        revision += 1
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
        turns[index].status = t.status
        for item in t.items {
          if let position = turns[index].items.firstIndex(where: { $0.id == item.id }) {
            turns[index].items[position] = item
          } else {
            turns[index].items.append(item)
          }
        }
      } else {
        turns.append(t)
      }
      revision += 1
    case "textStart", "item", "delta":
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
        if event.kind == "delta" {
          turns[turn].items[index].text += item.text
        } else {
          turns[turn].items[index] = item
        }
      } else {
        turns[turn].items.append(item)
      }
      revision += 1
    case "queue": queueRevision += 1
    case "goal": detailsRevision += 1
    case "usage":
      if event.turnId == nil || event.turnId == current {
        usage = ContextUsage(event)
      }
    default: break
    }
  }
  private var reconciliation: Task<Void, Never>?
  private var subscriptionID = UUID()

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
      if changed { revision += 1 }
    }
  }
  private func disconnected() {
    reconciliation?.cancel()
    reconciliation = nil
    streaming = false
    permissionDraft.invalidate()
    usage = nil
    canCompact = false
    reviews = []
    awaiting = []
  }
  func subscribe(while isCurrent: () -> Bool) async {
    guard isCurrent(), !Task.isCancelled else { return }
    let serial = UUID()
    subscriptionID = serial
    disconnected()
    defer { if serial == subscriptionID { disconnected() } }
    var retry = 0
    while !Task.isCancelled && serial == subscriptionID && isCurrent() {
      do {
        try await API.events(device, chat.id) { event in
          guard serial == subscriptionID, !Task.isCancelled, isCurrent() else { return }
          self.receive(event)
          if event.kind == "snapshot" {
            retry = 0
            self.error = nil
          }
          if let finished = event.turn, finished.status != "inProgress" {
            scheduleHistoryRefresh()
          }
        }
      } catch let e as LinkFailure where e == .denied || e == .revoked {
        guard serial == subscriptionID else { return }
        self.error = e.localizedDescription
        denied = true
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
        return
      } catch {
        if Task.isCancelled || serial != subscriptionID { return }
        self.error = "连接中断，正在恢复…"
      }
      guard serial == subscriptionID else { return }
      disconnected()
      retry = min(retry + 1, 5)
      try? await Task.sleep(for: .seconds(retry))
    }
  }
  func submit(_ kind: String, expected: String) async {
    guard kind == "interrupt" || permissionDraft != .expired,
      current == expected, live == (kind != "start")
    else {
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
        images: photos.map(\.data), speed: nextSpeed, permission: permissionDraft.change)
      permissionDraft = .inherit
      nextSpeed = nil
      do {
        let receipt = try await API.mutate(device, req)
        guard !receipt.thread.isEmpty, !receipt.turn.isEmpty else { throw LinkFailure.unknown }
        onCreated(
          .init(
            id: receipt.thread, title: text.isEmpty ? "图片" : String(text.prefix(48)),
            project: chat.project, active: true, updated: Int(Date().timeIntervalSince1970),
            model: choice?.model))
      } catch {
        if req.permission != nil { permissionDraft = .expired }
        self.error = error.localizedDescription
      }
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
      speed: kind == "start" ? nextSpeed : nil,
      permission: kind == "start" ? permissionDraft.change : nil)
    if kind == "start" {
      nextSpeed = nil
      permissionDraft = .inherit
    }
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
              effort: request.effort.isEmpty ? s.effort : request.effort, speed: s.speed,
              permission: s.permission))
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
    } catch {
      if request.permission != nil { permissionDraft = .expired }
      self.error = error.localizedDescription
    }
  }
}
