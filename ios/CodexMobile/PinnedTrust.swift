import CryptoKit
import Foundation
import Security

/// Unified pinned TLS 1.3 trust evaluator shared by RPC, SSE streams, attachment uploads,
/// and realtime voice connections.
///
/// Enforces exact leaf-certificate DER SHA-256 pinning, self-signed anchor-only trust,
/// validity period, and X.509 signature checks. For canonical RFC 1918 private IPv4 targets
/// (`Host.lan`), relaxes IP SAN hostname matching so DHCP/network switches do not break
/// already-pinned pairings. Non-private hosts retain strict SSL hostname verification.
nonisolated enum ModexPinnedTrust {
  static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
    let a = Array(lhs.utf8)
    let b = Array(rhs.utf8)
    guard a.count == b.count, !a.isEmpty else { return false }
    var diff: UInt8 = 0
    for i in 0..<a.count {
      diff |= a[i] ^ b[i]
    }
    return diff == 0
  }

  static func sha256Hex(of certificate: SecCertificate) -> String {
    SHA256.hash(data: SecCertificateCopyData(certificate) as Data)
      .map { String(format: "%02x", $0) }
      .joined()
  }

  static func evaluate(trust: SecTrust, host: String, fingerprint: String) -> Bool {
    guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
      let leaf = chain.first,
      constantTimeEquals(sha256Hex(of: leaf), fingerprint),
      SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess,
      SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess
    else {
      return false
    }
    if Host.lan(host) {
      let policy = SecPolicyCreateSSL(true, nil)
      guard SecTrustSetPolicies(trust, policy) == errSecSuccess else {
        return false
      }
    }
    return SecTrustEvaluateWithError(trust, nil)
  }

  static func handleChallenge(
    _ challenge: URLAuthenticationChallenge,
    fingerprint: String,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      let trust = challenge.protectionSpace.serverTrust,
      evaluate(
        trust: trust,
        host: challenge.protectionSpace.host,
        fingerprint: fingerprint
      )
    else {
      completionHandler(.cancelAuthenticationChallenge, nil)
      return
    }
    completionHandler(.useCredential, URLCredential(trust: trust))
  }
}
