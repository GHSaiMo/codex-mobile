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
        let targetTransform = offset == 0 ? .identity : CGAffineTransform(translationX: offset, y: 0)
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
  /// Returns ±16pt ONLY for edge-to-edge `.plain` lists (like HomeView's 16pt-inset card rows).
  /// Skips `.insetGrouped` / `.grouped` lists (e.g. ArchiveSheet, Settings, MoveChatToProjectSheet)
  /// where UIKit already insets sections/cells and renders native grouped swipe pills.
  func modex_computeSwipeButtonOffset() -> CGFloat {
    // Native titled swipe action pills (e.g., insetGrouped ArchiveSheet) should never be shifted.
    if let button = self as? UIButton {
      if let title = button.title(for: .normal), !title.isEmpty { return 0 }
      if let cfgTitle = button.configuration?.title, !cfgTitle.isEmpty { return 0 }
    }

    var sawSwipeContainer = false
    var resolvedOffset: CGFloat?
    var pullView: UIView?
    var scrollContainer: UIScrollView?
    var current: UIView? = self.superview

    while let v = current {
      // Never shift swipe actions inside grouped / insetGrouped UITableView.
      if let tableView = v as? UITableView {
        if tableView.style != .plain {
          return 0
        }
        scrollContainer = scrollContainer ?? tableView
      }

      // Inspect UICollectionView (SwiftUI List backing store on iOS 16–27).
      if let collectionView = v as? UICollectionView {
        scrollContainer = scrollContainer ?? collectionView
        // In .insetGrouped lists, visible cells are inset from the collectionView's edges
        // (minX >= 8pt or width <= bounds.width - 16pt). In .plain lists (HomeView), cells
        // span the full width of the collectionView while card insets live inside the cell.
        let collectionWidth = collectionView.bounds.width
        if collectionWidth > 100 {
          if let sampleCell = collectionView.visibleCells.first(where: { $0.bounds.width > 40 }) {
            let leftInset = sampleCell.frame.minX
            let totalInset = collectionWidth - sampleCell.frame.width
            if leftInset >= 8 || totalInset >= 16 {
              return 0
            }
          }
          if collectionView.layoutMargins.left >= 16 && collectionView.backgroundColor != .clear {
            // Secondary guard when cells haven't settled yet on grouped system background.
            let layoutName = String(describing: type(of: collectionView.collectionViewLayout))
            if layoutName.contains("InsetGrouped") || layoutName.contains("Grouped") {
              return 0
            }
          }
        }
      }

      // Layer 1: UIRectEdge.left (2) -> leading (+16), UIRectEdge.right (8) -> trailing (-16)
      if v.responds(to: NSSelectorFromString("cellEdge")) {
        sawSwipeContainer = true
        pullView = pullView ?? v
        if resolvedOffset == nil, let edge = v.value(forKey: "cellEdge") as? UInt {
          if edge == 2 {
            resolvedOffset = 16
          } else if edge == 8 {
            resolvedOffset = -16
          }
        }
      }

      // Layer 2: Pull view frame relative to its superview
      let className = String(describing: type(of: v))
      if className.contains("PullView") || className.contains("SwipeAction") {
        sawSwipeContainer = true
        pullView = pullView ?? v
        if resolvedOffset == nil, let parent = v.superview {
          let midX = v.frame.midX
          let parentMidX = parent.bounds.midX
          if parentMidX > 0 {
            resolvedOffset = midX < parentMidX ? 16 : -16
          }
        }
      }

      current = v.superview
    }

    // Extra geometric guard: if the swipe pull container itself is already inset from the
    // scroll view's left/right edge (typical of iOS .insetGrouped lists), do not shift it.
    if let pullView, let scrollContainer, scrollContainer.bounds.width > 100 {
      let frameInScroll = pullView.convert(pullView.bounds, to: scrollContainer)
      if let offset = resolvedOffset {
        if offset > 0 && frameInScroll.minX >= 8 {
          return 0
        }
        if offset < 0 && (scrollContainer.bounds.width - frameInScroll.maxX) >= 8 {
          return 0
        }
      }
    }

    if let resolvedOffset {
      return resolvedOffset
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
  var sortOrder: String = "updated"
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
        ? String(localized: "确定取消置顶此会话吗？")
        : String(localized: "确定置顶此会话吗？\n置顶后该会话将固定显示在会话列表顶部。")
    case .archive(_, let isArchived):
      return isArchived
        ? String(localized: "确定取消归档此会话吗？")
        : String(localized: "确定归档此会话吗？\n归档后该会话将移入「已归档」，随时可查看或恢复。")
    case .delete(_, let isArchived):
      return isArchived
        ? String(localized: "确定永久删除此归档会话吗？\n此操作将永久删除会话记录且无法撤销。")
        : String(localized: "确定删除此会话吗？\n此操作将永久删除会话记录且无法撤销。")
    }
  }
}

@MainActor
final class ChatBrowser: ObservableObject {
  static let pinnedSectionID = "01984de2-8f74-7c91-a3b2-5c5e937cf318"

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
  @Published private var optimisticPins: [String: Bool] = [:]
  @Published private var optimisticSections: [String: String] = [:]
  private var serverSectionsEnabled = false
  private var generation = 0
  private var query: ChatQuery?
  private var key: String = ""
  private var pendingConfirmTask: Task<Void, Never>?

  func syncServerCapabilities(sectionsAvailable: Bool) {
    serverSectionsEnabled = sectionsAvailable
  }

  func isPinned(_ chat: Snapshot.Chat, serverBacked: Bool? = nil) -> Bool {
    if serverBacked ?? serverSectionsEnabled {
      if let override = optimisticPins[chat.id] {
        return override
      }
      return chat.pinned == true || chat.sectionId == Self.pinnedSectionID
    }
    return pins.contains(fingerprint(chat.id))
  }

  func effectiveSectionID(for chat: Snapshot.Chat) -> String? {
    if let override = optimisticSections[chat.id] {
      return override.isEmpty ? nil : override
    }
    return chat.sectionId
  }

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
    optimisticPins.removeValue(forKey: chat.id)
    optimisticSections.removeValue(forKey: chat.id)
  }

  func togglePin(
    _ chat: Snapshot.Chat,
    full: Bool,
    serverBacked: Bool,
    device: Device,
    refresh: () async -> Void
  ) async {
    guard serverBacked && full else {
      withAnimation(.snappy) { pin(chat) }
      return
    }
    guard !busy else { return }
    busy = true
    defer { busy = false }

    let currentlyPinned = isPinned(chat, serverBacked: true)
    let nextPinned = !currentlyPinned
    let previousOptimisticPin = optimisticPins[chat.id]
    let previousOptimisticSection = optimisticSections[chat.id]
    let pageSnapshot: [(Int, Bool?, String?)] = pages.enumerated().compactMap { idx, row in
      row.id == chat.id ? (idx, row.pinned, row.sectionId) : nil
    }

    withAnimation(.snappy) {
      optimisticPins[chat.id] = nextPinned
      optimisticSections[chat.id] = nextPinned ? Self.pinnedSectionID : ""
      for (idx, _, _) in pageSnapshot where pages.indices.contains(idx) && pages[idx].id == chat.id {
        pages[idx].pinned = nextPinned
        pages[idx].sectionId = nextPinned ? Self.pinnedSectionID : nil
      }
    }

    do {
      let kind = nextPinned ? "pinThread" : "unpinThread"
      let r = try await API.mutate(device, Mutation(kind: kind, thread: chat.id))
      guard r.thread.isEmpty || r.thread == chat.id else { throw LinkFailure.unknown }
      UINotificationFeedbackGenerator().notificationOccurred(.success)
      await refresh()
      optimisticPins.removeValue(forKey: chat.id)
      optimisticSections.removeValue(forKey: chat.id)
      if let query, !query.term.isEmpty || query.sortOrder == "created" {
        await begin(query, device)
      }
    } catch {
      withAnimation(.snappy) {
        if let previousOptimisticPin {
          optimisticPins[chat.id] = previousOptimisticPin
        } else {
          optimisticPins.removeValue(forKey: chat.id)
        }
        if let previousOptimisticSection {
          optimisticSections[chat.id] = previousOptimisticSection
        } else {
          optimisticSections.removeValue(forKey: chat.id)
        }
        for (idx, oldPin, oldSec) in pageSnapshot
        where pages.indices.contains(idx) && pages[idx].id == chat.id {
          pages[idx].pinned = oldPin
          pages[idx].sectionId = oldSec
        }
      }
      UINotificationFeedbackGenerator().notificationOccurred(.error)
      self.error = error.localizedDescription
    }
  }

  func moveSection(
    chat: Snapshot.Chat,
    sectionId: String,
    beforeThreadId: String = "",
    full: Bool,
    device: Device,
    refresh: () async -> Void
  ) async {
    guard !busy, full else { return }
    busy = true
    defer { busy = false }

    let nextPinned = sectionId == Self.pinnedSectionID
    let previousOptimisticPin = optimisticPins[chat.id]
    let previousOptimisticSection = optimisticSections[chat.id]
    let pageSnapshot: [(Int, Bool?, String?)] = pages.enumerated().compactMap { idx, row in
      row.id == chat.id ? (idx, row.pinned, row.sectionId) : nil
    }

    withAnimation(.snappy) {
      optimisticPins[chat.id] = nextPinned
      optimisticSections[chat.id] = sectionId
      for (idx, _, _) in pageSnapshot where pages.indices.contains(idx) && pages[idx].id == chat.id {
        pages[idx].pinned = nextPinned
        pages[idx].sectionId = sectionId.isEmpty ? nil : sectionId
      }
    }

    do {
      let r = try await API.mutate(
        device,
        Mutation(
          kind: "moveSection",
          thread: chat.id,
          turn: sectionId.isEmpty ? "" : beforeThreadId,
          entry: sectionId
        )
      )
      guard r.thread.isEmpty || r.thread == chat.id else { throw LinkFailure.unknown }
      UINotificationFeedbackGenerator().notificationOccurred(.success)
      await refresh()
      optimisticPins.removeValue(forKey: chat.id)
      optimisticSections.removeValue(forKey: chat.id)
      if let query, !query.term.isEmpty || query.sortOrder == "created" {
        await begin(query, device)
      }
    } catch {
      withAnimation(.snappy) {
        if let previousOptimisticPin {
          optimisticPins[chat.id] = previousOptimisticPin
        } else {
          optimisticPins.removeValue(forKey: chat.id)
        }
        if let previousOptimisticSection {
          optimisticSections[chat.id] = previousOptimisticSection
        } else {
          optimisticSections.removeValue(forKey: chat.id)
        }
        for (idx, oldPin, oldSec) in pageSnapshot
        where pages.indices.contains(idx) && pages[idx].id == chat.id {
          pages[idx].pinned = oldPin
          pages[idx].sectionId = oldSec
        }
      }
      UINotificationFeedbackGenerator().notificationOccurred(.error)
      self.error = error.localizedDescription
    }
  }

  @discardableResult
  func createSection(
    name: String,
    full: Bool,
    device: Device,
    refresh: () async -> Void
  ) async -> String? {
    let trimmed = name
      .replacingOccurrences(of: "\r", with: " ")
      .replacingOccurrences(of: "\n", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !busy, full, !trimmed.isEmpty else { return nil }
    busy = true
    defer { busy = false }
    do {
      let r = try await API.mutate(device, Mutation(kind: "createSection", text: trimmed))
      UINotificationFeedbackGenerator().notificationOccurred(.success)
      await refresh()
      return r.outcome
    } catch {
      UINotificationFeedbackGenerator().notificationOccurred(.error)
      self.error = error.localizedDescription
      return nil
    }
  }

  func updateSection(
    sectionId: String,
    name: String,
    full: Bool,
    device: Device,
    refresh: () async -> Void
  ) async {
    let trimmed = name
      .replacingOccurrences(of: "\r", with: " ")
      .replacingOccurrences(of: "\n", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !busy, full, !sectionId.isEmpty, sectionId != Self.pinnedSectionID, !trimmed.isEmpty
    else { return }
    busy = true
    defer { busy = false }
    do {
      _ = try await API.mutate(
        device, Mutation(kind: "updateSection", text: trimmed, entry: sectionId))
      UINotificationFeedbackGenerator().notificationOccurred(.success)
      await refresh()
    } catch {
      UINotificationFeedbackGenerator().notificationOccurred(.error)
      self.error = error.localizedDescription
    }
  }

  func deleteSection(
    sectionId: String,
    full: Bool,
    device: Device,
    refresh: () async -> Void
  ) async {
    guard !busy, full, !sectionId.isEmpty, sectionId != Self.pinnedSectionID else { return }
    busy = true
    defer { busy = false }
    do {
      _ = try await API.mutate(device, Mutation(kind: "deleteSection", entry: sectionId))
      UINotificationFeedbackGenerator().notificationOccurred(.success)
      await refresh()
    } catch {
      UINotificationFeedbackGenerator().notificationOccurred(.error)
      self.error = error.localizedDescription
    }
  }

  func reorderProject(
    projectId: String,
    beforeProjectId: String,
    full: Bool,
    device: Device,
    refresh: () async -> Void
  ) async {
    guard full, !projectId.isEmpty else { return }
    do {
      _ = try await API.mutate(
        device,
        Mutation(kind: "reorderProject", project: projectId, entry: beforeProjectId)
      )
      await refresh()
    } catch LinkFailure.rejected {
      // Older gateway without project/move: local ProjectOrder already applied cleanly.
    } catch {
      // Keep local order intact; next snapshot reconciles server state.
    }
  }

  func renameProject(
    projectId: String,
    newName: String,
    full: Bool,
    device: Device,
    refresh: () async -> Void
  ) async {
    let trimmed = newName
      .replacingOccurrences(of: "\r", with: " ")
      .replacingOccurrences(of: "\n", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !busy, full, !projectId.isEmpty, !trimmed.isEmpty else { return }
    busy = true
    defer { busy = false }
    do {
      _ = try await API.mutate(
        device, Mutation(kind: "renameProject", text: trimmed, project: projectId))
      UINotificationFeedbackGenerator().notificationOccurred(.success)
      await refresh()
    } catch {
      UINotificationFeedbackGenerator().notificationOccurred(.error)
      self.error = error.localizedDescription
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
    let needsFetch =
      q.full && (q.archived || !q.term.isEmpty || q.sortOrder == "created") && cursor == nil
    if query != q || key != "pinned-" + fingerprint(device.id) || needsFetch {
      await begin(q, device)
    }
  }
  func begin(_ q: ChatQuery, _ device: Device) async {
    generation += 1
    query = q
    archived = q.archived
    let nextKey = "pinned-" + fingerprint(device.id)
    if key != nextKey {
      optimisticPins.removeAll()
      optimisticSections.removeAll()
    }
    key = nextKey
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
    guard !q.term.isEmpty || q.archived || q.sortOrder == "created" else { return }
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
      let sortParam = q.sortOrder == "created" ? "created_at" : "updated_at"
      let page = try await API.fetch(
        Page.self, device,
        API.path(
          "threads",
          [
            "archived": q.archived ? "1" : "0",
            "search": q.term,
            "cursor": cursor,
            "sort": sortParam,
          ]))
      guard generation == ticket, !Task.isCancelled else { return }
      // The list is sorted by update or creation time. A new turn may move a row
      // between pages while its next cursor is in flight.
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
      } else if kind == "unarchive" {
        pages.removeAll { $0.id == chat.id }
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
  var full: Bool = false
  var serverBacked: Bool = false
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
            if serverBacked && full {
              Task {
                await browser.togglePin(
                  chat, full: full, serverBacked: true, device: device, refresh: refresh)
              }
            } else {
              withAnimation(.snappy) { browser.pin(chat) }
            }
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

struct SectionManagementSheet: View {
  @Environment(\.dismiss) private var dismiss
  let sections: [Snapshot.ThreadSection]
  let counts: [String: Int]
  @ObservedObject var browser: ChatBrowser
  let device: Device
  let full: Bool
  let refresh: () async -> Void

  @State private var showCreateAlert = false
  @State private var newSectionName = ""
  @State private var renamingSection: Snapshot.ThreadSection?
  @State private var renameDraft = ""
  @State private var showRenameAlert = false
  @State private var deletingSection: Snapshot.ThreadSection?

  private var customSections: [Snapshot.ThreadSection] {
    sections.filter { $0.id != ChatBrowser.pinnedSectionID }
  }

  var body: some View {
    NavigationStack {
      List {
        Section {
          if customSections.isEmpty {
            VStack(spacing: 8) {
              Image(systemName: "rectangle.stack")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(.secondary)
              Text("暂无自定义分区")
                .font(.subheadline.weight(.medium))
              Text("在 Codex 桌面端或此处创建分区后，可将对话归类并双向同步。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
          } else {
            ForEach(customSections) { sec in
              HStack(spacing: 10) {
                Image(systemName: "tag.fill")
                  .font(.system(size: 13, weight: .semibold))
                  .foregroundStyle(sec.displayTint)
                  .frame(width: 24)
                Text(sec.name)
                  .font(.system(size: 15, weight: .medium))
                  .foregroundStyle(.primary)
                  .lineLimit(1)
                Spacer(minLength: 6)
                let count = counts[sec.id, default: 0]
                if count > 0 {
                  Text("\(count)")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                }
                Menu {
                  Button("重命名分区", systemImage: "pencil") {
                    renamingSection = sec
                    renameDraft = sec.name
                    showRenameAlert = true
                  }
                  Button("删除分区", systemImage: "trash", role: .destructive) {
                    deletingSection = sec
                  }
                } label: {
                  Image(systemName: "ellipsis.circle")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
                }
                .disabled(browser.busy)
              }
              .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button(role: .destructive) {
                  deletingSection = sec
                } label: {
                  Label("删除", systemImage: "trash")
                }
                Button {
                  renamingSection = sec
                  renameDraft = sec.name
                  showRenameAlert = true
                } label: {
                  Label("重命名", systemImage: "pencil")
                }
                .tint(.indigo)
              }
            }
          }
        } header: {
          Text("自定义分区（与 Codex 桌面端同步）")
        } footer: {
          Text("内置「置顶」分区不可删除；删除自定义分区不会删除其中的会话。")
        }

        Section {
          Button {
            newSectionName = ""
            showCreateAlert = true
          } label: {
            Label("新建分区", systemImage: "plus.circle.fill")
              .font(.system(size: 15, weight: .medium))
              .foregroundStyle(.indigo)
          }
          .disabled(browser.busy || !full)
        }
      }
      .listStyle(.insetGrouped)
      .navigationTitle("管理分区")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("完成") { dismiss() }
            .fontWeight(.semibold)
        }
      }
      .alert("新建分区", isPresented: $showCreateAlert) {
        TextField("输入分区名称", text: $newSectionName)
        Button("取消", role: .cancel) {}
        Button("创建") {
          let name = newSectionName
          Task {
            _ = await browser.createSection(
              name: name, full: full, device: device, refresh: refresh)
          }
        }
      }
      .alert("重命名分区", isPresented: $showRenameAlert) {
        TextField("输入新名称", text: $renameDraft)
        Button("取消", role: .cancel) { renamingSection = nil }
        Button("保存") {
          guard let target = renamingSection else { return }
          let name = renameDraft
          renamingSection = nil
          Task {
            await browser.updateSection(
              sectionId: target.id, name: name, full: full, device: device, refresh: refresh)
          }
        }
      }
      .confirmationDialog(
        "确定删除分区「\(deletingSection?.name ?? "")」吗？",
        isPresented: Binding(
          get: { deletingSection != nil },
          set: { if !$0 { deletingSection = nil } }
        ),
        titleVisibility: .visible,
        presenting: deletingSection
      ) { sec in
        Button("删除分区", role: .destructive) {
          deletingSection = nil
          Task {
            await browser.deleteSection(
              sectionId: sec.id, full: full, device: device, refresh: refresh)
          }
        }
        Button("取消", role: .cancel) { deletingSection = nil }
      } message: { _ in
        Text("分区内的会话不会被删除，只会变为未分区状态。")
      }
    }
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
    .modexPage()
  }
}
