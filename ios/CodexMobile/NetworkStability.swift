import Foundation

/// Consecutive-failure debouncer for background `/v1/state` polling on iOS.
///
/// Mirrors Android `OfflinePollDebouncer`: once a snapshot is already loaded and no offline
/// banner is currently visible, a single transient `LinkFailure.offline` during background
/// polling is suppressed and re-checked quickly before surfacing the orange warning banner.
/// Initial connections, manual pull-to-refresh/reconnect, and non-transient failures
/// (revoked/denied/certificate/server errors) always surface immediately.
struct PollOfflineDebouncer: Sendable {
  static let defaultThreshold = 2
  static let defaultHomeIntervalSeconds = 6
  static let defaultHomeErrorIntervalSeconds = 4
  static let defaultHomeConfirmIntervalSeconds = 2
  static let defaultChatIntervalSeconds = 20
  static let defaultChatConfirmIntervalSeconds = 3

  let threshold: Int
  private(set) var consecutiveOfflineFailures: Int = 0

  init(threshold: Int = Self.defaultThreshold) {
    precondition(threshold >= 1, "threshold must be >= 1")
    self.threshold = threshold
  }

  var isPendingConfirmation: Bool {
    consecutiveOfflineFailures > 0 && consecutiveOfflineFailures < threshold
  }

  mutating func recordSuccess() {
    consecutiveOfflineFailures = 0
  }

  mutating func reset() {
    consecutiveOfflineFailures = 0
  }

  /// Returns `true` if the failure should be surfaced to the user (`message`), or `false` if this
  /// transient offline failure is being debounced pending quick confirmation.
  mutating func recordFailure(
    isTransientOffline: Bool,
    hasActiveSession: Bool,
    currentlyShowingIssue: Bool,
    manual: Bool
  ) -> Bool {
    guard isTransientOffline else {
      consecutiveOfflineFailures = 0
      return true
    }
    if manual || !hasActiveSession || currentlyShowingIssue {
      consecutiveOfflineFailures = max(consecutiveOfflineFailures + 1, threshold)
      return true
    }
    consecutiveOfflineFailures += 1
    return consecutiveOfflineFailures >= threshold
  }

  func nextPollIntervalSeconds(inChat: Bool, hasError: Bool) -> Int {
    if isPendingConfirmation {
      return inChat ? Self.defaultChatConfirmIntervalSeconds : Self.defaultHomeConfirmIntervalSeconds
    }
    if inChat {
      return Self.defaultChatIntervalSeconds
    }
    return hasError ? Self.defaultHomeErrorIntervalSeconds : Self.defaultHomeIntervalSeconds
  }
}

enum LANProbeOutcome: Equatable, Sendable {
  case reachable
  case timeout
  case transientError
  case definiteUnreachable
  case certificateError
}

/// High-jitter resilient LAN reachability probe orchestration matching Android `LanProbePolicy`.
///
/// Cold TLS 1.3 + HTTP HEAD `/v1/state` requires 3 RTTs (TCP + TLS 1.3 + HEAD). Under ~1 s
/// Wi-Fi / VPN jitter, the previous 1.8 s request / 2.5 s resource timeout caused false LAN
/// negative-cache entries. Concurrent probing with 2.6 s request / 4.0 s resource limits absorbs
/// ~1 s RTT jitter while bounding blackholed offline failover to <= 2.6 s across all IPs.
enum LANProbePolicy {
  static let requestTimeout: TimeInterval = 2.6
  static let resourceTimeout: TimeInterval = 4.0
  static let retryRequestTimeout: TimeInterval = 1.8
  static let retryResourceTimeout: TimeInterval = 2.8
  static let retryBackoffNanoseconds: UInt64 = 150_000_000
  static let recentLANWindow: TimeInterval = 60.0

  static func classify(_ error: URLError) -> LANProbeOutcome {
    switch error.code {
    case .serverCertificateUntrusted,
      .secureConnectionFailed,
      .serverCertificateHasBadDate,
      .serverCertificateNotYetValid,
      .serverCertificateHasUnknownRoot,
      .clientCertificateRejected:
      return .certificateError
    case .timedOut:
      return .timeout
    case .cannotFindHost,
      .notConnectedToInternet,
      .cannotConnectToHost,
      .dnsLookupFailed,
      .dataNotAllowed,
      .internationalRoamingOff,
      .cancelled:
      return .definiteUnreachable
    default:
      return .transientError
    }
  }

  static func probeCandidates(
    _ candidates: [String],
    preferRetryOnTimeout: Bool,
    retryBackoffNanoseconds: UInt64 = Self.retryBackoffNanoseconds,
    probeAttempt: @escaping @Sendable (String, Bool) async -> LANProbeOutcome
  ) async -> String? {
    guard !candidates.isEmpty else { return nil }

    let firstPass = await runPass(candidates, isRetry: false, probeAttempt: probeAttempt)
    if let winner = firstPass.winner { return winner }

    let transientIPs = candidates.filter { firstPass.outcomes[$0] == .transientError }
    let timeoutIPs = candidates.filter { firstPass.outcomes[$0] == .timeout }
    let retryTargets: [String]
    if !transientIPs.isEmpty {
      retryTargets = transientIPs
    } else if preferRetryOnTimeout && !timeoutIPs.isEmpty {
      retryTargets = timeoutIPs
    } else {
      retryTargets = []
    }
    guard !retryTargets.isEmpty else { return nil }

    if retryBackoffNanoseconds > 0 {
      try? await Task.sleep(nanoseconds: retryBackoffNanoseconds)
      guard !Task.isCancelled else { return nil }
    }
    let retryPass = await runPass(retryTargets, isRetry: true, probeAttempt: probeAttempt)
    return retryPass.winner
  }

  private static func runPass(
    _ candidates: [String],
    isRetry: Bool,
    probeAttempt: @escaping @Sendable (String, Bool) async -> LANProbeOutcome
  ) async -> (winner: String?, outcomes: [String: LANProbeOutcome]) {
    if candidates.count == 1, let only = candidates.first {
      let outcome = await probeAttempt(only, isRetry)
      return (outcome == .reachable ? only : nil, [only: outcome])
    }
    return await withTaskGroup(of: (String, LANProbeOutcome).self) { group in
      for ip in candidates {
        group.addTask {
          let outcome = await probeAttempt(ip, isRetry)
          return (ip, outcome)
        }
      }
      var outcomes: [String: LANProbeOutcome] = [:]
      var winner: String?
      for await (ip, outcome) in group {
        outcomes[ip] = outcome
        if outcome == .reachable && winner == nil {
          winner = ip
          group.cancelAll()
          break
        }
      }
      return (winner, outcomes)
    }
  }
}
