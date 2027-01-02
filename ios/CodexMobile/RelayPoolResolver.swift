import Foundation
import os

/// Stateless auto-discovery for Modex's multi-VPS relay pool (`dispatcher.modex.page`).
/// When a paired host migrates to another node and the cached URL returns 502/503 (`gateway_offline`),
/// this resolver fetches `/api/relay/pool`, expands `r-{sid}.*`, concurrently probes `/healthz`,
/// and verifies `gateway_id` matches the pinned E2EE public key before switching.
final class RelayPoolResolver: Sendable {
  static let shared = RelayPoolResolver()
  static let poolURL = URL(string: "https://dispatcher.modex.page/api/relay/pool")!
  private static let cacheTTL: TimeInterval = 15 * 60
  private static let forceRefreshCooldown: TimeInterval = 5 * 60

  struct PoolNode: Decodable, Sendable {
    let id: String
    let region: String
    let priority: Int?
    let host_template: String
  }

  private struct PoolManifest: Decodable {
    let nodes: [PoolNode]?
  }

  private struct HealthReply: Decodable {
    let status: String?
    let e2ee: Bool?
    let gateway_id: String?
    let enc: [String]?
  }

  private struct CacheState {
    var nodes: [PoolNode] = []
    var fetchedAt: Date = .distantPast
  }

  private let cache = OSAllocatedUnfairLock(initialState: CacheState())
  private let inFlight = OSAllocatedUnfairLock<[String: Task<String?, Never>]>(initialState: [:])

  private init() {}

  static func extractSID(from relayURL: String?) -> String? {
    guard let raw = relayURL?.trimmingCharacters(in: .whitespacesAndNewlines),
      !raw.isEmpty,
      let url = URL(string: raw),
      let host = url.host?.lowercased(),
      let firstLabel = host.split(separator: ".").first.map(String.init)
    else { return nil }
    let candidate = firstLabel.hasPrefix("r-") ? String(firstLabel.dropFirst(2)) : firstLabel
    guard candidate.count >= 6, candidate.count <= 16, candidate.allSatisfy(\.isHexDigit) else {
      return nil
    }
    return candidate
  }

  static func isOfficialRelayHost(_ hostOrURL: String) -> Bool {
    let host: String
    if hostOrURL.contains("://"), let u = URL(string: hostOrURL), let h = u.host {
      host = h.lowercased()
    } else {
      host = hostOrURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
    return host.hasSuffix(".modex.page") || host == "modex.page"
  }

  static func isValidRelayURL(_ raw: String) -> Bool {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.utf8.count <= 256,
      let comps = URLComponents(string: trimmed),
      comps.scheme?.lowercased() == "https",
      comps.user == nil, comps.password == nil,
      comps.query == nil, comps.fragment == nil,
      comps.path.isEmpty || comps.path == "/",
      let host = comps.host?.lowercased(),
      !host.isEmpty, !Host.lan(host), host != "localhost", !host.hasSuffix(".local")
    else { return false }
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count >= 2 else { return false }
    return labels.allSatisfy { label in
      !label.isEmpty && label.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
        && label.unicodeScalars.allSatisfy { v in
          (v.value >= 97 && v.value <= 122) || (v.value >= 48 && v.value <= 57) || v.value == 45
        }
    }
  }

  func fetchPoolNodes(forceRefresh: Bool = false) async -> [PoolNode] {
    let ttl = forceRefresh ? Self.forceRefreshCooldown : Self.cacheTTL
    if let cached = cache.withLock({ state -> [PoolNode]? in
      (!state.nodes.isEmpty && Date().timeIntervalSince(state.fetchedAt) < ttl) ? state.nodes : nil
    }) {
      return cached
    }
    var req = URLRequest(url: Self.poolURL)
    req.timeoutInterval = 4
    let cfg = URLSessionConfiguration.ephemeral
    cfg.urlCache = nil
    cfg.httpShouldSetCookies = false
    let session = URLSession(configuration: cfg)
    defer { session.finishTasksAndInvalidate() }
    do {
      let (data, resp) = try await session.data(for: req)
      guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
        return cache.withLock { $0.nodes }
      }
      let manifest = try JSONDecoder().decode(PoolManifest.self, from: data)
      let valid = (manifest.nodes ?? []).filter { Self.isValidHostTemplate($0.host_template) }
      if !valid.isEmpty {
        cache.withLock {
          $0.nodes = valid
          $0.fetchedAt = Date()
        }
        return valid
      }
    } catch {}
    return cache.withLock { $0.nodes }
  }

  /// Concurrently probes sibling Modex relay nodes for the same `sid` and returns the fastest
  /// node whose `/healthz` matches `expectedGatewayID` (preventing cross-host mixups).
  func resolveActiveRelayURL(failedURL: String, expectedGatewayID: String?) async -> String? {
    guard Self.isOfficialRelayHost(failedURL),
      let sid = Self.extractSID(from: failedURL),
      let pinnedGatewayID = expectedGatewayID?.trimmingCharacters(in: .whitespacesAndNewlines),
      !pinnedGatewayID.isEmpty
    else { return nil }

    let key = failedURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
      + "|" + pinnedGatewayID
    let task: Task<String?, Never> = inFlight.withLock { map in
      if let existing = map[key] { return existing }
      let created = Task<String?, Never> { [self] in
        await self.performResolve(failedURL: failedURL, sid: sid, expectedGatewayID: pinnedGatewayID)
      }
      map[key] = created
      return created
    }
    let res = await task.value
    inFlight.withLock { map in
      if map[key] == task { map.removeValue(forKey: key) }
    }
    return res
  }

  private func performResolve(failedURL: String, sid: String, expectedGatewayID: String) async -> String? {
    let failedClean = failedURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
    var seen: Set<String> = [failedClean]

    let nodes = await fetchPoolNodes(forceRefresh: false)
    let firstWave = Self.expand(nodes: nodes, sid: sid, seen: &seen)
    if let best = await Self.probeFastest(candidates: firstWave, expectedGatewayID: expectedGatewayID) {
      return best
    }
    let refreshed = await fetchPoolNodes(forceRefresh: true)
    let secondWave = Self.expand(nodes: refreshed, sid: sid, seen: &seen)
    return await Self.probeFastest(candidates: secondWave, expectedGatewayID: expectedGatewayID)
  }

  static func isValidHostTemplate(_ raw: String) -> Bool {
    let t = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard t.contains("{sid}"), !t.contains("/"), !t.contains("@"), !t.contains(":"),
      !t.contains("?"), !t.contains("#")
    else { return false }
    let sample = t.replacingOccurrences(of: "{sid}", with: "a1b2c3d4")
    return isOfficialRelayHost(sample) && isValidRelayURL("https://" + sample)
  }

  static func matchesPinnedGatewayHealth(
    status: String?, e2ee: Bool?, gatewayID: String?, expectedGatewayID: String?
  ) -> Bool {
    guard status == "ok", e2ee == true,
      let expected = expectedGatewayID?.trimmingCharacters(in: .whitespacesAndNewlines),
      !expected.isEmpty,
      let actual = gatewayID?.trimmingCharacters(in: .whitespacesAndNewlines),
      actual == expected
    else { return false }
    return true
  }

  private static func expand(nodes: [PoolNode], sid: String, seen: inout Set<String>) -> [String] {
    var out: [String] = []
    for n in nodes where isValidHostTemplate(n.host_template) {
      let host = n.host_template.replacingOccurrences(of: "{sid}", with: sid).lowercased()
      let candidate = "https://" + host
      if isOfficialRelayHost(candidate), isValidRelayURL(candidate), seen.insert(candidate).inserted {
        out.append(candidate)
      }
    }
    return out
  }

  /// Races candidate probes concurrently and returns immediately on the first verified healthy match,
  /// cancelling remaining slow/dead candidates (matching `LANProbePolicy.runPass`).
  static func probeFirstHealthy(
    candidates: [String],
    expectedGatewayID: String?,
    probe: @escaping @Sendable (String, String) async -> Bool
  ) async -> String? {
    guard !candidates.isEmpty,
      let expected = expectedGatewayID?.trimmingCharacters(in: .whitespacesAndNewlines),
      !expected.isEmpty
    else { return nil }
    return await withTaskGroup(of: String?.self) { group in
      for base in candidates {
        group.addTask {
          guard !Task.isCancelled else { return nil }
          return await probe(base, expected) ? base : nil
        }
      }
      for await hit in group {
        if let hit {
          group.cancelAll()
          return hit
        }
      }
      return nil
    }
  }

  static func verifyHealthResponse(
    data: Data, response: URLResponse, baseURL: String, expectedGatewayID: String?
  ) -> Bool {
    guard (response as? HTTPURLResponse)?.statusCode == 200,
      let health = try? JSONDecoder().decode(HealthReply.self, from: data),
      matchesPinnedGatewayHealth(
        status: health.status, e2ee: health.e2ee,
        gatewayID: health.gateway_id, expectedGatewayID: expectedGatewayID)
    else { return false }
    ModexE2EE.shared.recordServerCapabilities(
      from: response, hostOrURL: baseURL, gatewayID: expectedGatewayID, healthEnc: health.enc)
    return true
  }

  private static func probeFastest(candidates: [String], expectedGatewayID: String?) async -> String? {
    guard !candidates.isEmpty,
      let expected = expectedGatewayID?.trimmingCharacters(in: .whitespacesAndNewlines),
      !expected.isEmpty
    else { return nil }
    let cfg = URLSessionConfiguration.ephemeral
    cfg.timeoutIntervalForRequest = 3.5
    cfg.timeoutIntervalForResource = 4.0
    cfg.urlCache = nil
    cfg.httpShouldSetCookies = false
    let session = URLSession(configuration: cfg)
    defer { session.invalidateAndCancel() }

    return await probeFirstHealthy(candidates: candidates, expectedGatewayID: expected) {
      base, pinned in
      guard let url = URL(string: base + "/healthz") else { return false }
      do {
        let (data, resp) = try await session.data(from: url)
        return verifyHealthResponse(
          data: data, response: resp, baseURL: base, expectedGatewayID: pinned)
      } catch {
        return false
      }
    }
  }
}
