/// Async questions arrive without a state transition. The notification prefix
/// scopes each group to its host and conversation, including foreground haptics.
struct QuestionNotificationTracker {
  private var seen: [String: Set<String>] = [:]

  mutating func observe(prefix: String, active: Bool, pendingIDs: [String]?) -> [String] {
    guard active else {
      seen[prefix] = nil
      return []
    }
    // Keep the history for the running conversation across partial snapshots.
    // A missing field can mean that the gateway could not read this turn.
    return (pendingIDs ?? []).compactMap { id in
      guard !id.isEmpty, seen[prefix, default: []].insert(id).inserted else { return nil }
      return "\(prefix).\(id)"
    }
  }
}
