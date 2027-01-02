// Offline checks. Build with NotificationTarget.swift and NotificationTurns.swift.
import Foundation

@main
struct NotificationChecks {
  static func main() {
    let tap = NotificationTarget(["threadId": " thread-a ", "deviceId": "mac"])
    precondition(tap?.threadID == "thread-a" && tap?.deviceID == "mac")
    precondition(tap == NotificationTarget(["thread_id": "thread-a", "device_id": "mac"]))
    precondition(NotificationTarget(["thread": "thread-b"])?.threadID == "thread-b")
    precondition(NotificationTarget(["threadId": "  "]) == nil)
    precondition(NotificationTarget(["deviceId": "mac"]) == nil)

    let start = Date(timeIntervalSince1970: 100)
    var turns = NotificationTurns()
    func sent(_ id: String = "turn-a") {
      turns.record(threadID: "chat", turnID: id, deviceID: "mac", grantVersion: "v1", now: start)
    }
    func check(unread: Bool = true, idle: Bool = true, eligible: Bool = true)
      -> NotificationTurns.Receipt?
    {
      turns.beginCheck(
        threadID: "chat", idleWithoutEvent: idle, unread: unread, eligible: eligible)
    }
    func confirm(
      _ receipt: NotificationTurns.Receipt, id: String = "turn-a",
      status: String = "completed", reply: String = "Done"
    ) -> Bool {
      defer { turns.endCheck(receipt) }
      return turns.confirm(
        receipt, latestTurnID: id, status: status, reply: reply, now: start.addingTimeInterval(3))
    }

    // Manual unread alone is not a completion. An idle snapshot can also predate the send.
    precondition(check() == nil)
    sent()
    precondition(check(unread: false) == nil)
    let first = check()!
    precondition(check() == nil)
    precondition(!confirm(first, id: "older"))
    precondition(!confirm(check()!, status: "inProgress"))
    precondition(confirm(check()!))
    precondition(check() == nil)
    for status in ["interrupted", "failed"] {
      sent()
      precondition(!confirm(check()!, status: status))
      precondition(check() == nil)
    }
    sent()
    precondition(!confirm(check()!, reply: " "))

    // Only the latest acknowledged turn may deliver. Newer snapshots can revoke a check.
    sent()
    let older = check()!
    sent("turn-b")
    precondition(!confirm(older))
    precondition(confirm(check()!, id: "turn-b"))
    sent()
    let read = check()!
    precondition(check(unread: false) == nil)
    precondition(!confirm(read))
    sent()
    precondition(check(idle: false) == nil && check() == nil)
    sent()
    precondition(check(eligible: false) == nil && check() == nil)
    for (device, version, seconds) in [("other", "v1", 3), ("mac", "v2", 3), ("mac", "v1", 121)] {
      sent()
      let pending = check()!
      turns.reconcile(
        deviceID: device, grantVersion: version, now: start.addingTimeInterval(Double(seconds)))
      precondition(!confirm(pending))
    }
    print("Notification checks passed")
  }
}
