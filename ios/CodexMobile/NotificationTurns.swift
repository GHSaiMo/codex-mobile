import Foundation

/// A short turn can start and finish between two idle overview snapshots. Keep only
/// successful start receipts until normal state tracking takes over or we verify a reply.
struct NotificationTurns {
  struct Receipt: Equatable {
    let threadID: String
    let turnID: String
    let deviceID: String
    let grantVersion: String?
    let expires: Date
  }

  private var pending: [String: Receipt] = [:]
  private var checking: [String: Receipt] = [:]

  mutating func record(
    threadID: String, turnID: String, deviceID: String, grantVersion: String?, now: Date = Date()
  ) {
    pending[threadID] = Receipt(
      threadID: threadID, turnID: turnID, deviceID: deviceID, grantVersion: grantVersion,
      expires: now.addingTimeInterval(120))
  }

  mutating func reconcile(
    deviceID: String, grantVersion: String?, now: Date = Date()
  ) {
    pending = pending.filter {
      $0.value.deviceID == deviceID && $0.value.grantVersion == grantVersion && $0.value.expires > now
    }
  }

  mutating func beginCheck(
    threadID: String, idleWithoutEvent: Bool, unread: Bool, eligible: Bool
  ) -> Receipt? {
    guard let receipt = pending[threadID] else { return nil }
    // A stale idle snapshot can arrive immediately after start. Wait for unread evidence.
    // Once checking, a newer read receipt or state change invalidates the in-flight result.
    guard idleWithoutEvent, eligible, unread || checking[threadID] != receipt else {
      pending[threadID] = nil
      return nil
    }
    guard unread, checking[threadID] == nil else { return nil }
    checking[threadID] = receipt
    return receipt
  }

  mutating func endCheck(_ receipt: Receipt) {
    if checking[receipt.threadID] == receipt { checking[receipt.threadID] = nil }
  }

  mutating func confirm(
    _ receipt: Receipt, latestTurnID: String, status: String, reply: String, now: Date = Date()
  ) -> Bool {
    guard checking[receipt.threadID] == receipt, pending[receipt.threadID] == receipt, receipt.expires > now,
      latestTurnID == receipt.turnID, status != "inProgress"
    else { return false }
    pending[receipt.threadID] = nil
    return status == "completed" && !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
}
