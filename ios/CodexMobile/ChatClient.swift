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
struct ChatEvent: Decodable {
  let kind: String
  let history: ChatPage?
  let turn: ChatTurn?
  let turnId: String?
  let item: ChatItem?
  let tokens, window: Int?
  let review: ReviewPrompt?
  let reviewID: String?
  let canReadChanges: Bool?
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
  let requestId = UUID().uuidString
}
struct Receipt: Decodable { let thread, turn: String }
struct Resource: Decodable, Identifiable {
  let id, name, detail: String
  let enabled: Bool
  let options: [String]?
  let preferred: String?
}
struct Quotas: Decodable {
  struct Limit: Decodable {
    let usedPercent, windowDurationMins, resetsAt: Int
    var remaining: Int { max(0, 100 - usedPercent) }
    var interval: String {
      if windowDurationMins >= 1440 { return "\(windowDurationMins/1440)d" }
      return "\(windowDurationMins/60)h"
    }
  }
  let primary, secondary: Limit?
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
    let (data, _) = try await call(device.host, path: path, token: device.token)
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
      device.host, path: "action", method: "POST", body: JSONEncoder().encode(request),
      token: device.token)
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
  @Published var error: String?
  @Published var streaming = false
  @Published var denied = false
  @Published var busy = false
  @Published var paging = false
  @Published var cursor = ""
  @Published var canReadChanges = false
  @Published var reviews: [ReviewPrompt] = []
  @Published var awaiting: Set<String> = []
  @Published var photos: [PhotoDraft] = []
  @Published var importing = false
  @Published var selectedSkills: [Resource] = []
  @Published var model = ""
  @Published var effort = ""
  @Published var usage: Int?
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
      cursor = page.cursor
    } catch { self.error = error.localizedDescription }
  }
  func apply(_ page: ChatPage) {
    if let first = page.turns.first, let offset = turns.firstIndex(where: { $0.id == first.id }),
      offset > 0
    {
      turns = Array(turns.prefix(offset)) + page.turns
    } else {
      turns = page.turns
      cursor = page.cursor
    }
    revision += 1
  }
  func receive(_ event: ChatEvent) {
    switch event.kind {
    case "snapshot":
      if let history = event.history {
        reviews = []
        awaiting = []
        canReadChanges = event.canReadChanges == true
        apply(history)
        streaming = true
        denied = false
        queueRevision += 1
        detailsRevision += 1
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
        reviews.removeAll { $0.turn == t.id }
      } else {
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
    case "item", "delta":
      guard let tid = event.turnId, let item = event.item else { return }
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
      if let used = event.tokens, let max = event.window, max > 0 {
        usage = min(100, 100 * used / max)
      }
    default: break
    }
  }
  func subscribe() async {
    defer {
      streaming = false
      reviews = []
      awaiting = []
    }
    var retry = 0
    while !Task.isCancelled {
      do {
        try await API.events(device, chat.id) { event in
          self.receive(event)
          if event.kind == "snapshot" {
            retry = 0
            self.error = nil
          }
          if let finished = event.turn, finished.status != "inProgress" {
            // Reconcile only this turn. Other desktop events stay queued on the stream.
            if let page = try? await API.history(device, chat.id),
              let settled = page.turns.first(where: {
                $0.id == finished.id && $0.status != "inProgress"
              }),
              let i = turns.lastIndex(where: { $0.id == finished.id })
            {
              turns[i] = settled
              revision += 1
            }
          }
        }
      } catch let e as LinkFailure where e == .denied || e == .revoked {
        self.error = e.localizedDescription
        denied = true
        canReadChanges = false
        turns = []
        cursor = ""
        usage = nil
        queue = nil
        selectedSkills = []
        photos = []
        return
      } catch {
        if Task.isCancelled { return }
        self.error = "连接中断，正在恢复…"
      }
      streaming = false
      reviews = []
      awaiting = []
      retry = min(retry + 1, 5)
      try? await Task.sleep(for: .seconds(retry))
    }
  }
  func submit(_ kind: String, expected: String) async {
    guard current == expected, live == (kind != "start") else {
      error = LinkFailure.changed.localizedDescription
      return
    }
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !busy, streaming,
      kind == "interrupt" || (!importing && (!photos.isEmpty || !text.isEmpty))
    else { return }
    let prev = current
    let msg = draft
    let sentPhotoIDs = Set(photos.map(\.id))
    let request = Mutation(
      kind: kind, thread: chat.id, turn: prev, text: kind == "interrupt" ? "" : text,
      model: kind == "start" ? model : "", effort: kind == "start" ? effort : "",
      skills: kind == "interrupt" ? [] : selectedSkills.map(\.id),
      images: kind == "interrupt" ? [] : photos.map(\.data))
    busy = true
    error = nil
    defer { busy = false }
    do {
      let ok = try await API.mutate(device, request)
      guard ok.thread == chat.id, kind == "start" || ok.turn == prev else {
        throw LinkFailure.changed
      }
      if kind != "interrupt" { photos.removeAll { sentPhotoIDs.contains($0.id) } }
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
