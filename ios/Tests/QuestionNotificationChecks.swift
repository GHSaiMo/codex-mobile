// Offline checks. Compile together with QuestionNotificationTracker.swift.
@main
struct QuestionNotificationChecks {
  static func main() {
    var tracker = QuestionNotificationTracker()
    let chat = "modex.question.host.chat"

    // The manager observes the baseline without presenting its notifications.
    _ = tracker.observe(prefix: chat, active: true, pendingIDs: ["existing"])
    precondition(tracker.observe(prefix: chat, active: true, pendingIDs: ["existing"]).isEmpty)
    let first = tracker.observe(prefix: chat, active: true, pendingIDs: ["one", "existing", "one"])
    precondition(first == [chat + ".one"])
    let next = tracker.observe(prefix: chat, active: true, pendingIDs: ["two", "one", "three"])
    precondition(next == [chat + ".two", chat + ".three"])

    // A missed read, empty list or replay must not re-alert the same group.
    precondition(tracker.observe(prefix: chat, active: true, pendingIDs: nil).isEmpty)
    precondition(tracker.observe(prefix: chat, active: true, pendingIDs: []).isEmpty)
    precondition(tracker.observe(prefix: chat, active: true, pendingIDs: ["one", "two", ""]).isEmpty)
    for other in ["modex.question.other.chat", "modex.question.host.other"] {
      precondition(tracker.observe(prefix: other, active: true, pendingIDs: ["one"]) == [other + ".one"])
    }
    precondition(tracker.observe(prefix: chat, active: false, pendingIDs: ["stale"]).isEmpty)
    precondition(tracker.observe(prefix: chat, active: true, pendingIDs: ["new"]) == [chat + ".new"])
    print("Question notification checks passed")
  }
}
