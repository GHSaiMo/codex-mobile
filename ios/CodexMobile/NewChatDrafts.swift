import Foundation

// New chats have a fresh navigation ID every time. Keep only their unsent text
// in memory, scoped to the active host and grant, never a reusable permission.
@MainActor
final class NewChatDrafts {
  struct Key: Equatable {
    let deviceID: String
    let grantVersion: String?
    let project: String  // Empty for the independent composer.
  }

  @MainActor
  final class Draft {
    var text = ""
    var needsConfirmation = false
  }

  private typealias Entry = (key: Key, draft: Draft)
  private var entries: [Entry] = []

  // Count only nonempty drafts. Opening a blank editor costs no saved draft.
  private var recent: ArraySlice<Entry> {
    entries.filter { !$0.draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
      .suffix(8)
  }

  func hasDraft(for key: Key) -> Bool {
    recent.contains { $0.key == key }
  }

  func open(_ key: Key) -> Draft {
    // A retiring editor (or its late send receipt) must not edit the reopened draft.
    let draft = Draft()
    entries = Array(recent)
    if let index = entries.firstIndex(where: { $0.key == key }) {
      let previous = entries.remove(at: index).draft
      draft.text = previous.text
      draft.needsConfirmation = previous.needsConfirmation
    }
    entries.append((key, draft))
    return draft
  }
}
