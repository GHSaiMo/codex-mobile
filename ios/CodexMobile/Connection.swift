import CryptoKit
import Foundation
import Security

struct Snapshot: Codable {
  struct Project: Codable, Identifiable {
    let id, name: String
    var unavailable: Bool?
  }
  struct Chat: Codable, Identifiable, Hashable {
    let id, title, project: String
    let active: Bool
    let updated: Int?
    let model: String?
    var localDraft = false
    var state, branch: String?
    var unread, fork: Bool?
    enum CodingKeys: String, CodingKey {
      case id, title, project, active, updated, model, state, branch, unread, fork
    }
  }
  let host: String
  let connected: Bool
  let projects: [Project]
  let projectsPartial: Bool?
  let accountChanged: Bool?
  let grantVersion: String?
  let chats: [Chat]
  let scope: String?
  let workspace, documents, patchApproval: Bool?
  let review, changes, goals, files, skillAdmin, mcpDetails: Bool?
  let terminalCommands, terminalStop: Bool?
  let mcpAdmin, memoryAdmin: Bool?
  let schedules, scheduleAdmin: Bool?
  let usageHistory, cockpitQuotas, turnSpeed: Bool?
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
  static func read() throws -> PairedHosts {
    var input = query
    input[kSecReturnData] = true
    var result: CFTypeRef?
    let code = SecItemCopyMatching(input as CFDictionary, &result)
    if code == errSecItemNotFound { return PairedHosts() }
    guard code == errSecSuccess, let data = result as? Data else { throw LinkFailure.keychain }
    return try PairedHosts.decode(data)
  }
  @MainActor static func save(_ hosts: PairedHosts, replacing old: PairedHosts) throws {
    guard try read() == old else { throw LinkFailure.keychain }
    guard !hosts.devices.isEmpty else {
      let code = SecItemDelete(query as CFDictionary)
      if code != errSecSuccess && code != errSecItemNotFound { throw LinkFailure.keychain }
      return
    }
    guard let current = hosts.current else { throw LinkFailure.keychain }
    var input = query
    let data =
      try hosts.devices.count == 1 ? JSONEncoder().encode(current) : JSONEncoder().encode(hosts)
    input[kSecValueData] = data
    input[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    var result = SecItemAdd(input as CFDictionary, nil)
    if result == errSecDuplicateItem {
      result = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
    }
    guard result == errSecSuccess else { throw LinkFailure.keychain }
  }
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
    _ mac: Host, path: String, method: String = "GET", body: Data? = nil, token: String? = nil,
    grantVersion: String? = nil
  ) async throws -> (Data, String) {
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
    let request = GatewayRequest(
      host: mac, path: path, method: method, body: body, token: token, grantVersion: grantVersion)
    return try await request.send { try await session.data(for: $0) }
  }
  static func pair(_ text: String, name: String) async throws -> Device {
    struct Reply: Decodable { let token, host, id: String }
    var (mac, code) = try Host.parse(text)
    let (data, ip) = try await call(
      mac, path: "pair", method: "POST", body: JSONEncoder().encode(["code": code, "name": name]))
    guard let reply = try? JSONDecoder().decode(Reply.self, from: data),
      !reply.id.isEmpty, !reply.token.isEmpty
    else { throw LinkFailure.pairingUnconfirmed }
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
      req.setValue(device.grantVersion, forHTTPHeaderField: "X-Modex-Grant")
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
