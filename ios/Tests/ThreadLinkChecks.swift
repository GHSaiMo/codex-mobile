// Offline checks. Build with ios/CodexMobile/ThreadLink.swift.
import Foundation

@main
struct ThreadLinkChecks {
  static func main() {
    func parse(_ link: String) -> String? {
      ThreadLink.threadID(from: URL(string: link)!)
    }

    // Matches the decrypted Bark payload in TestPushAll7ProvidersAndBarkE2EE.
    precondition(parse("codexmobile://thread/thread-99") == "thread-99")
    precondition(parse("MODEX://Thread/AbC%2D123") == "AbC-123")
    precondition(parse("codexmobile://thread/a%2Fb%2523") == "a/b%23")
    for invalid in [
      "https://thread/thread-99", "modex://share?batch=123", "codexmobile://pair?v=1",
      "codexmobile://thread", "modex://thread/", "modex://thread/a/b", "modex://thread//a",
      "modex://thread/%2E%2E", "modex://thread/%20", "modex://thread/a%00b",
      "modex://thread/a%0Ab", "modex://thread/" + String(repeating: "a", count: 151),
      "modex://user@thread/a", "modex://thread:123/a", "modex://thread/a?deviceId=other",
      "modex://thread/a#b",
    ] {
      precondition(parse(invalid) == nil)
    }
    print("Thread link checks passed")
  }
}
