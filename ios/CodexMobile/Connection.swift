import CryptoKit
import Foundation
import Security

struct Snapshot: Codable, Equatable {
  struct Project: Codable, Identifiable, Equatable {
    let id, name: String
    var unavailable: Bool?
  }
  struct ThreadSection: Codable, Identifiable, Hashable {
    let id, name: String
    let color, icon: String?

    init(id: String, name: String, color: String? = nil, icon: String? = nil) {
      self.id = id
      self.name = name
      self.color = color
      self.icon = icon
    }
  }
  struct Chat: Codable, Identifiable, Hashable {
    let id: String
    var title: String
    let project: String
    let active: Bool
    let updated: Int?
    let created: Int?
    let model: String?
    var localDraft = false
    var state, branch: String?
    var pendingQuestionIDs: [String]?
    var unread, fork: Bool?
    var queuedCount: Int?
    var runningCommand: Bool?
    var isArchived: Bool?
    var pinned: Bool?
    var sectionId: String?
    var sectionPosition: Int?

    init(
      id: String,
      title: String,
      project: String,
      active: Bool,
      updated: Int? = nil,
      created: Int? = nil,
      model: String? = nil,
      localDraft: Bool = false,
      state: String? = nil,
      pendingQuestionIDs: [String]? = nil,
      branch: String? = nil,
      unread: Bool? = nil,
      fork: Bool? = nil,
      queuedCount: Int? = nil,
      runningCommand: Bool? = nil,
      isArchived: Bool? = nil,
      pinned: Bool? = nil,
      sectionId: String? = nil,
      sectionPosition: Int? = nil
    ) {
      self.id = id
      self.title = title
      self.project = project
      self.active = active
      self.updated = updated
      self.created = created
      self.model = model
      self.localDraft = localDraft
      self.state = state
      self.pendingQuestionIDs = pendingQuestionIDs
      self.branch = branch
      self.unread = unread
      self.fork = fork
      self.queuedCount = queuedCount
      self.runningCommand = runningCommand
      self.isArchived = isArchived
      self.pinned = pinned
      self.sectionId = sectionId
      self.sectionPosition = sectionPosition
    }

    enum CodingKeys: String, CodingKey {
      case id, title, project, active, updated, created, model, state, branch, unread, fork,
        pendingQuestionIDs, queuedCount, runningCommand, isArchived, pinned, sectionId, sectionPosition
    }
  }
  let host: String
  let connected: Bool
  let platform: String?
  let gatewayVersion: String?
  let projects: [Project]
  let projectsPartial: Bool?
  let sections: [ThreadSection]?
  let accountChanged: Bool?
  let grantVersion: String?
  var chats: [Chat]
  let archivedCount: Int?
  let activeTerminals: Int?
  let pendingAttention: Int?
  let scope: String?
  let workspace, documents, patchApproval: Bool?
  let review, changes, goals, files, skillAdmin, mcpDetails: Bool?
  let terminalCommands, terminalStop: Bool?
  let mcpAdmin, memoryAdmin: Bool?
  let schedules, scheduleAdmin: Bool?
  let usageHistory, cockpitQuotas, turnSpeed: Bool?
  let permissionModes, fullAccess: Bool?
  let accountSwitch, resetCredit: Bool?
  let pushReady, voiceReady: Bool?
  let pluginLifecycle: Bool?
  let pluginAdmin: Bool?
  let compact: Bool?
  let attachments: Bool?
  let maxUploadMB: Int?
  let relayMaxUploadMB: Int?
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
    ModexPinnedTrust.handleChallenge(
      challenge, fingerprint: fingerprint, completionHandler: completionHandler)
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
private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

/// Thread-safe pinned URLSession pool & short-TTL LAN route cache.
/// Preserves exact leaf-certificate SHA-256 pinning, zero cookies, zero URLCache, and TLS 1.3
/// while reusing HTTP/2 keep-alive connections across images, history, outline, and state RPCs.
final class ModexConnectionPool: @unchecked Sendable {
  static let shared = ModexConnectionPool()

  struct ActiveTransport: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
      case lan
      case relay
    }
    let kind: Kind
    let endpoint: String
    let rttMs: Int
    let recordedAt: Date

    var isLAN: Bool { kind == .lan }
    var isRelay: Bool { kind == .relay }
    var displayEndpoint: String {
      switch kind {
      case .lan:
        return endpoint
      case .relay:
        return URL(string: endpoint)?.host ?? endpoint
      }
    }
  }

  private struct RouteEntry {
    let ip: String?  // nil == negative cache (LAN unreachable)
    let recordedAt: TimeInterval
  }

  private let lock = NSLock()
  private var lanSessions: [String: URLSession] = [:]
  private var streamSessions: [String: URLSession] = [:]
  private var probeSessions: [String: URLSession] = [:]
  private var probeRetrySessions: [String: URLSession] = [:]
  private var sharedRelaySession: URLSession?
  private var lanRoutes: [String: RouteEntry] = [:]
  private var activeTransports: [String: ActiveTransport] = [:]
  private var activeTransportUptimes: [String: (ActiveTransport.Kind, TimeInterval)] = [:]
  private var probeRttUptimes: [String: (ActiveTransport.Kind, String, TimeInterval)] = [:]
  private var lastReachableLANIPs: [String: String] = [:]

  private static let positiveReadTTL: TimeInterval = 15.0
  private static let positiveWriteTTL: TimeInterval = 5.0
  private static let negativeTTL: TimeInterval = 6.0
  private static let probeRTTHoldTTL: TimeInterval = 120.0

  private init() {}

  func lanSession(pin: String) -> URLSession {
    lock.lock()
    defer { lock.unlock() }
    if let existing = lanSessions[pin] { return existing }
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 20
    config.timeoutIntervalForResource = 25
    config.urlCache = nil
    config.httpShouldSetCookies = false
    config.urlCredentialStorage = nil
    config.httpMaximumConnectionsPerHost = 6
    config.tlsMinimumSupportedProtocolVersion = .TLSv13
    let session = URLSession(configuration: config, delegate: PinnedSession(pin), delegateQueue: nil)
    lanSessions[pin] = session
    return session
  }

  func streamSession(pin: String) -> URLSession {
    lock.lock()
    defer { lock.unlock() }
    if let existing = streamSessions[pin] { return existing }
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 28
    config.timeoutIntervalForResource = 900
    config.urlCache = nil
    config.httpShouldSetCookies = false
    config.urlCredentialStorage = nil
    config.httpMaximumConnectionsPerHost = 4
    config.tlsMinimumSupportedProtocolVersion = .TLSv13
    let session = URLSession(configuration: config, delegate: PinnedSession(pin), delegateQueue: nil)
    streamSessions[pin] = session
    return session
  }

  func probeSession(pin: String) -> URLSession {
    lock.lock()
    defer { lock.unlock() }
    if let existing = probeSessions[pin] { return existing }
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = LANProbePolicy.requestTimeout
    config.timeoutIntervalForResource = LANProbePolicy.resourceTimeout
    config.urlCache = nil
    config.httpShouldSetCookies = false
    config.urlCredentialStorage = nil
    config.httpMaximumConnectionsPerHost = 4
    config.tlsMinimumSupportedProtocolVersion = .TLSv13
    let session = URLSession(configuration: config, delegate: PinnedSession(pin), delegateQueue: nil)
    probeSessions[pin] = session
    return session
  }

  func probeRetrySession(pin: String) -> URLSession {
    lock.lock()
    defer { lock.unlock() }
    if let existing = probeRetrySessions[pin] { return existing }
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = LANProbePolicy.retryRequestTimeout
    config.timeoutIntervalForResource = LANProbePolicy.retryResourceTimeout
    config.urlCache = nil
    config.httpShouldSetCookies = false
    config.urlCredentialStorage = nil
    config.httpMaximumConnectionsPerHost = 4
    config.tlsMinimumSupportedProtocolVersion = .TLSv13
    let session = URLSession(configuration: config, delegate: PinnedSession(pin), delegateQueue: nil)
    probeRetrySessions[pin] = session
    return session
  }

  func relaySession() -> URLSession {
    lock.lock()
    defer { lock.unlock() }
    if let existing = sharedRelaySession { return existing }
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 25
    config.timeoutIntervalForResource = 30
    config.urlCache = nil
    config.httpShouldSetCookies = false
    config.urlCredentialStorage = nil
    config.httpMaximumConnectionsPerHost = 6
    config.tlsMinimumSupportedProtocolVersion = .TLSv12
    let session = URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
    sharedRelaySession = session
    return session
  }

  private func routeKey(for host: Host) -> String {
    host.pin + "|" + String(host.port) + "|" + host.addresses.filter(Host.lan).joined(separator: ",")
  }

  enum CachedLANLookup {
    case hit(String)
    case unreachable
    case miss
  }

  func cachedLANRoute(for host: Host, writing: Bool) -> CachedLANLookup {
    let key = routeKey(for: host)
    let now = ProcessInfo.processInfo.systemUptime
    lock.lock()
    defer { lock.unlock() }
    guard let entry = lanRoutes[key] else { return .miss }
    let age = now - entry.recordedAt
    if let ip = entry.ip {
      let ttl = writing ? Self.positiveWriteTTL : Self.positiveReadTTL
      if age <= ttl { return .hit(ip) }
    } else if age <= Self.negativeTTL {
      return .unreachable
    }
    lanRoutes.removeValue(forKey: key)
    return .miss
  }

  func recordLANRoute(for host: Host, ip: String?) {
    let key = routeKey(for: host)
    let now = ProcessInfo.processInfo.systemUptime
    lock.lock()
    lanRoutes[key] = RouteEntry(ip: ip, recordedAt: now)
    lock.unlock()
  }

  func invalidateLANRoute(for host: Host) {
    let key = routeKey(for: host)
    lock.lock()
    lanRoutes.removeValue(forKey: key)
    lock.unlock()
  }

  func recordActiveTransport(
    for host: Host, kind: ActiveTransport.Kind, endpoint: String, rttMs: Int,
    isLightweightProbe: Bool = false
  ) {
    let now = ProcessInfo.processInfo.systemUptime
    lock.lock()
    let prev = activeTransports[host.pin]
    let prevProbe = probeRttUptimes[host.pin]
    let hasFreshProbeRtt: Bool = {
      guard let prev, let prevProbe,
        prev.kind == kind, prev.endpoint == endpoint,
        prevProbe.0 == kind, prevProbe.1 == endpoint
      else { return false }
      let age = now - prevProbe.2
      return age >= 0 && age <= Self.probeRTTHoldTTL
    }()
    let effectiveRtt = (!isLightweightProbe && hasFreshProbeRtt) ? (prev?.rttMs ?? max(0, rttMs)) : max(0, rttMs)
    let entry = ActiveTransport(
      kind: kind, endpoint: endpoint, rttMs: effectiveRtt, recordedAt: Date())
    activeTransports[host.pin] = entry
    activeTransportUptimes[host.pin] = (kind, now)
    if isLightweightProbe {
      probeRttUptimes[host.pin] = (kind, endpoint, now)
    } else if !hasFreshProbeRtt {
      probeRttUptimes.removeValue(forKey: host.pin)
    }
    if kind == .lan && Host.lan(endpoint) {
      lastReachableLANIPs[host.pin] = endpoint
    }
    lock.unlock()
  }

  func lastActiveTransport(for host: Host) -> ActiveTransport? {
    lock.lock()
    defer { lock.unlock() }
    return activeTransports[host.pin]
  }

  func wasRecentlyOnLAN(
    for host: Host, window: TimeInterval = LANProbePolicy.recentLANWindow
  ) -> Bool {
    let now = ProcessInfo.processInfo.systemUptime
    lock.lock()
    defer { lock.unlock() }
    guard let stamp = activeTransportUptimes[host.pin], stamp.0 == .lan else { return false }
    let age = now - stamp.1
    return age >= 0 && age <= window
  }

  func orderedLANAddresses(for host: Host) -> [String] {
    let valid = host.addresses.filter(Host.lan)
    guard valid.count > 1 else { return valid }
    lock.lock()
    let preferred = lastReachableLANIPs[host.pin]
    lock.unlock()
    var seen = Set<String>()
    var ordered: [String] = []
    if let preferred, valid.contains(preferred), seen.insert(preferred).inserted {
      ordered.append(preferred)
    }
    for ip in valid where seen.insert(ip).inserted {
      ordered.append(ip)
    }
    return ordered
  }

  func clearRouteCache() {
    lock.lock()
    lanRoutes.removeAll()
    lock.unlock()
  }

  func invalidate(pin: String) {
    lock.lock()
    let lan = lanSessions.removeValue(forKey: pin)
    let stream = streamSessions.removeValue(forKey: pin)
    let probe = probeSessions.removeValue(forKey: pin)
    let probeRetry = probeRetrySessions.removeValue(forKey: pin)
    lanRoutes = lanRoutes.filter { !$0.key.hasPrefix(pin + "|") }
    activeTransports.removeValue(forKey: pin)
    activeTransportUptimes.removeValue(forKey: pin)
    probeRttUptimes.removeValue(forKey: pin)
    lastReachableLANIPs.removeValue(forKey: pin)
    lock.unlock()
    lan?.finishTasksAndInvalidate()
    stream?.finishTasksAndInvalidate()
    probe?.finishTasksAndInvalidate()
    probeRetry?.finishTasksAndInvalidate()
  }
}

enum API {
  private static func makeLANSession(_ pin: String, requestTimeout: TimeInterval = 20) -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = requestTimeout
    config.timeoutIntervalForResource = max(requestTimeout + 5, 25)
    config.urlCache = nil
    config.httpShouldSetCookies = false
    config.urlCredentialStorage = nil
    config.tlsMinimumSupportedProtocolVersion = .TLSv13
    return URLSession(configuration: config, delegate: PinnedSession(pin), delegateQueue: nil)
  }

  private static func makeRelaySession(requestTimeout: TimeInterval = 25, resourceTimeout: TimeInterval = 30) -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = requestTimeout
    config.timeoutIntervalForResource = resourceTimeout
    config.urlCache = nil
    config.httpShouldSetCookies = false
    config.urlCredentialStorage = nil
    config.tlsMinimumSupportedProtocolVersion = .TLSv12
    return URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
  }

  static func probeLANAddress(_ mac: Host) async -> String? {
    let addrs = ModexConnectionPool.shared.orderedLANAddresses(for: mac)
    guard !addrs.isEmpty else { return nil }
    let preferRetry = ModexConnectionPool.shared.wasRecentlyOnLAN(for: mac)
    let pin = mac.pin
    let port = mac.port
    final class RTTBox: @unchecked Sendable {
      let lock = NSLock()
      var values: [String: Int] = [:]
      func set(_ ip: String, ms: Int) {
        lock.lock()
        values[ip] = ms
        lock.unlock()
      }
      func get(_ ip: String) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        return values[ip]
      }
    }
    let rtts = RTTBox()
    let winner = await LANProbePolicy.probeCandidates(addrs, preferRetryOnTimeout: preferRetry) {
      ip, isRetry in
      guard !Task.isCancelled else { return .definiteUnreachable }
      guard let url = URL(string: "https://\(ip):\(port)/v1/state") else {
        return .definiteUnreachable
      }
      let session =
        isRetry
        ? ModexConnectionPool.shared.probeRetrySession(pin: pin)
        : ModexConnectionPool.shared.probeSession(pin: pin)
      let timeout = isRetry ? LANProbePolicy.retryRequestTimeout : LANProbePolicy.requestTimeout
      var req = URLRequest(url: url, timeoutInterval: timeout)
      req.httpMethod = "HEAD"
      do {
        let started = ProcessInfo.processInfo.systemUptime
        let (_, resp) = try await session.data(for: req)
        if (resp as? HTTPURLResponse)?.statusCode == 401 {
          let ms = max(1, Int(((ProcessInfo.processInfo.systemUptime - started) * 1000).rounded()))
          rtts.set(ip, ms: ms)
          return .reachable
        }
        return .definiteUnreachable
      } catch let err as URLError {
        return LANProbePolicy.classify(err)
      } catch {
        return .transientError
      }
    }
    if let winner, let ms = rtts.get(winner) {
      ModexConnectionPool.shared.recordActiveTransport(
        for: mac, kind: .lan, endpoint: winner, rttMs: ms, isLightweightProbe: true)
    }
    return winner
  }

  private static func mapInnerStatus(
    _ code: Int, writing: Bool, pairing: Bool = false, body: Data? = nil
  ) throws {
    let uncertain: LinkFailure = pairing ? .pairingUnconfirmed : .unknown
    switch code {
    case 200, 204: return
    case 410: throw LinkFailure.expired
    case 401: throw LinkFailure.revoked
    case 403: throw LinkFailure.denied
    case 409: throw LinkFailure.changed
    case 413:
      if let body,
        let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
        let msg = (obj["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
        !msg.isEmpty
      {
        throw AttachmentUploadError(message: msg)
      }
      throw AttachmentUploadError(message: String(localized: "文件超过上传上限"))
    case 424: throw LinkFailure.gitUnavailable
    case 422: throw LinkFailure.modelUnavailable
    case 400, 404: throw LinkFailure.rejected
    case 503: throw writing ? uncertain : LinkFailure.serviceUnavailable
    case 500...599: throw writing ? uncertain : LinkFailure.rejected
    default: throw LinkFailure.rejected
    }
  }

  static func isRelayGatewayOffline(statusCode: Int, body: Data) -> Bool {
    if statusCode == 530 { return true }
    guard statusCode == 502 || statusCode == 503 else { return false }
    let snippet = String(data: body.prefix(256), encoding: .utf8)?.lowercased() ?? ""
    return snippet.contains("gateway_offline") || snippet.contains("gateway_unreachable")
  }

  private static func applyHotResponseHeaders(_ headers: [String: String], to device: Device) {
    var updated = ModexE2EE.shared.latestDevice(device)
    var changed = false

    if let rawCloud = headers.first(where: {
      $0.key.caseInsensitiveCompare(ModexE2EE.cloudURLHeader) == .orderedSame
    })?.value {
      let clean =
        rawCloud
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      if RelayPoolResolver.isValidRelayURL(clean),
        clean.caseInsensitiveCompare(updated.host.relayURL ?? "") != .orderedSame
      {
        updated.host.relayURL = clean
        changed = true
      }
    }

    if let rawLAN = headers.first(where: {
      $0.key.caseInsensitiveCompare(ModexE2EE.lanAddressesHeader) == .orderedSame
    })?.value {
      let parsedLAN = ModexE2EE.parseLANAddressesHeader(rawLAN)
      if !parsedLAN.isEmpty && parsedLAN != updated.host.addresses {
        let oldHost = updated.host
        updated.host.addresses = parsedLAN
        ModexConnectionPool.shared.invalidateLANRoute(for: oldHost)
        ModexConnectionPool.shared.invalidateLANRoute(for: updated.host)
        changed = true
      }
    }

    if changed {
      ModexE2EE.shared.updateDevice(updated)
    }
  }

  private static func extractHotResponseHeaders(from response: URLResponse) -> [String: String] {
    guard let http = response as? HTTPURLResponse else { return [:] }
    var out: [String: String] = [:]
    if let cloud = http.value(forHTTPHeaderField: ModexE2EE.cloudURLHeader) {
      out[ModexE2EE.cloudURLHeader] = cloud
    }
    if let lan = http.value(forHTTPHeaderField: ModexE2EE.lanAddressesHeader) {
      out[ModexE2EE.lanAddressesHeader] = lan
    }
    return out
  }

  /// Authenticates an existing device token against candidate LAN addresses under the pinned TLS
  /// certificate before accepting an in-place LAN address refresh (prevents QR address poisoning).
  static func verifyLANAddresses(
    _ probeHost: Host, token: String
  ) async throws -> (verifiedIP: String, syncedAddresses: [String], relayURL: String?) {
    let validLAN = probeHost.addresses.filter(Host.lan)
    guard !validLAN.isEmpty else { throw LinkFailure.offline }
    let lanOnly = Host(addresses: validLAN, port: probeHost.port, pin: probeHost.pin)
    let session = makeLANSession(lanOnly.pin, requestTimeout: 6)
    defer { session.finishTasksAndInvalidate() }

    var capturedHeaders: [String: String] = [:]
    var lastAttemptedIP: String?
    let exchange: (URLRequest) async throws -> (Data, URLResponse) = { req in
      lastAttemptedIP = req.url?.host
      let (data, resp) = try await session.data(for: req)
      capturedHeaders = extractHotResponseHeaders(from: resp)
      return (data, resp)
    }

    let verifiedIP: String
    do {
      let pingReq = GatewayRequest(
        host: lanOnly, path: "ping", method: "GET", body: nil, token: token, grantVersion: nil)
      let (_, ip) = try await pingReq.send(using: exchange)
      verifiedIP = ip
    } catch LinkFailure.rejected {
      // Legacy gateways without /v1/ping still authenticate Bearer + peerEntry before returning
      // 200 or 503 on GET /v1/state.
      let stateReq = GatewayRequest(
        host: lanOnly, path: "state", method: "GET", body: nil, token: token, grantVersion: nil)
      do {
        let (_, ip) = try await stateReq.send(using: exchange)
        verifiedIP = ip
      } catch LinkFailure.serviceUnavailable {
        guard let ip = lastAttemptedIP, Host.lan(ip) else { throw LinkFailure.offline }
        verifiedIP = ip
      }
    }

    let syncedAddrs = ModexE2EE.parseLANAddressesHeader(
      capturedHeaders[ModexE2EE.lanAddressesHeader])
    let rawRelay =
      capturedHeaders[ModexE2EE.cloudURLHeader]?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let validRelay = rawRelay.flatMap { RelayPoolResolver.isValidRelayURL($0) ? $0 : nil }
    return (verifiedIP, syncedAddrs, validRelay)
  }

  private static func silentUpgradeOnLAN(_ device: Device, ip: String) {
    guard device.e2eeKeyData == nil,
      ModexE2EE.shared.shouldAttemptSilentUpgrade(deviceID: device.id)
    else { return }
    Task.detached(priority: .utility) {
      guard let url = URL(string: "https://\(ip):\(device.host.port)/v1/e2ee/upgrade") else { return }
      let (priv, clientPub) = ModexE2EE.generateEphemeralKeyPair()
      guard let body = try? JSONEncoder().encode(["client_pub": clientPub]) else { return }
      let session = makeLANSession(device.host.pin, requestTimeout: 6)
      defer { session.finishTasksAndInvalidate() }
      var req = URLRequest(url: url, timeoutInterval: 6)
      req.httpMethod = "POST"
      req.httpBody = body
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
      req.setValue("Bearer " + device.token, forHTTPHeaderField: "Authorization")
      struct UpgradeReply: Decodable {
        let device_id: String
        let gateway_pub: String
        let gateway_id: String?
        let e2ee_salt: String
        let relay_url: String?
      }
      guard let (data, resp) = try? await session.data(for: req),
        (resp as? HTTPURLResponse)?.statusCode == 200,
        let reply = try? JSONDecoder().decode(UpgradeReply.self, from: data),
        reply.device_id == device.id,
        let salt = ModexE2EE.decodeBase64Flexible(reply.e2ee_salt), !salt.isEmpty,
        let shared = try? ModexE2EE.sharedSecret(privateKey: priv, peerPubB64: reply.gateway_pub)
      else { return }
      let devKey = ModexE2EE.deriveDeviceKey(sharedSecret: shared, salt: salt, deviceID: device.id)
      var updated = ModexE2EE.shared.latestDevice(device)
      updated.e2eeKey = ModexE2EE.base64URLEncode(devKey)
      updated.host.e2eePub = reply.gateway_pub
      updated.host.gatewayID = reply.gateway_id ?? ModexE2EE.deriveGatewayID(fromPubKeyB64: reply.gateway_pub)
      if let r = reply.relay_url?.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
        RelayPoolResolver.isValidRelayURL(r)
      {
        updated.host.relayURL = r
      }
      ModexE2EE.shared.updateDevice(updated)
    }
  }

  static func call(
    _ mac: Host, path: String, method: String = "GET", body: Data? = nil, token: String? = nil,
    grantVersion: String? = nil
  ) async throws -> (Data, String) {
    let session = makeLANSession(mac.pin)
    defer { session.finishTasksAndInvalidate() }
    let request = GatewayRequest(
      host: mac, path: path, method: method, body: body, token: token, grantVersion: grantVersion)
    return try await request.send { try await session.data(for: $0) }
  }

  private static func normalizePath(_ path: String) -> String {
    if path.hasPrefix("/v1/") { return String(path.dropFirst(4)) }
    if path.hasPrefix("/") { return String(path.dropFirst()) }
    return path
  }

  private static func prepareEncryptedRPCRequest(
    relayBaseURL: String, deviceID: String, key: Data, token: String,
    path: String, method: String, body: Data?, contentType: String,
    extraHeaders: [String: String] = [:], grantVersion: String?,
    gatewayID: String?, timestampOverrideMs: Int64? = nil
  ) throws -> ModexE2EE.PreparedRequest {
    var mergedExtra = extraHeaders
    if body != nil && contentType != "application/json" {
      mergedExtra["Content-Type"] = contentType
    }
    return try ModexE2EE.shared.prepareEncryptedRPCRequest(
      relayBaseURL: relayBaseURL, deviceID: deviceID, key: key, token: token,
      path: path, method: method, body: body, grantVersion: grantVersion,
      extraHeaders: mergedExtra, timestampOverrideMs: timestampOverrideMs,
      gatewayID: gatewayID)
  }

  static func call(
    _ peer: Device, path: String, method: String = "GET", body: Data? = nil,
    contentType: String = "application/json", extraHeaders: [String: String] = [:],
    timeout: TimeInterval? = nil, grantVersion: String? = nil
  ) async throws -> (Data, String) {
    if peer.isDemo {
      return try await ModexDemoGateway.shared.handleRequest(
        path: path, method: method, body: body, contentType: contentType)
    }
    let current = ModexE2EE.shared.latestDevice(peer)
    let hasRelay = current.host.relayURL != nil && current.e2eeKeyData != nil
    let cleanPath = normalizePath(path)
    let upperMethod = method.uppercased()
    let writing = upperMethod != "GET" && upperMethod != "HEAD"

    // 1. Prefer LAN when addresses are configured, reusing pinned keep-alive sessions & short-TTL route cache.
    if !current.host.addresses.filter(Host.lan).isEmpty {
      if hasRelay {
        let lanIP: String?
        switch ModexConnectionPool.shared.cachedLANRoute(for: current.host, writing: writing) {
        case .hit(let ip):
          lanIP = ip
        case .unreachable:
          lanIP = nil
        case .miss:
          let probed = await probeLANAddress(current.host)
          ModexConnectionPool.shared.recordLANRoute(for: current.host, ip: probed)
          lanIP = probed
        }
        if let reachableIP = lanIP {
          var singleHost = current.host
          singleHost.addresses = [reachableIP]
          let customSession: URLSession? =
            (timeout ?? 0) > 20 ? makeLANSession(current.host.pin, requestTimeout: timeout!) : nil
          defer { customSession?.finishTasksAndInvalidate() }
          let session = customSession ?? ModexConnectionPool.shared.lanSession(pin: current.host.pin)
          var hotHeaders: [String: String] = [:]
          let request = GatewayRequest(
            host: singleHost, path: cleanPath, method: upperMethod, body: body,
            token: current.token, grantVersion: grantVersion)
          do {
            let started = ProcessInfo.processInfo.systemUptime
            let (data, ip) = try await request.send { req in
              var outgoing = req
              if outgoing.httpBody != nil && contentType != "application/json" {
                outgoing.setValue(contentType, forHTTPHeaderField: "Content-Type")
              }
              for (k, v) in extraHeaders {
                outgoing.setValue(v, forHTTPHeaderField: k)
              }
              if let timeout, outgoing.httpMethod != "HEAD" {
                outgoing.timeoutInterval = timeout
              }
              let (d, r) = try await session.data(for: outgoing)
              hotHeaders = extractHotResponseHeaders(from: r)
              return (d, r)
            }
            let rttMs = Int(((ProcessInfo.processInfo.systemUptime - started) * 1000).rounded())
            ModexConnectionPool.shared.recordLANRoute(for: current.host, ip: ip)
            ModexConnectionPool.shared.recordActiveTransport(
              for: current.host, kind: .lan, endpoint: ip, rttMs: rttMs,
              isLightweightProbe: cleanPath == "ping")
            if !hotHeaders.isEmpty {
              applyHotResponseHeaders(hotHeaders, to: current)
            }
            return (data, ip)
          } catch LinkFailure.offline {
            // Host left LAN (pre-dispatch connect failure); invalidate route cache and fall through to relay.
            ModexConnectionPool.shared.invalidateLANRoute(for: current.host)
          }
        }
      } else {
        let customSession: URLSession? =
          (timeout ?? 0) > 20 ? makeLANSession(current.host.pin, requestTimeout: timeout!) : nil
        defer { customSession?.finishTasksAndInvalidate() }
        let session = customSession ?? ModexConnectionPool.shared.lanSession(pin: current.host.pin)
        var hotHeaders: [String: String] = [:]
        let request = GatewayRequest(
          host: current.host, path: cleanPath, method: upperMethod, body: body,
          token: current.token, grantVersion: grantVersion)
        let started = ProcessInfo.processInfo.systemUptime
        let (data, ip) = try await request.send { req in
          var outgoing = req
          if outgoing.httpBody != nil && contentType != "application/json" {
            outgoing.setValue(contentType, forHTTPHeaderField: "Content-Type")
          }
          for (k, v) in extraHeaders {
            outgoing.setValue(v, forHTTPHeaderField: k)
          }
          if let timeout, outgoing.httpMethod != "HEAD" {
            outgoing.timeoutInterval = timeout
          }
          let (d, r) = try await session.data(for: outgoing)
          hotHeaders = extractHotResponseHeaders(from: r)
          return (d, r)
        }
        let rttMs = Int(((ProcessInfo.processInfo.systemUptime - started) * 1000).rounded())
        ModexConnectionPool.shared.recordLANRoute(for: current.host, ip: ip)
        ModexConnectionPool.shared.recordActiveTransport(
          for: current.host, kind: .lan, endpoint: ip, rttMs: rttMs,
          isLightweightProbe: cleanPath == "ping")
        if !hotHeaders.isEmpty {
          applyHotResponseHeaders(hotHeaders, to: current)
        }
        silentUpgradeOnLAN(current, ip: ip)
        return (data, ip)
      }
    }

    // 2. E2EE Relay path (`POST /v1/e2ee/rpc`).
    guard let initialRelayURL = current.host.relayURL, let key = current.e2eeKeyData else {
      throw LinkFailure.offline
    }
    return try await callViaRelay(
      device: current, relayURL: initialRelayURL, key: key,
      path: cleanPath, method: upperMethod, body: body, contentType: contentType,
      extraHeaders: extraHeaders, timeout: timeout, grantVersion: grantVersion, writing: writing)
  }

  static func request(
    _ device: Device, path: String, method: String = "GET", body: Data? = nil,
    contentType: String = "application/json", extraHeaders: [String: String] = [:],
    timeout: TimeInterval? = nil
  ) async throws -> Data {
    let (data, _) = try await call(
      device, path: path, method: method, body: body, contentType: contentType,
      extraHeaders: extraHeaders, timeout: timeout, grantVersion: device.grantVersion)
    return data
  }

  private static func callViaRelay(
    device: Device, relayURL: String, key: Data, path: String, method: String,
    body: Data?, contentType: String, extraHeaders: [String: String] = [:],
    timeout: TimeInterval?, grantVersion: String?,
    writing: Bool, allowClockRetry: Bool = true, allowPoolFailover: Bool = true,
    pendingClockOffsetMs: Int64? = nil
  ) async throws -> (Data, String) {
    let customSession: URLSession? =
      (timeout ?? 0) > 25
      ? makeRelaySession(requestTimeout: timeout!, resourceTimeout: max(timeout! + 10, 35))
      : nil
    defer { customSession?.finishTasksAndInvalidate() }
    let session = customSession ?? ModexConnectionPool.shared.relaySession()

    let overrideTs = pendingClockOffsetMs.map { ModexE2EE.currentTimestampMs() + $0 }
    let prepared = try prepareEncryptedRPCRequest(
      relayBaseURL: relayURL, deviceID: device.id, key: key, token: device.token,
      path: path, method: method, body: body, contentType: contentType,
      extraHeaders: extraHeaders, grantVersion: grantVersion,
      gatewayID: device.host.expectedGatewayID,
      timestampOverrideMs: overrideTs)
    var outerReq = prepared.urlRequest
    if let timeout {
      outerReq.timeoutInterval = timeout
    }
    let started = ProcessInfo.processInfo.systemUptime
    let data: Data
    let resp: URLResponse
    do {
      (data, resp) = try await session.data(for: outerReq)
    } catch let err as URLError {
      if Task.isCancelled { throw CancellationError() }
      if !writing && allowPoolFailover,
        let migrated = await RelayPoolResolver.shared.resolveActiveRelayURL(
          failedURL: relayURL, expectedGatewayID: device.host.expectedGatewayID)
      {
        var updated = device
        updated.host.relayURL = migrated
        ModexE2EE.shared.updateDevice(updated)
        return try await callViaRelay(
          device: updated, relayURL: migrated, key: key,
          path: path, method: method, body: body, contentType: contentType,
          extraHeaders: extraHeaders, timeout: timeout, grantVersion: grantVersion,
          writing: writing, allowClockRetry: allowClockRetry, allowPoolFailover: false)
      }
      if writing {
        if [.cannotConnectToHost, .cannotFindHost, .notConnectedToInternet].contains(err.code) {
          throw LinkFailure.offline
        }
        throw LinkFailure.unknown
      }
      throw LinkFailure.offline
    }

    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
    if code == 401 {
      if let serverTS = ModexE2EE.parseClockSkewServerTimestamp(statusCode: 401, data: data) {
        // Never auto-retry mutating (`writing == true`) RPCs on an unauthenticated relay 401,
        // and only persist a bounded offset after an authenticated AEAD response succeeds.
        if !writing, allowClockRetry,
          let candidateOffset = ModexE2EE.validatedClockOffsetMs(serverTsMs: serverTS)
        {
          return try await callViaRelay(
            device: device, relayURL: relayURL, key: key,
            path: path, method: method, body: body, contentType: contentType,
            extraHeaders: extraHeaders, timeout: timeout, grantVersion: grantVersion,
            writing: writing, allowClockRetry: false, allowPoolFailover: allowPoolFailover,
            pendingClockOffsetMs: candidateOffset)
        }
        if let host = outerReq.url?.host {
          ModexE2EE.shared.clearClockSkew(forHost: host)
        }
        throw writing ? LinkFailure.unknown : LinkFailure.rejected
      }
      throw LinkFailure.revoked
    }
    if isRelayGatewayOffline(statusCode: code, body: data) {
      // Relay explicitly reported gateway_offline before forwarding to host; safe to discover active node.
      if allowPoolFailover,
        let migrated = await RelayPoolResolver.shared.resolveActiveRelayURL(
          failedURL: relayURL, expectedGatewayID: device.host.expectedGatewayID)
      {
        var updated = device
        updated.host.relayURL = migrated
        ModexE2EE.shared.updateDevice(updated)
        return try await callViaRelay(
          device: updated, relayURL: migrated, key: key,
          path: path, method: method, body: body, contentType: contentType,
          extraHeaders: extraHeaders, timeout: timeout, grantVersion: grantVersion,
          writing: writing, allowClockRetry: allowClockRetry, allowPoolFailover: false)
      }
      throw LinkFailure.offline
    }
    guard code == 200 else {
      throw writing ? LinkFailure.unknown : LinkFailure.rejected
    }

    let inner: ModexE2EE.DecryptedHTTPResponse
    do {
      inner = try ModexE2EE.shared.unwrapRPCResponse(
        encData: data, deviceID: device.id, key: key, boundReqID: prepared.boundRequestID,
        officialRelayHost: RelayPoolResolver.isOfficialRelayHost(relayURL))
    } catch {
      throw writing ? LinkFailure.unknown : LinkFailure.rejected
    }
    ModexE2EE.shared.recordServerCapabilities(
      from: resp, hostOrURL: relayURL, gatewayID: device.host.expectedGatewayID)
    if let offset = pendingClockOffsetMs, let host = outerReq.url?.host {
      ModexE2EE.shared.recordValidatedClockOffset(host: host, offsetMs: offset)
    }
    applyHotResponseHeaders(inner.headers, to: device)
    try mapInnerStatus(inner.statusCode, writing: writing, body: inner.body)
    let rttMs = Int(((ProcessInfo.processInfo.systemUptime - started) * 1000).rounded())
    ModexConnectionPool.shared.recordActiveTransport(
      for: device.host, kind: .relay, endpoint: relayURL, rttMs: rttMs,
      isLightweightProbe: path == "ping")
    return (inner.body, relayURL)
  }

  static func pair(_ text: String, name: String) async throws -> Device {
    struct Reply: Decodable {
      let token, host, id: String
      let e2ee_salt: String?
      let gateway_pub: String?
      let gateway_id: String?
      let relay_url: String?
    }
    var (mac, code) = try Host.parse(text)
    let hasRelay = mac.relayURL != nil && mac.e2eePub != nil

    // 1. Try LAN pairing first if LAN addresses are present.
    var lanReachable = !mac.addresses.filter(Host.lan).isEmpty
    if lanReachable && hasRelay {
      if let ip = await probeLANAddress(mac) {
        mac.addresses = [ip] + mac.addresses.filter { $0 != ip }
      } else {
        lanReachable = false
      }
    }
    if lanReachable {
      let (priv, clientPub) = ModexE2EE.generateEphemeralKeyPair()
      let payload = try JSONEncoder().encode(["code": code, "name": name, "client_pub": clientPub])
      let (data, ip) = try await call(mac, path: "pair", method: "POST", body: payload)
      guard let reply = try? JSONDecoder().decode(Reply.self, from: data),
        !reply.id.isEmpty, !reply.token.isEmpty
      else { throw LinkFailure.pairingUnconfirmed }
      mac.addresses = [ip] + mac.addresses.filter { $0 != ip }
      var e2eeKeyB64: String?
      let gwPub = reply.gateway_pub ?? mac.e2eePub
      if let gwPub, let saltStr = reply.e2ee_salt,
        let salt = ModexE2EE.decodeBase64Flexible(saltStr), !salt.isEmpty,
        let shared = try? ModexE2EE.sharedSecret(privateKey: priv, peerPubB64: gwPub)
      {
        let devKey = ModexE2EE.deriveDeviceKey(sharedSecret: shared, salt: salt, deviceID: reply.id)
        e2eeKeyB64 = ModexE2EE.base64URLEncode(devKey)
        mac.e2eePub = gwPub
        mac.gatewayID = reply.gateway_id ?? ModexE2EE.deriveGatewayID(fromPubKeyB64: gwPub)
      }
      if let r = reply.relay_url?.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
        RelayPoolResolver.isValidRelayURL(r)
      {
        mac.relayURL = r
      }
      return Device(host: mac, token: reply.token, name: reply.host, id: reply.id, e2eeKey: e2eeKeyB64)
    }

    // 2. Remote E2EE pairing (`POST <relayURL>/v1/e2ee/pair`).
    guard let initialRelay = mac.relayURL, let gwPub = mac.e2eePub else {
      throw LinkFailure.offline
    }
    return try await pairViaRelay(mac: mac, relayURL: initialRelay, gwPub: gwPub, code: code, name: name, allowFailover: true)
  }

  private static func pairViaRelay(
    mac: Host, relayURL: String, gwPub: String, code: String, name: String, allowFailover: Bool
  ) async throws -> Device {
    struct Reply: Decodable {
      let token, host, id: String
      let e2ee_salt: String?
      let gateway_id: String?
      let relay_url: String?
    }
    let cleanBase = relayURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    guard let url = URL(string: cleanBase + "/v1/e2ee/pair") else { throw LinkFailure.code }
    let (priv, clientPub, envData) = try ModexE2EE.encryptPairEnvelope(
      code: code, name: name, gatewayPubB64: gwPub)
    var req = URLRequest(url: url, timeoutInterval: 20)
    req.httpMethod = "POST"
    req.httpBody = envData
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")

    let session = makeRelaySession()
    defer { session.finishTasksAndInvalidate() }
    let data: Data
    let resp: URLResponse
    do {
      (data, resp) = try await session.data(for: req)
    } catch let err as URLError {
      if Task.isCancelled { throw CancellationError() }
      if [.cannotConnectToHost, .cannotFindHost, .notConnectedToInternet].contains(err.code) {
        throw LinkFailure.offline
      }
      throw LinkFailure.pairingUnconfirmed
    }

    let statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
    if isRelayGatewayOffline(statusCode: statusCode, body: data) {
      if allowFailover,
        let migrated = await RelayPoolResolver.shared.resolveActiveRelayURL(
          failedURL: cleanBase, expectedGatewayID: mac.expectedGatewayID)
      {
        return try await pairViaRelay(
          mac: mac, relayURL: migrated, gwPub: gwPub, code: code, name: name, allowFailover: false)
      }
      throw LinkFailure.offline
    }
    guard statusCode == 200 else { throw LinkFailure.pairingUnconfirmed }
    guard let (innerStatus, innerBody) = try? ModexE2EE.decryptPairEnvelope(
      data: data, privateKey: priv, clientPubB64: clientPub, gatewayPubB64: gwPub)
    else { throw LinkFailure.pairingUnconfirmed }
    try mapInnerStatus(innerStatus, writing: true, pairing: true)
    guard let reply = try? JSONDecoder().decode(Reply.self, from: innerBody),
      !reply.id.isEmpty, !reply.token.isEmpty,
      let saltStr = reply.e2ee_salt,
      let salt = ModexE2EE.decodeBase64Flexible(saltStr), !salt.isEmpty,
      let shared = try? ModexE2EE.sharedSecret(privateKey: priv, peerPubB64: gwPub)
    else { throw LinkFailure.pairingUnconfirmed }

    let devKey = ModexE2EE.deriveDeviceKey(sharedSecret: shared, salt: salt, deviceID: reply.id)
    var updatedHost = mac
    updatedHost.relayURL = cleanBase
    if let r = reply.relay_url?.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
      RelayPoolResolver.isValidRelayURL(r)
    {
      updatedHost.relayURL = r
    }
    updatedHost.e2eePub = gwPub
    updatedHost.gatewayID = reply.gateway_id ?? ModexE2EE.deriveGatewayID(fromPubKeyB64: gwPub)
    ModexE2EE.shared.recordServerCapabilities(
      from: resp, hostOrURL: cleanBase, gatewayID: updatedHost.expectedGatewayID)
    if let updatedRelay = updatedHost.relayURL, updatedRelay != cleanBase {
      ModexE2EE.shared.recordServerCapabilities(
        from: resp, hostOrURL: updatedRelay, gatewayID: updatedHost.expectedGatewayID)
    }
    return Device(
      host: updatedHost, token: reply.token, name: reply.host, id: reply.id,
      e2eeKey: ModexE2EE.base64URLEncode(devKey))
  }

  static func ping(_ peer: Device) async throws -> Int? {
    if peer.isDemo { return 1 }
    let started = ProcessInfo.processInfo.systemUptime
    do {
      _ = try await call(peer, path: "ping", timeout: 8)
      return max(1, Int(((ProcessInfo.processInfo.systemUptime - started) * 1000).rounded()))
    } catch LinkFailure.rejected {
      return nil
    }
  }

  static func snapshot(_ peer: Device) async throws -> Snapshot {
    let (data, _) = try await call(peer, path: "state")
    return try JSONDecoder().decode(Snapshot.self, from: data)
  }
  static func remove(_ peer: Device) async throws {
    _ = try await call(peer, path: "device", method: "DELETE")
  }
}

extension API {
  /// Runs SSE stream reading, E2EE decryption, and JSON decoding off `@MainActor` so rapid
  /// streaming tokens never block UI rendering or touch handling on the main thread.
  nonisolated static func events(
    _ device: Device, _ id: String, sync: StreamSyncParams? = nil,
    receive: @escaping @Sendable (ChatEvent) async -> Void
  ) async throws {
    if device.isDemo {
      try await ModexDemoGateway.shared.streamEvents(threadID: id, receive: receive)
      return
    }
    let current = ModexE2EE.shared.latestDevice(device)
    let hasRelay = current.host.relayURL != nil && current.e2eeKeyData != nil
    var args = ["thread": id]
    if let sync {
      if sync.itemWindow > 0 { args["itemWindow"] = String(sync.itemWindow) }
      if let rev = sync.sinceRev, !rev.isEmpty { args["sinceRev"] = rev }
      if let t = sync.anchorTurn, !t.isEmpty { args["anchorTurn"] = t }
      if let i = sync.anchorItem, !i.isEmpty { args["anchorItem"] = i }
    }
    let endpoint = path("events", args)
    let mac = current.host
    var lanAddresses = mac.addresses.filter(Host.lan)
    if !lanAddresses.isEmpty && hasRelay {
      switch ModexConnectionPool.shared.cachedLANRoute(for: mac, writing: false) {
      case .hit(let ip):
        lanAddresses = [ip]
      case .unreachable:
        lanAddresses = []
      case .miss:
        if let reachable = await probeLANAddress(mac) {
          ModexConnectionPool.shared.recordLANRoute(for: mac, ip: reachable)
          lanAddresses = [reachable]
        } else {
          ModexConnectionPool.shared.recordLANRoute(for: mac, ip: nil)
          lanAddresses = []
        }
      }
    }
    let decoder = JSONDecoder()
    for address in lanAddresses {
      try Task.checkCancellation()
      let session = ModexConnectionPool.shared.streamSession(pin: mac.pin)
      guard let u = URL(string: "https://\(address):\(mac.port)/v1/\(endpoint)") else { continue }
      var req = URLRequest(url: u)
      req.setValue("Bearer " + current.token, forHTTPHeaderField: "Authorization")
      req.setValue(current.grantVersion, forHTTPHeaderField: "X-Modex-Grant")
      do {
        let (bytes, res) = try await session.bytes(for: req)
        switch (res as? HTTPURLResponse)?.statusCode {
        case 200: break
        case 401: throw LinkFailure.revoked
        case 403: throw LinkFailure.denied
        default: throw LinkFailure.rejected
        }
        ModexConnectionPool.shared.recordLANRoute(for: mac, ip: address)
        for try await line in bytes.lines {
          try Task.checkCancellation()
          let event = try decoder.decode(ChatEvent.self, from: Data(line.utf8))
          await receive(event)
        }
        return
      } catch is URLError {
        ModexConnectionPool.shared.invalidateLANRoute(for: mac)
        continue
      }
    }

    guard let relayURL = current.host.relayURL, let key = current.e2eeKeyData else {
      throw LinkFailure.offline
    }
    try await relayEvents(
      device: current, relayURL: relayURL, key: key, threadID: id, sync: sync,
      allowClockRetry: true, allowFailover: true, receive: receive)
  }

  nonisolated private static func relayEvents(
    device: Device, relayURL: String, key: Data, threadID: String, sync: StreamSyncParams?,
    allowClockRetry: Bool, allowFailover: Bool,
    receive: @escaping @Sendable (ChatEvent) async -> Void
  ) async throws {
    var currentDevice = device
    var currentRelayURL = relayURL
    var canClockRetry = allowClockRetry
    var canFailover = allowFailover
    var pendingClockOffsetMs: Int64? = nil

    while true {
      try Task.checkCancellation()
      let session = makeRelaySession(requestTimeout: 30, resourceTimeout: 900)
      let overrideTs = pendingClockOffsetMs.map { ModexE2EE.currentTimestampMs() + $0 }
      let prepared: ModexE2EE.PreparedRequest
      do {
        prepared = try ModexE2EE.shared.prepareEncryptedStreamRequest(
          relayBaseURL: currentRelayURL, deviceID: currentDevice.id, key: key,
          token: currentDevice.token, thread: threadID, grantVersion: currentDevice.grantVersion,
          sync: sync, timestampOverrideMs: overrideTs,
          gatewayID: currentDevice.host.expectedGatewayID)
      } catch {
        session.invalidateAndCancel()
        throw error
      }
      let req = prepared.urlRequest

      let bytes: URLSession.AsyncBytes
      let res: URLResponse
      do {
        (bytes, res) = try await session.bytes(for: req)
      } catch is URLError {
        session.invalidateAndCancel()
        if canFailover,
          let migrated = await RelayPoolResolver.shared.resolveActiveRelayURL(
            failedURL: currentRelayURL, expectedGatewayID: currentDevice.host.expectedGatewayID)
        {
          currentDevice.host.relayURL = migrated
          ModexE2EE.shared.updateDevice(currentDevice)
          currentRelayURL = migrated
          canFailover = false
          pendingClockOffsetMs = nil
          continue
        }
        throw LinkFailure.offline
      } catch {
        session.invalidateAndCancel()
        throw error
      }

      let statusCode = (res as? HTTPURLResponse)?.statusCode ?? 0
      if statusCode != 200 {
        var errData = Data()
        do {
          for try await byte in bytes {
            errData.append(byte)
            if errData.count >= 1024 { break }
          }
        } catch {
          session.invalidateAndCancel()
          throw error
        }
        session.invalidateAndCancel()
        if statusCode == 401 {
          if let serverTS = ModexE2EE.parseClockSkewServerTimestamp(statusCode: 401, data: errData) {
            if canClockRetry,
              let candidateOffset = ModexE2EE.validatedClockOffsetMs(serverTsMs: serverTS)
            {
              canClockRetry = false
              pendingClockOffsetMs = candidateOffset
              continue
            }
            if let host = req.url?.host {
              ModexE2EE.shared.clearClockSkew(forHost: host)
            }
            throw LinkFailure.rejected
          }
          throw LinkFailure.revoked
        }
        if isRelayGatewayOffline(statusCode: statusCode, body: errData) {
          if canFailover,
            let migrated = await RelayPoolResolver.shared.resolveActiveRelayURL(
              failedURL: currentRelayURL, expectedGatewayID: currentDevice.host.expectedGatewayID)
          {
            currentDevice.host.relayURL = migrated
            ModexE2EE.shared.updateDevice(currentDevice)
            currentRelayURL = migrated
            canFailover = false
            pendingClockOffsetMs = nil
            continue
          }
          throw LinkFailure.offline
        }
        throw LinkFailure.rejected
      }

      defer { session.invalidateAndCancel() }
      struct InnerStreamError: Decodable {
        let kind: String
        let status: Int?
      }

      let decoder = JSONDecoder()
      var seq: UInt64 = 0
      var pendingOffset = pendingClockOffsetMs
      var recordedCaps = false
      for try await line in bytes.lines {
        try Task.checkCancellation()
        guard line.hasPrefix("data: ") else { continue }
        let b64 = String(line.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !b64.isEmpty else { continue }
        let payload = try ModexE2EE.decryptStreamEventLine(
          b64Frame: b64, deviceID: currentDevice.id, key: key, seq: seq,
          boundReqID: prepared.boundRequestID)
        if !recordedCaps {
          ModexE2EE.shared.recordServerCapabilities(
            from: res, hostOrURL: currentRelayURL, gatewayID: currentDevice.host.expectedGatewayID)
          recordedCaps = true
        }
        if let offset = pendingOffset, let host = req.url?.host {
          ModexE2EE.shared.recordValidatedClockOffset(host: host, offsetMs: offset)
          pendingOffset = nil
        }
        seq += 1
        if let errFrame = try? decoder.decode(InnerStreamError.self, from: payload),
          errFrame.kind == "_http_error"
        {
          switch errFrame.status {
          case 401: throw LinkFailure.revoked
          case 403: throw LinkFailure.denied
          default: throw LinkFailure.rejected
          }
        }
        let event = try decoder.decode(ChatEvent.self, from: payload)
        await receive(event)
      }
      return
    }
  }
}
