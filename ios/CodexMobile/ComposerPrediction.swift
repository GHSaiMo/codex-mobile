import Foundation

/// A transient offer from the desktop. Only the user's explicit tap makes it a draft.
@MainActor
struct ComposerPrediction {
  struct Key: Equatable {
    let deviceID, threadID, turnID: String
  }

  let id = UUID()
  let key: Key
  let text: String

  // Reopening a conversation creates a new Conversation. Remember recent dismissals
  // across those views, without keeping any text or writing to the session cache.
  private static var dismissed: [Key] = []

  private static func dismiss(_ key: Key) {
    guard !dismissed.contains(key) else { return }
    if dismissed.count >= 128 { dismissed.removeFirst() }
    dismissed.append(key)
  }

  func dismiss() { Self.dismiss(key) }

  var available: Bool {
    !Self.dismissed.contains(key)
  }

  static func update(
    _ current: Self?, latest: Key, threadID: String?, turnID: String?, suggestion: String?
  ) -> Self? {
    guard !latest.threadID.isEmpty, !latest.turnID.isEmpty else { return nil }
    guard !dismissed.contains(latest) else { return nil }
    guard threadID == latest.threadID, turnID == latest.turnID else {
      return current?.key == latest && current?.available == true ? current : nil
    }
    // An empty event withdraws the live offer, including on a lost adapter
    // connection. Only a fresh, verified event can restore it after reconnect.
    if suggestion == "" { return nil }
    guard let suggestion, suggestion.utf8.count <= 8192,
      !suggestion.allSatisfy(\.isWhitespace)
    else {
      dismiss(latest)
      return nil
    }
    if let current, current.key == latest {
      // Swift String equality normalizes Unicode. Treat any byte change as a conflict.
      guard current.available, current.text.utf8.elementsEqual(suggestion.utf8) else {
        dismiss(latest)
        return nil
      }
      return current
    }
    return Self(key: latest, text: suggestion)
  }
}
