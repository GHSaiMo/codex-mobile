import Foundation

struct NotificationTarget: Equatable, Sendable {
  let threadID: String
  let deviceID: String?

  init?(_ userInfo: [AnyHashable: Any]) {
    func string(_ keys: String...) -> String? {
      for key in keys {
        if let value = userInfo[key] as? String {
          let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
          if !trimmed.isEmpty { return trimmed }
        }
      }
      return nil
    }
    guard let threadID = string("threadId", "thread_id", "thread") else { return nil }
    self.threadID = threadID
    deviceID = string("deviceId", "device_id")
  }
}
