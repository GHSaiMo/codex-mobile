// Adapted from Multigravity's ConversationRowConfirmation, swipe circle badges,
// SwipeActionAdjuster, and MoveConversationToProjectSheet. See ../Multigravity-LICENSE.txt.
import CryptoKit
import ObjectiveC.runtime
import SwiftUI
import UIKit

/// Centers iOS List swipe action buttons in the 16pt-inset card's vacated area by shifting
/// leading actions +16pt and trailing actions -16pt (exact port of Multigravity's SwipeActionAdjuster).
enum ModexSwipeActionAdjuster {
  static let activateOnce: Void = {
    if let dynamicCls = NSClassFromString("_UISwipeActionDynamicButtonView") {
      swizzleLayoutSubviews(on: dynamicCls)
    } else if let actionBtnCls = NSClassFromString("UISwipeActionButton") {
      swizzleLayoutSubviews(on: actionBtnCls)
    }
  }()

  private static func swizzleLayoutSubviews(on targetClass: AnyClass) {
    let selector = #selector(UIView.layoutSubviews)
    guard let existingMethod = class_getInstanceMethod(targetClass, selector) else { return }
    let originalIMP = method_getImplementation(existingMethod)
    let typeEncoding = method_getTypeEncoding(existingMethod)

    typealias LayoutSubviewsIMP = @convention(c) (AnyObject, Selector) -> Void
    let originalFunc = unsafeBitCast(originalIMP, to: LayoutSubviewsIMP.self)

    let block: @convention(block) (UIView) -> Void = { view in
      originalFunc(view, selector)
      MainActor.assumeIsolated {
        guard view.isKind(of: targetClass) else { return }
        let offset = view.modex_computeSwipeButtonOffset()
        guard offset != 0 else { return }
        let targetTransform = CGAffineTransform(translationX: offset, y: 0)
        if view.transform != targetTransform {
          view.transform = targetTransform
        }
      }
    }
    let newIMP = imp_implementationWithBlock(block)

    if !class_addMethod(targetClass, selector, newIMP, typeEncoding) {
      method_setImplementation(existingMethod, newIMP)
    }
  }
}

private extension UIView {
  func modex_computeSwipeButtonOffset() -> CGFloat {
    var sawSwipeContainer = false
    var current: UIView? = self.superview
    while let v = current {
      // Layer 1: UIRectEdge.left (2) -> leading (+16), UIRectEdge.right (8) -> trailing (-16)
      if v.responds(to: NSSelectorFromString("cellEdge")) {
        sawSwipeContainer = true
        if let edge = v.value(forKey: "cellEdge") as? UInt {
          if edge == 2 {
            return 16
          } else if edge == 8 {
            return -16
          }
        }
      }

      // Layer 2: Pull view frame relative to its superview
      let className = String(describing: type(of: v))
      if className.contains("PullView") || className.contains("SwipeAction") {
        sawSwipeContainer = true
        if let parent = v.superview {
          let midX = v.frame.midX
          let parentMidX = parent.bounds.midX
          if parentMidX > 0 {
            return midX < parentMidX ? 16 : -16
          }
        }
      }

      current = v.superview
    }

    // Layer 3: Window fallback only when confirmed inside a swipe-action container
    if sawSwipeContainer, let window = self.window {
      let midX = self.convert(self.bounds, to: window).midX
      let winMidX = window.bounds.midX
      if winMidX > 0 {
        return midX < winMidX ? 16 : -16
      }
    }

    return 0
  }
}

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

enum ChatSwipeBadge {
  private static let slateGray = UIColor(red: 0.39, green: 0.45, blue: 0.55, alpha: 1.0)

  private static func makeCircle(fill: UIColor, symbol: String, pointSize: CGFloat = 15) -> UIImage {
    let size: CGFloat = 40
    let diameter: CGFloat = 38
    let format = UIGraphicsImageRendererFormat()
    format.opaque = false
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format)
    let img = renderer.image { ctx in
      let inset = (size - diameter) / 2
      fill.setFill()
      ctx.cgContext.fillEllipse(in: CGRect(x: inset, y: inset, width: diameter, height: diameter))
      let cfg = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
      if let base = UIImage(systemName: symbol, withConfiguration: cfg) {
        let tinted = base.withTintColor(.white, renderingMode: .alwaysOriginal)
        tinted.draw(at: CGPoint(x: (size - tinted.size.width) / 2, y: (size - tinted.size.height) / 2))
      }
    }
    return img.withRenderingMode(.alwaysOriginal)
  }

  static let trash: UIImage = makeCircle(fill: .systemRed, symbol: "trash", pointSize: 16)
  private static let pinActive: UIImage = makeCircle(fill: .systemGray, symbol: "pin.slash.fill")
  private static let pinInactive: UIImage = makeCircle(fill: .systemOrange, symbol: "pin.fill")
  private static let archiveActive: UIImage = makeCircle(fill: .systemIndigo, symbol: "tray.and.arrow.up.fill")
  private static let archiveInactive: UIImage = makeCircle(fill: slateGray, symbol: "archivebox.fill")

  static func pin(isPinned: Bool) -> UIImage { isPinned ? pinActive : pinInactive }
  static func archive(isArchived: Bool) -> UIImage { isArchived ? archiveActive : archiveInactive }
}

enum ChatRowConfirmation: Equatable {
  case pin(Snapshot.Chat, isPinned: Bool)
  case archive(Snapshot.Chat, isArchived: Bool)
  case delete(Snapshot.Chat, isArchived: Bool)

  var chat: Snapshot.Chat {
    switch self {
    case .pin(let c, _), .archive(let c, _), .delete(let c, _):
      return c
    }
  }

  var targetId: String { chat.id }

  var title: String {
    switch self {
    case .pin(_, let isPinned):
      return isPinned
        ? "确定取消置顶此会话吗？"
        : "确定置顶此会话吗？\n置顶后该会话将固定显示在会话列表顶部。"
    case .archive(_, let isArchived):
      return isArchived
        ? "确定取消归档此会话吗？"
        : "确定归档此会话吗？\n归档后该会话将移入「已归档」，随时可查看或恢复。"
    case .delete(_, let isArchived):
      return isArchived
        ? "确定永久删除此归档会话吗？\n此操作将永久删除会话记录且无法撤销。"
        : "确定删除此会话吗？\n此操作将永久删除会话记录且无法撤销。"
    }
  }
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
  @Published var movingProject: Snapshot.Chat?
  @Published var confirmation: ChatRowConfirmation?
  private(set) var archived = false
  @Published private var pins: Set<String> = []
  private var generation = 0
  private var query: ChatQuery?
  private var key: String = ""
  private var pendingConfirmTask: Task<Void, Never>?

  func isPinned(_ chat: Snapshot.Chat) -> Bool { pins.contains(fingerprint(chat.id)) }
  func fingerprint(_ value: String) -> String {
    Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
  }
  func pin(_ chat: Snapshot.Chat) {
    let id = fingerprint(chat.id)
    if pins.contains(id) { pins.remove(id) } else { pins.insert(id) }
    UserDefaults.standard.set(Array(pins), forKey: key)
  }
  func removePin(_ chat: Snapshot.Chat) {
    let id = fingerprint(chat.id)
    if pins.remove(id) != nil {
      UserDefaults.standard.set(Array(pins), forKey: key)
    }
  }
  func presentConfirmation(_ next: ChatRowConfirmation, delay: TimeInterval = 0) {
    pendingConfirmTask?.cancel()
    pendingConfirmTask = nil
    if delay <= 0 {
      confirmation = next
      return
    }
    pendingConfirmTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(Int(delay * 1000)))
      guard !Task.isCancelled else { return }
      self?.confirmation = next
    }
  }
  func dismissConfirmation(for id: String? = nil) {
    if let id, confirmation?.targetId != id { return }
    pendingConfirmTask?.cancel()
    pendingConfirmTask = nil
    confirmation = nil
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
      confirmation = nil
      movingProject = nil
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
    _ kind: String, chat: Snapshot.Chat, title: String = "", project: String = "",
    full: Bool? = nil, device: Device, refresh: () async -> Void
  ) async {
    let isFull = full ?? (query?.full == true)
    guard !busy, isFull else { return }
    busy = true
    defer { busy = false }
    do {
      let r = try await API.mutate(
        device, Mutation(kind: kind, thread: chat.id, text: title, project: project))
      guard r.thread == chat.id else { throw LinkFailure.unknown }
      if kind == "delete" {
        removePin(chat)
        pages.removeAll { $0.id == chat.id }
        ModexSessionCache.shared.clearThread(deviceID: device.id, threadID: chat.id)
      }
      UINotificationFeedbackGenerator().notificationOccurred(.success)
      await refresh()
      if let query { await begin(query, device) }
    } catch {
      UINotificationFeedbackGenerator().notificationOccurred(.error)
      self.error = error.localizedDescription
    }
  }

  func rename(
    chat: Snapshot.Chat, newTitle: String, full: Bool, device: Device,
    onBegin: (String) -> Void, onCommit: () -> Void, onRevert: (String) -> Void,
    refresh: () async -> Void
  ) async {
    let trimmed = newTitle
      .replacingOccurrences(of: "\r", with: " ")
      .replacingOccurrences(of: "\n", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != chat.title else { return }
    guard !busy, full else { return }
    busy = true
    defer { busy = false }

    let originalTitle = chat.title
    for idx in pages.indices where pages[idx].id == chat.id {
      pages[idx].title = trimmed
    }
    onBegin(trimmed)

    do {
      let r = try await API.mutate(
        device, Mutation(kind: "rename", thread: chat.id, text: trimmed))
      guard r.thread == chat.id else { throw LinkFailure.unknown }
      UINotificationFeedbackGenerator().notificationOccurred(.success)
      onCommit()
      await refresh()
      if let query, !query.term.isEmpty || query.archived {
        await begin(query, device)
      }
    } catch {
      for idx in pages.indices where pages[idx].id == chat.id {
        pages[idx].title = originalTitle
      }
      onRevert(originalTitle)
      UINotificationFeedbackGenerator().notificationOccurred(.error)
      self.error = error.localizedDescription
    }
  }
}

// Anchor confirmations to the selected row, as in Multigravity. A new
// list snapshot can reorder or remove that row while the dialog is open.
struct ChatRowManagement: ViewModifier {
  let id: String
  @ObservedObject var browser: ChatBrowser
  let device: Device
  let refresh: () async -> Void

  private var activeConfirmation: ChatRowConfirmation? {
    browser.confirmation?.targetId == id ? browser.confirmation : nil
  }

  func body(content: Content) -> some View {
    content
      .confirmationDialog(
        activeConfirmation?.title ?? "",
        isPresented: Binding(
          get: { activeConfirmation != nil },
          set: { isPresented in
            if !isPresented { browser.dismissConfirmation(for: id) }
          }
        ),
        titleVisibility: .visible,
        presenting: activeConfirmation
      ) { active in
        switch active {
        case .pin(let chat, let isPinned):
          Button(isPinned ? "取消置顶" : "置顶会话") {
            browser.dismissConfirmation(for: id)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            withAnimation(.snappy) { browser.pin(chat) }
          }
        case .archive(let chat, let isArchived):
          Button(isArchived ? "取消归档" : "归档会话") {
            browser.dismissConfirmation(for: id)
            let kind = isArchived ? "unarchive" : "archive"
            Task { await browser.organize(kind, chat: chat, device: device, refresh: refresh) }
          }
        case .delete(let chat, _):
          Button("删除", role: .destructive) {
            browser.dismissConfirmation(for: id)
            Task { await browser.organize("delete", chat: chat, device: device, refresh: refresh) }
          }
        }
        Button("取消", role: .cancel) {
          browser.dismissConfirmation(for: id)
        }
      }
      .onDisappear {
        browser.dismissConfirmation(for: id)
      }
  }
}

struct MoveChatToProjectSheet: View {
  @Environment(\.dismiss) private var dismiss
  let chat: Snapshot.Chat
  let projects: [Snapshot.Project]
  let onSelectProjectId: (String) -> Void

  private var selectableProjects: [Snapshot.Project] {
    projects.filter { !$0.id.isEmpty && $0.unavailable != true }
  }

  var body: some View {
    NavigationStack {
      List {
        if !chat.project.isEmpty {
          Section {
            Button {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              onSelectProjectId("")
              dismiss()
            } label: {
              HStack(spacing: 12) {
                Image(systemName: "bubble.left.and.bubble.right")
                  .foregroundStyle(.secondary)
                  .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                  Text("移出项目")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.primary)
                  Text("转为不关联项目的独立会话")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                }
                Spacer()
              }
            }
            .buttonStyle(.plain)
          }
        }

        Section {
          if selectableProjects.isEmpty {
            Text("暂无可移入的项目")
              .font(.system(size: 14))
              .foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, alignment: .center)
              .padding(.vertical, 16)
          } else {
            ForEach(selectableProjects) { project in
              let isCurrent = !chat.project.isEmpty && chat.project == project.id
              Button {
                guard !isCurrent else {
                  dismiss()
                  return
                }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onSelectProjectId(project.id)
                dismiss()
              } label: {
                HStack(spacing: 12) {
                  Image(systemName: "folder")
                    .foregroundStyle(isCurrent ? Color.indigo : Color.secondary)
                    .frame(width: 22)
                  Text(project.name)
                    .font(.system(size: 15, weight: isCurrent ? .semibold : .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                  Spacer(minLength: 8)
                  if isCurrent {
                    Image(systemName: "checkmark")
                      .font(.system(size: 13, weight: .semibold))
                      .foregroundStyle(.indigo)
                  }
                }
              }
              .buttonStyle(.plain)
            }
          }
        } header: {
          Text("选择目标项目")
        }
      }
      .listStyle(.insetGrouped)
      .navigationTitle("移至项目")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { dismiss() }
        }
      }
    }
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
    .modexPage()
  }
}
