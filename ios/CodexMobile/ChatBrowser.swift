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
  let partialProjects: Bool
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
  @Published var pinning: Snapshot.Chat?
  @Published var organizing: Snapshot.Chat?
  @Published var name = ""
  private(set) var archived = false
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
  // Navigating back from a conversation starts the view task again. Keep
  // older rows and their cursor until the user refreshes or changes scope.
  func resume(_ q: ChatQuery, _ device: Device) async {
    let needsSearch = q.full && (q.archived || !q.term.isEmpty) && cursor == nil
    if query != q || key != "pinned-" + fingerprint(device.id) || needsSearch {
      await begin(q, device)
    }
  }
  func begin(_ q: ChatQuery, _ device: Device) async {
    generation += 1
    query = q
    archived = q.archived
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
    if !q.term.isEmpty {
      loading = true
      try? await Task.sleep(for: .milliseconds(320))
      guard query == q && !Task.isCancelled else { return }
      loading = false
    }
    guard !Task.isCancelled else { return }
    await fetch(device, q, cursor: "")
  }
  func fetch(_ device: Device, _ q: ChatQuery, cursor: String) async {
    guard query == q, q.full, !loading, self.cursor == nil || self.cursor == cursor else { return }
    loading = true
    let ticket = generation
    defer { if generation == ticket { loading = false } }
    do {
      let page = try await API.fetch(
        Page.self, device,
        API.path(
          "threads", ["archived": q.archived ? "1" : "0", "search": q.term, "cursor": cursor]))
      guard generation == ticket, !Task.isCancelled else { return }
      // The list is sorted by update time. A new turn may move a row between
      // pages while its next cursor is in flight.
      var known = Set(pages.map(\.id))
      pages += page.chats.filter { known.insert($0.id).inserted }
      self.cursor = page.cursor == cursor ? "" : page.cursor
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

// Anchor confirmations to the selected row, as in Multigravity. A new
// list snapshot can reorder or remove that row while the dialog is open.
struct ChatRowManagement: ViewModifier {
  let id: String
  @ObservedObject var browser: ChatBrowser
  let device: Device
  let refresh: () async -> Void
  private func presented(_ key: ReferenceWritableKeyPath<ChatBrowser, Snapshot.Chat?>) -> Binding<
    Bool
  > {
    Binding(
      get: { browser[keyPath: key]?.id == id },
      set: { visible in
        if !visible && browser[keyPath: key]?.id == id { browser[keyPath: key] = nil }
      })
  }
  func body(content: Content) -> some View {
    content.alert(
      "重命名对话",
      isPresented: presented(\.renaming),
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
      browser.pinning.map { browser.isPinned($0) ? "在此设备取消置顶？" : "在此设备置顶对话？" } ?? "",
      isPresented: presented(\.pinning),
      titleVisibility: .visible, presenting: browser.pinning
    ) { chat in
      Button(browser.isPinned(chat) ? "取消置顶" : "置顶") {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(.snappy) { browser.pin(chat) }
      }
      Button("取消", role: .cancel) {}
    } message: { chat in
      Text(chat.title)
    }
    .confirmationDialog(
      browser.archived ? "将此对话恢复到电脑和手机？" : "在电脑和手机上归档此对话？",
      isPresented: presented(\.organizing),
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
    .onDisappear {
      for key in [\ChatBrowser.renaming, \ChatBrowser.pinning, \ChatBrowser.organizing] {
        if browser[keyPath: key]?.id == id { browser[keyPath: key] = nil }
      }
    }
  }
}
