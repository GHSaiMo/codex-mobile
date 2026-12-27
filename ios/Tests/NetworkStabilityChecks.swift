// Offline checks for PollOfflineDebouncer & LANProbePolicy (high-jitter LAN probing and
// consecutive-failure polling debounce). Build & run with NetworkStability.swift.
import Foundation

private final class CounterBox: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0

  @discardableResult
  func increment() -> Int {
    lock.lock()
    defer { lock.unlock() }
    value += 1
    return value
  }

  var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}

@main
struct NetworkStabilityChecks {
  static func main() async {
    checkPollDebouncerTransitions()
    checkPollDebouncerBypassRules()
    checkLANProbeClassification()
    await checkLANProbeConcurrencyAndCancellation()
    await checkLANProbeSelectiveRetry()
    print("NetworkStability checks passed")
  }

  static func checkPollDebouncerTransitions() {
    var debouncer = PollOfflineDebouncer()
    precondition(debouncer.nextPollIntervalSeconds(inChat: false, hasError: false) == 6)
    precondition(debouncer.nextPollIntervalSeconds(inChat: true, hasError: false) == 20)
    precondition(!debouncer.isPendingConfirmation)

    // 1st background offline error with existing snapshot is suppressed and shortens confirm delay.
    let first = debouncer.recordFailure(
      isTransientOffline: true,
      hasActiveSession: true,
      currentlyShowingIssue: false,
      manual: false
    )
    precondition(!first)
    precondition(debouncer.consecutiveOfflineFailures == 1)
    precondition(debouncer.isPendingConfirmation)
    precondition(debouncer.nextPollIntervalSeconds(inChat: false, hasError: false) == 2)
    precondition(debouncer.nextPollIntervalSeconds(inChat: true, hasError: false) == 3)

    // Recovery resets state cleanly without surfacing any error.
    debouncer.recordSuccess()
    precondition(debouncer.consecutiveOfflineFailures == 0)
    precondition(!debouncer.isPendingConfirmation)
    precondition(debouncer.nextPollIntervalSeconds(inChat: false, hasError: false) == 6)

    // Two consecutive offline failures surface the banner.
    precondition(
      !debouncer.recordFailure(
        isTransientOffline: true,
        hasActiveSession: true,
        currentlyShowingIssue: false,
        manual: false
      ))
    precondition(
      debouncer.recordFailure(
        isTransientOffline: true,
        hasActiveSession: true,
        currentlyShowingIssue: false,
        manual: false
      ))
    precondition(debouncer.consecutiveOfflineFailures == 2)
    precondition(!debouncer.isPendingConfirmation)
    precondition(debouncer.nextPollIntervalSeconds(inChat: false, hasError: true) == 4)
    precondition(debouncer.nextPollIntervalSeconds(inChat: true, hasError: true) == 20)
  }

  static func checkPollDebouncerBypassRules() {
    var debouncer = PollOfflineDebouncer()

    // Initial connection (no snapshot) surfaces immediately.
    precondition(
      debouncer.recordFailure(
        isTransientOffline: true,
        hasActiveSession: false,
        currentlyShowingIssue: false,
        manual: false
      ))
    debouncer.reset()

    // Manual refresh / reconnect surfaces immediately.
    precondition(
      debouncer.recordFailure(
        isTransientOffline: true,
        hasActiveSession: true,
        currentlyShowingIssue: false,
        manual: true
      ))
    debouncer.reset()

    // Already visible issue remains visible.
    precondition(
      debouncer.recordFailure(
        isTransientOffline: true,
        hasActiveSession: true,
        currentlyShowingIssue: true,
        manual: false
      ))
    debouncer.reset()

    // Non-transient error (e.g. certificate / denied / rejected) surfaces immediately and clears
    // pending transient state.
    precondition(
      !debouncer.recordFailure(
        isTransientOffline: true,
        hasActiveSession: true,
        currentlyShowingIssue: false,
        manual: false
      ))
    precondition(debouncer.isPendingConfirmation)
    precondition(
      debouncer.recordFailure(
        isTransientOffline: false,
        hasActiveSession: true,
        currentlyShowingIssue: false,
        manual: false
      ))
    precondition(debouncer.consecutiveOfflineFailures == 0)
    precondition(!debouncer.isPendingConfirmation)
  }

  static func checkLANProbeClassification() {
    precondition(LANProbePolicy.classify(URLError(.serverCertificateUntrusted)) == .certificateError)
    precondition(LANProbePolicy.classify(URLError(.secureConnectionFailed)) == .certificateError)
    precondition(LANProbePolicy.classify(URLError(.timedOut)) == .timeout)
    precondition(LANProbePolicy.classify(URLError(.cannotFindHost)) == .definiteUnreachable)
    precondition(LANProbePolicy.classify(URLError(.notConnectedToInternet)) == .definiteUnreachable)
    precondition(LANProbePolicy.classify(URLError(.cannotConnectToHost)) == .definiteUnreachable)
    precondition(LANProbePolicy.classify(URLError(.networkConnectionLost)) == .transientError)
    precondition(LANProbePolicy.requestTimeout >= 2.5 && LANProbePolicy.resourceTimeout >= 4.0)
  }

  static func checkLANProbeConcurrencyAndCancellation() async {
    let cancelled = CounterBox()
    let started = ProcessInfo.processInfo.systemUptime
    let winner = await LANProbePolicy.probeCandidates(
      ["192.168.1.10", "192.168.1.20"],
      preferRetryOnTimeout: false,
      retryBackoffNanoseconds: 0
    ) { ip, _ in
      if ip == "192.168.1.10" {
        do {
          try await Task.sleep(nanoseconds: 5_000_000_000)
          return .timeout
        } catch {
          cancelled.increment()
          return .definiteUnreachable
        }
      }
      try? await Task.sleep(nanoseconds: 20_000_000)
      return .reachable
    }
    let elapsed = ProcessInfo.processInfo.systemUptime - started
    precondition(winner == "192.168.1.20")
    precondition(elapsed < 1.0, "Concurrent probe should complete quickly, took \(elapsed)s")
    precondition(cancelled.count == 1)
  }

  static func checkLANProbeSelectiveRetry() async {
    // 1. Recently on LAN + timeout -> retries once and recovers.
    let recentAttempts = CounterBox()
    let recovered = await LANProbePolicy.probeCandidates(
      ["192.168.50.10"],
      preferRetryOnTimeout: true,
      retryBackoffNanoseconds: 1_000_000
    ) { _, isRetry in
      recentAttempts.increment()
      return isRetry ? .reachable : .timeout
    }
    precondition(recovered == "192.168.50.10" && recentAttempts.count == 2)

    // 2. Away from LAN (preferRetryOnTimeout == false) + timeout -> no retry for fast relay failover.
    let remoteAttempts = CounterBox()
    let remote = await LANProbePolicy.probeCandidates(
      ["192.168.50.10"],
      preferRetryOnTimeout: false,
      retryBackoffNanoseconds: 1_000_000
    ) { _, _ in
      remoteAttempts.increment()
      return .timeout
    }
    precondition(remote == nil && remoteAttempts.count == 1)

    // 3. Transient error -> retries once and recovers.
    let transientAttempts = CounterBox()
    let transient = await LANProbePolicy.probeCandidates(
      ["192.168.50.10"],
      preferRetryOnTimeout: false,
      retryBackoffNanoseconds: 1_000_000
    ) { _, isRetry in
      transientAttempts.increment()
      return isRetry ? .reachable : .transientError
    }
    precondition(transient == "192.168.50.10" && transientAttempts.count == 2)

    // 4. Mixed timeout + transient error across multiple IPs:
    //    - Recently on LAN: retries BOTH so the timed-out active LAN IP is never dropped.
    let mixedRetriedTimeoutIP = CounterBox()
    let mixedRecovered = await LANProbePolicy.probeCandidates(
      ["192.168.50.10", "172.20.10.2"],
      preferRetryOnTimeout: true,
      retryBackoffNanoseconds: 1_000_000
    ) { ip, isRetry in
      if !isRetry {
        return ip == "192.168.50.10" ? .timeout : .transientError
      }
      if ip == "192.168.50.10" {
        mixedRetriedTimeoutIP.increment()
        try? await Task.sleep(nanoseconds: 10_000_000)
        return .reachable
      }
      try? await Task.sleep(nanoseconds: 30_000_000)
      return .definiteUnreachable
    }
    precondition(mixedRecovered == "192.168.50.10" && mixedRetriedTimeoutIP.count == 1)

    //    - Away from LAN: retries ONLY the transient IP, never re-probing the timed-out IP.
    let awayTimeoutRetries = CounterBox()
    let awayTransientRetries = CounterBox()
    let awayMixed = await LANProbePolicy.probeCandidates(
      ["192.168.50.10", "172.20.10.2"],
      preferRetryOnTimeout: false,
      retryBackoffNanoseconds: 1_000_000
    ) { ip, isRetry in
      if !isRetry {
        return ip == "192.168.50.10" ? .timeout : .transientError
      }
      if ip == "192.168.50.10" {
        awayTimeoutRetries.increment()
      } else {
        awayTransientRetries.increment()
      }
      return .definiteUnreachable
    }
    precondition(awayMixed == nil && awayTimeoutRetries.count == 0 && awayTransientRetries.count == 1)

    // 5. Definite unreachable or certificate error -> never retries.
    for terminal in [LANProbeOutcome.definiteUnreachable, LANProbeOutcome.certificateError] {
      let attempts = CounterBox()
      let result = await LANProbePolicy.probeCandidates(
        ["192.168.50.10"],
        preferRetryOnTimeout: true,
        retryBackoffNanoseconds: 1_000_000
      ) { _, _ in
        attempts.increment()
        return terminal
      }
      precondition(result == nil && attempts.count == 1)
    }
  }
}
