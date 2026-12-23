import CryptoKit
import SwiftUI

// This App Server can omit fork origins from thread/list. Remember a
// bounded set of branch fingerprints learned on open, without storing titles.
enum BranchHints {
  private static func key(_ device: Device) -> String {
    "branches-" + digest(device.id)
  }
  static func digest(_ text: String) -> String {
    Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString()
  }
  static func list(_ device: Device) -> Set<String> {
    Set(UserDefaults.standard.stringArray(forKey: key(device)) ?? [])
  }
  static func record(_ device: Device, _ id: String) {
    let k = key(device)
    let value = digest(id)
    let previous = UserDefaults.standard.stringArray(forKey: k) ?? []
    if previous.first == value { return }
    UserDefaults.standard.set([value] + previous.filter { $0 != value }.prefix(255), forKey: k)
  }
  static func clear(_ device: Device) { UserDefaults.standard.removeObject(forKey: key(device)) }
}

struct ChatQuery: Equatable {
  let term: String
  let archived: Bool
  let full: Bool
}

@MainActor
final class ChatBrowser: ObservableObject {
  struct Page: Decodable {
    let chats: [Snapshot.Chat]
    let cursor: String
  }
  @Published var pages: [Snapshot.Chat] = []
  @Published var cursor: String?
  @Published var loading = false
  @Published var busy = false
  @Published var error: String?
  @Published var renaming: Snapshot.Chat?
  @Published var organizing: Snapshot.Chat?
  @Published var name = ""
  @Published var archived = false
  @Published private var pins: Set<String> = []
  private var generation = 0
  private var query: ChatQuery?
  private var key: String = ""
  func isPinned(_ chat: Snapshot.Chat) -> Bool { pins.contains(fingerprint(chat.id)) }
  func fingerprint(_ value: String) -> String {
    Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
  }
  func pin(_ chat: Snapshot.Chat) {
    let id = fingerprint(chat.id)
    if pins.contains(id) { pins.remove(id) } else { pins.insert(id) }
    UserDefaults.standard.set(Array(pins), forKey: key)
  }
  func begin(_ q: ChatQuery, _ device: Device) async {
    generation += 1
    query = q
    key = "pinned-" + fingerprint(device.id)
    pins = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    pages = []
    cursor = nil
    error = nil
    loading = false
    guard q.full else {
      archived = false
      organizing = nil
      renaming = nil
      return
    }
    guard !q.term.isEmpty || q.archived else { return }
    if !q.term.isEmpty { try? await Task.sleep(for: .milliseconds(320)) }
    guard !Task.isCancelled else { return }
    await fetch(device, q, cursor: "")
  }
  func fetch(_ device: Device, _ q: ChatQuery, cursor: String) async {
    guard query == q, q.full, !loading else { return }
    loading = true
    let ticket = generation
    defer { if generation == ticket { loading = false } }
    do {
      let page = try await API.fetch(
        Page.self, device,
        API.path(
          "threads", ["archived": q.archived ? "1" : "0", "search": q.term, "cursor": cursor]))
      guard generation == ticket, !Task.isCancelled else { return }
      pages += page.chats
      self.cursor = page.cursor
      error = nil
    } catch {
      if generation == ticket && !Task.isCancelled { self.error = error.localizedDescription }
    }
  }
  func organize(
    _ kind: String, chat: Snapshot.Chat, title: String = "", device: Device,
    refresh: () async -> Void
  ) async {
    guard !busy, query?.full == true else { return }
    busy = true
    defer { busy = false }
    do {
      let r = try await API.mutate(device, Mutation(kind: kind, thread: chat.id, text: title))
      guard r.thread == chat.id else { throw LinkFailure.unknown }
      await refresh()
      if let query { await begin(query, device) }
    } catch { self.error = error.localizedDescription }
  }
}

struct ChatManagement: ViewModifier {
  @ObservedObject var browser: ChatBrowser
  let device: Device
  let refresh: () async -> Void
  func body(content: Content) -> some View {
    content.alert(
      "重命名对话",
      isPresented: Binding(
        get: { browser.renaming != nil }, set: { if !$0 { browser.renaming = nil } }),
      presenting: browser.renaming
    ) { chat in
      TextField("标题", text: $browser.name)
      Button("取消", role: .cancel) {}
      Button("保存") {
        let name = browser.name
        Task {
          await browser.organize(
            "rename", chat: chat, title: name, device: device, refresh: refresh)
        }
      }.disabled(browser.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    .confirmationDialog(
      browser.archived ? "将此对话恢复到电脑和手机？" : "在电脑和手机上归档此对话？",
      isPresented: Binding(
        get: { browser.organizing != nil }, set: { if !$0 { browser.organizing = nil } }),
      titleVisibility: .visible, presenting: browser.organizing
    ) { chat in
      Button(browser.archived ? "取消归档" : "归档对话") {
        let kind = browser.archived ? "unarchive" : "archive"
        Task { await browser.organize(kind, chat: chat, device: device, refresh: refresh) }
      }
      Button("取消", role: .cancel) {}
    } message: { chat in
      Text(chat.title)
    }
  }
}
