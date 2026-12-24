import CryptoKit
import Foundation
import Security

enum LinkFailure: LocalizedError {
  case code, expired, revoked, offline, keychain, certificate, denied, changed, rejected, unknown
  var errorDescription: String? {
    switch self {
    case .denied: return "请在 Mac 网关的已配对设备中授权此对话。"
    case .changed: return "电脑端的任务已变化，请核对最新消息后再操作。"
    case .rejected: return "Codex 暂时无法完成操作，请检查电脑端的服务和权限。"
    case .unknown: return "没有收到回执。请先核对对话，避免重复发送。"
    case .code: return "请扫描 Modex Gateway 生成的二维码。"
    case .expired: return "二维码已过期或已使用，请在 Mac 上重新生成。"
    case .revoked: return "这台 iPhone 的授权已撤销，请重新配对。"
    case .offline: return "无法连接 Mac。请确认手机和电脑在同一局域网，并允许本地网络访问。"
    case .keychain: return "无法保存设备授权，请先解锁手机再试。"
    case .certificate: return "未能验证这台 Mac 的身份。请检查网关并重新扫码。"
    }
  }
}
struct Host: Codable, Equatable {
  var addresses: [String]
  let port: Int
  let pin: String
  static func lan(_ text: String) -> Bool {
    let octets = text.components(separatedBy: ".").compactMap(UInt8.init)
    guard octets.count == 4, octets.map({ String($0) }).joined(separator: ".") == text else {
      return false
    }
    return octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1]))
      || (octets[0] == 192 && octets[1] == 168)
  }
  static func parse(_ text: String) throws -> (Host, String) {
    guard text.utf8.count < 1200,
      let url = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
      url.scheme == "codexmobile", url.host == "pair", let items = url.queryItems
    else { throw LinkFailure.code }
    func get(_ key: String) -> String { items.first(where: { $0.name == key })?.value ?? "" }
    let addresses = get("h").components(separatedBy: ",")
    guard get("v") == "1", (1...6).contains(addresses.count), addresses.allSatisfy(lan),
      let port = Int(get("p")), (1024...65535).contains(port),
      get("k").range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil,
      get("fp").range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
    else { throw LinkFailure.code }
    return (Host(addresses: addresses, port: port, pin: get("fp")), get("k"))
  }
}
struct Device: Codable {
  let host: Host
  let token: String
  let name: String
  let id: String
}
struct Snapshot: Codable {
  struct Project: Codable, Identifiable { let id, name: String }
  struct Chat: Codable, Identifiable, Hashable {
    let id, title, project: String
    let active: Bool
    let updated: Int?
    let model: String?
    var localDraft = false
    enum CodingKeys: String, CodingKey { case id, title, project, active, updated, model }
  }
  let host: String
  let connected: Bool
  let projects: [Project]
  let chats: [Chat]
  let scope: String?
  let workspace, documents, patchApproval: Bool?
  let review, changes, goals, files, skillAdmin, mcpDetails: Bool?
  let terminalCommands, terminalStop: Bool?
  let mcpAdmin, memoryAdmin: Bool?
  let schedules, scheduleAdmin: Bool?
  let usageHistory: Bool?
  let pluginLifecycle: Bool?
  let pluginAdmin: Bool?
  let compact: Bool?
  let cursor: String?
  var full: Bool { scope == "*" }
  func permits(_ chat: Chat) -> Bool { full || scope == chat.id }
}
enum Keychain {
  private static let query: [CFString: Any] = [
    kSecClass: kSecClassGenericPassword,
    kSecAttrService: Bundle.main.bundleIdentifier ?? "com.example.codexmobile",
    kSecAttrAccount: "pairedMac",
  ]
  static func read() -> Device? {
    var input = query
    input[kSecReturnData] = true
    var result: CFTypeRef?
    guard SecItemCopyMatching(input as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data
    else { return nil }
    return try? JSONDecoder().decode(Device.self, from: data)
  }
  static func save(_ peer: Device) throws {
    var input = query
    let data = try JSONEncoder().encode(peer)
    input[kSecValueData] = data
    input[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    var result = SecItemAdd(input as CFDictionary, nil)
    if result == errSecDuplicateItem {
      result = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
    }
    guard result == errSecSuccess else { throw LinkFailure.keychain }
  }
  static func clear() { SecItemDelete(query as CFDictionary) }
}
private final class PinnedSession: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  let fingerprint: String
  init(_ pin: String) { fingerprint = pin }
  func urlSession(
    _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      let trust = challenge.protectionSpace.serverTrust,
      let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first,
      SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map({ String(format: "%02x", $0) })
        .joined() == fingerprint,
      SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess,
      SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
      SecTrustEvaluateWithError(trust, nil)
    else {
      completionHandler(.cancelAuthenticationChallenge, nil)
      return
    }
    completionHandler(.useCredential, URLCredential(trust: trust))
  }
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    urlSession(session, didReceive: challenge, completionHandler: completionHandler)
  }
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}
enum API {
  static func call(
    _ mac: Host, path: String, method: String = "GET", body: Data? = nil, token: String? = nil
  ) async throws -> (Data, String) {
    var certError = false
    for address in mac.addresses where Host.lan(address) {
      try Task.checkCancellation()
      let config = URLSessionConfiguration.ephemeral
      config.timeoutIntervalForRequest = 20
      config.timeoutIntervalForResource = 25
      config.urlCache = nil
      config.httpShouldSetCookies = false
      config.urlCredentialStorage = nil
      config.tlsMinimumSupportedProtocolVersion = .TLSv13
      let session = URLSession(
        configuration: config, delegate: PinnedSession(mac.pin), delegateQueue: nil)
      defer { session.finishTasksAndInvalidate() }
      guard let url = URL(string: "https://\(address):\(mac.port)/v1/\(path)") else { continue }
      var req = URLRequest(url: url)
      req.httpMethod = method
      req.httpBody = body
      if body != nil { req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
      if let token { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
      do {
        let (data, response) = try await session.data(for: req)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200, 204: return (data, address)
        case 410: throw LinkFailure.expired
        case 401: throw LinkFailure.revoked
        case 403: throw LinkFailure.denied
        case 409: throw LinkFailure.changed
        case 400, 404, 422: throw LinkFailure.rejected
        case 500...599: throw method == "POST" ? LinkFailure.unknown : LinkFailure.rejected
        default: throw LinkFailure.rejected
        }
      } catch let err as URLError {
        if method == "POST" && path == "action" { throw LinkFailure.unknown }
        if [.serverCertificateUntrusted, .secureConnectionFailed, .cancelled].contains(err.code) {
          certError = true
        }
      }
    }
    throw certError ? LinkFailure.certificate : LinkFailure.offline
  }
  static func pair(_ text: String, name: String) async throws -> Device {
    struct Reply: Decodable { let token, host, id: String }
    var (mac, code) = try Host.parse(text)
    let (data, ip) = try await call(
      mac, path: "pair", method: "POST", body: JSONEncoder().encode(["code": code, "name": name]))
    let reply = try JSONDecoder().decode(Reply.self, from: data)
    mac.addresses = [ip] + mac.addresses.filter { $0 != ip }
    return Device(host: mac, token: reply.token, name: reply.host, id: reply.id)
  }
  static func snapshot(_ peer: Device) async throws -> Snapshot {
    let (data, _) = try await call(peer.host, path: "state", token: peer.token)
    return try JSONDecoder().decode(Snapshot.self, from: data)
  }
  static func remove(_ peer: Device) async throws {
    _ = try await call(peer.host, path: "device", method: "DELETE", token: peer.token)
  }
}

extension API {
  @MainActor static func events(_ device: Device, _ id: String, receive: (ChatEvent) async -> Void)
    async throws
  {
    let endpoint = path("events", ["thread": id])
    let mac = device.host
    for address in mac.addresses where Host.lan(address) {
      try Task.checkCancellation()
      let config = URLSessionConfiguration.ephemeral
      config.timeoutIntervalForRequest = 28
      config.timeoutIntervalForResource = 300
      config.urlCache = nil
      config.httpShouldSetCookies = false
      config.urlCredentialStorage = nil
      config.tlsMinimumSupportedProtocolVersion = .TLSv13
      let pinDelegate = PinnedSession(mac.pin)
      let session = URLSession(configuration: config, delegate: pinDelegate, delegateQueue: nil)
      defer { session.invalidateAndCancel() }
      guard let u = URL(string: "https://\(address):\(mac.port)/v1/\(endpoint)") else { continue }
      var req = URLRequest(url: u)
      req.setValue("Bearer " + device.token, forHTTPHeaderField: "Authorization")
      do {
        let (bytes, res) = try await session.bytes(for: req, delegate: pinDelegate)
        switch (res as? HTTPURLResponse)?.statusCode {
        case 200: break
        case 401: throw LinkFailure.revoked
        case 403: throw LinkFailure.denied
        default: throw LinkFailure.rejected
        }
        for try await line in bytes.lines {
          try Task.checkCancellation()
          await receive(try JSONDecoder().decode(ChatEvent.self, from: Data(line.utf8)))
        }
        return
      } catch is URLError { continue }
    }
    throw LinkFailure.offline
  }
}
