import Foundation

enum ThreadLink {
  // Bark carries the gateway's codexmobile://thread/<PathEscape(id)> URL.
  // The link selects a conversation on the active host, never a pairing.
  static func threadID(from url: URL) -> String? {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = parts.scheme?.lowercased(), scheme == "codexmobile" || scheme == "modex",
      parts.host?.lowercased() == "thread",
      parts.user == nil, parts.password == nil, parts.port == nil,
      parts.query == nil, parts.fragment == nil
    else { return nil }

    let path = parts.percentEncodedPath
    guard path.hasPrefix("/"), !path.dropFirst().contains("/"),
      let id = path.dropFirst().removingPercentEncoding,
      (1...150).contains(id.utf8.count), id != ".", id != "..",
      id.rangeOfCharacter(from: .controlCharacters.union(.whitespacesAndNewlines)) == nil
    else { return nil }
    return id
  }
}
