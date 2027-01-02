// Native, offline checks. Build with Pairing.swift and QRImageDecoder.swift as
// described in CONTRIBUTING.md. Never read the clipboard, Keychain or network.
import CoreImage
import CryptoKit
import Foundation
import Security

@main
struct PairingChecks {
  static let fingerprint = String(repeating: "a", count: 64)
  static let key = String(repeating: "A", count: 43)
  static let link =
    "codexmobile://pair?fp=\(fingerprint)&h=10.0.0.1%2C10.0.0.2&k=\(key)&p=47357&v=1"
  static let other = link.replacingOccurrences(of: "47357", with: "47358")

  static func main() async throws {
    let (host, invite) = try Host.parse(link)
    precondition(host.addresses == ["10.0.0.1", "10.0.0.2"] && host.port == 47357)
    precondition(invite == key && host.pin == fingerprint)
    precondition(Host.pastedLink(["Private invitation\r\n\(link)\r\n"]) == link)
    precondition(Host.pastedLink([link, link]) == nil)
    precondition(Host.pastedLink([link + "\n" + other]) == nil)
    for invalid in [
      link + "&p=1234", link + "&%6B=abc", link + "#fragment",
      link.replacingOccurrences(of: "10.0.0.1", with: "203.0.113.1"),
      link.replacingOccurrences(of: "47357", with: "443"),
      link.replacingOccurrences(of: "pair?", with: "other@pair?"),
      link.replacingOccurrences(of: "&p", with: "%0A&p"),
    ] {
      precondition((try? Host.parse(invalid)) == nil && Host.pastedLink([invalid]) == nil)
    }
    try profiles(host)
    try await addresses(host)
    try await e2eeAndV2Checks()
    try pinnedTrustAndLANHeaderChecks()
    pictures()
    print("Pairing checks passed")
  }

  static func e2eeAndV2Checks() async throws {
    let (gwPriv, gwPub) = ModexE2EE.generateEphemeralKeyPair()
    let relayURL = "https://r-a1b2c3d4.hk1.modex.page"
    let encodedRelay = "https%3A%2F%2Fr-a1b2c3d4.hk1.modex.page"
    let v2WithLan =
      "codexmobile://pair?v=2&h=10.0.0.1&p=47357&fp=\(fingerprint)&k=\(key)&r=\(encodedRelay)&pk=\(gwPub)"
    let (h2, c2) = try Host.parse(v2WithLan)
    precondition(c2 == key && h2.addresses == ["10.0.0.1"] && h2.relayURL == relayURL && h2.e2eePub == gwPub)
    precondition(h2.expectedGatewayID?.hasPrefix("gw_") == true)

    let v2RemoteOnly =
      "codexmobile://pair?v=2&p=47357&fp=\(fingerprint)&k=\(key)&r=\(encodedRelay)&pk=\(gwPub)"
    let (hRemote, _) = try Host.parse(v2RemoteOnly)
    precondition(hRemote.addresses.isEmpty && hRemote.displayEndpoint == "r-a1b2c3d4.hk1.modex.page")

    // Reject private/non-https relay URL or bad pk on v=2
    let badRelay = v2RemoteOnly.replacingOccurrences(of: encodedRelay, with: "http%3A%2F%2F10.0.0.1")
    precondition((try? Host.parse(badRelay)) == nil)
    let badPK = v2RemoteOnly.replacingOccurrences(of: gwPub, with: "not-a-pubkey")
    precondition((try? Host.parse(badPK)) == nil)

    // ECDH + PairKey + DeviceKey + AES-GCM round-trip
    let (cliPriv, cliPub, envData) = try ModexE2EE.encryptPairEnvelope(
      code: key, name: "iPhone", gatewayPubB64: gwPub)
    let gwShared = try ModexE2EE.sharedSecret(privateKey: gwPriv, peerPubB64: cliPub)
    let cliShared = try ModexE2EE.sharedSecret(privateKey: cliPriv, peerPubB64: gwPub)
    precondition(gwShared == cliShared)
    let salt = Data(repeating: 0x42, count: 16)
    let devKey = ModexE2EE.deriveDeviceKey(sharedSecret: cliShared, salt: salt, deviceID: "dev1")
    precondition(devKey.count == 32 && !envData.isEmpty)
    let plain = Data("hello-modex-stream".utf8)
    let enc = try ModexE2EE.encrypt(
      key: devKey, plaintext: Data([0x00]) + plain,
      aad: ModexE2EE.frameSeqAAD(deviceID: "dev1", direction: "stream-s2c", seq: 0))
    let dec = try ModexE2EE.decryptStreamEventLine(
      b64Frame: ModexE2EE.base64URLEncode(enc), deviceID: "dev1", key: devKey, seq: 0)
    precondition(dec == plain)
    precondition(RelayPoolResolver.extractSID(from: relayURL) == "a1b2c3d4")

    // S1: Clock-skew parser safety (no Double->Int64 overflow trap, strict JSON integer) & bounds
    let now = Date(timeIntervalSince1970: 1_767_312_000)
    let nowMs = ModexE2EE.currentTimestampMs(now: now)
    let validSkewBody = Data("{\"error\":\"e2ee_replay_clock_skew\",\"server_ts_ms\":\(nowMs + 600_000)}".utf8)
    precondition(
      ModexE2EE.parseClockSkewServerTimestamp(statusCode: 401, data: validSkewBody) == nowMs + 600_000)
    precondition(
      ModexE2EE.parseClockSkewServerTimestamp(statusCode: 200, data: validSkewBody) == nil)
    precondition(
      ModexE2EE.parseClockSkewServerTimestamp(
        statusCode: 401,
        data: Data("{\"error\":\"e2ee_unknown_device\",\"server_ts_ms\":\(nowMs)}".utf8)) == nil)
    precondition(
      ModexE2EE.parseClockSkewServerTimestamp(
        statusCode: 401,
        data: Data("{\"error\":\"e2ee_replay_clock_skew\",\"server_ts_ms\":1e30}".utf8)) == nil)
    precondition(
      ModexE2EE.parseClockSkewServerTimestamp(
        statusCode: 401,
        data: Data("{\"error\":\"e2ee_replay_clock_skew\",\"server_ts_ms\":true}".utf8)) == nil)
    precondition(
      ModexE2EE.parseClockSkewServerTimestamp(
        statusCode: 401,
        data: Data("{\"error\":\"e2ee_replay_clock_skew\",\"server_ts_ms\":0}".utf8)) == nil)

    precondition(
      ModexE2EE.validatedClockOffsetMs(serverTsMs: nowMs + 600_000, localMs: nowMs) == 600_000)
    precondition(
      ModexE2EE.validatedClockOffsetMs(serverTsMs: nowMs - 600_000, localMs: nowMs) == -600_000)
    precondition(ModexE2EE.validatedClockOffsetMs(serverTsMs: 1, localMs: nowMs) == nil)
    precondition(
      ModexE2EE.validatedClockOffsetMs(
        serverTsMs: nowMs + ModexE2EE.maxClockSkewMs + 1, localMs: nowMs) == nil)
    precondition(
      ModexE2EE.validatedClockOffsetMs(
        serverTsMs: nowMs - ModexE2EE.maxClockSkewMs - 1, localMs: nowMs) == nil)

    let skewHost = "r-a1b2c3d4.hk1.modex.page"
    ModexE2EE.shared.clearClockSkew(forHost: skewHost)
    precondition(!ModexE2EE.shared.recordClockSkew(host: skewHost, serverTsMs: 1, now: now))
    precondition(
      !ModexE2EE.shared.recordClockSkew(
        host: skewHost, serverTsMs: nowMs + 2 * 3_600_000, now: now))
    precondition(ModexE2EE.shared.adjustedTimestampMs(forHost: skewHost, now: now) == nowMs)
    precondition(
      ModexE2EE.shared.recordClockSkew(host: skewHost, serverTsMs: nowMs + 420_000, now: now))
    precondition(
      ModexE2EE.shared.adjustedTimestampMs(forHost: skewHost, now: now) == nowMs + 420_000)
    ModexE2EE.shared.clearClockSkew(forHost: skewHost)

    // Bounded clockOffsets map (<= maxClockOffsetEntries)
    for i in 0..<(ModexE2EE.maxClockOffsetEntries + 16) {
      let h = "r-000000\(String(format: "%02x", i)).hk1.modex.page"
      let t = now.addingTimeInterval(TimeInterval(i))
      precondition(ModexE2EE.shared.recordValidatedClockOffset(host: h, offsetMs: 1000, now: t))
    }
    precondition(ModexE2EE.shared.clockOffsetEntryCount() <= ModexE2EE.maxClockOffsetEntries)
    for i in 0..<(ModexE2EE.maxClockOffsetEntries + 16) {
      ModexE2EE.shared.clearClockSkew(forHost: "r-000000\(String(format: "%02x", i)).hk1.modex.page")
    }

    // timestampOverrideMs encrypts the probe timestamp without mutating clockOffsets
    let overrideTs = nowMs + 360_000
    let probeReq = try ModexE2EE.shared.buildEncryptedRPCRequest(
      relayBaseURL: relayURL, deviceID: "dev1", key: devKey, token: key,
      path: "state", method: "GET", body: nil, grantVersion: nil,
      timestampOverrideMs: overrideTs)
    let rawOuter = probeReq.httpBody!
    let decReq = try ModexE2EE.decrypt(
      key: devKey, frame: rawOuter, aad: ModexE2EE.frameAAD(deviceID: "dev1", direction: "c2s"))
    precondition(decReq.first == 0x01 && decReq.count >= 5)
    let reqMetaLen = (Int(decReq[1]) << 24) | (Int(decReq[2]) << 16) | (Int(decReq[3]) << 8) | Int(decReq[4])
    struct ReqMetaCheck: Decodable { let ts: Int64 }
    let reqMeta = try JSONDecoder().decode(
      ReqMetaCheck.self, from: decReq.subdata(in: 5..<(5 + reqMetaLen)))
    precondition(reqMeta.ts == overrideTs)
    precondition(ModexE2EE.shared.adjustedTimestampMs(forHost: skewHost, now: now) == nowMs)

    // unwrapRPCResponse rejects oversized metaLen cleanly
    let badBinResp = Data([0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0x7B, 0x7D])
    let badEncResp = try ModexE2EE.encrypt(
      key: devKey, plaintext: badBinResp, aad: ModexE2EE.frameAAD(deviceID: "dev1", direction: "s2c"))
    do {
      _ = try ModexE2EE.shared.unwrapRPCResponse(encData: badEncResp, deviceID: "dev1", key: devKey)
      preconditionFailure("Malformed metaLen must throw invalidEnvelope")
    } catch ModexE2EEError.invalidEnvelope {}

    // S4: RelayPoolResolver official-host template validation & fail-closed gateway_id pinning
    precondition(RelayPoolResolver.isValidHostTemplate("r-{sid}.hk1.modex.page"))
    precondition(RelayPoolResolver.isValidHostTemplate("r-{sid}.us1.modex.page"))
    for badTemplate in [
      "r-{sid}.evil.com",
      "r-{sid}.modex.page.evil.com",
      "r-{sid}.hk1.modex.page/path",
      "user@r-{sid}.hk1.modex.page",
      "r-{sid}.hk1.modex.page:443",
      "hk1.modex.page",
    ] {
      precondition(!RelayPoolResolver.isValidHostTemplate(badTemplate))
    }
    precondition(
      RelayPoolResolver.matchesPinnedGatewayHealth(
        status: "ok", e2ee: true, gatewayID: "gw_abc123", expectedGatewayID: "gw_abc123"))
    precondition(
      !RelayPoolResolver.matchesPinnedGatewayHealth(
        status: "ok", e2ee: true, gatewayID: "gw_abc123", expectedGatewayID: nil))
    precondition(
      !RelayPoolResolver.matchesPinnedGatewayHealth(
        status: "ok", e2ee: true, gatewayID: "gw_abc123", expectedGatewayID: ""))
    precondition(
      !RelayPoolResolver.matchesPinnedGatewayHealth(
        status: "ok", e2ee: true, gatewayID: "gw_other", expectedGatewayID: "gw_abc123"))
    precondition(
      !RelayPoolResolver.matchesPinnedGatewayHealth(
        status: "ok", e2ee: false, gatewayID: "gw_abc123", expectedGatewayID: "gw_abc123"))
    let unpinnedNil = await RelayPoolResolver.shared.resolveActiveRelayURL(
      failedURL: relayURL, expectedGatewayID: nil)
    precondition(unpinnedNil == nil)
    let unpinnedEmpty = await RelayPoolResolver.shared.resolveActiveRelayURL(
      failedURL: relayURL, expectedGatewayID: "   ")
    precondition(unpinnedEmpty == nil)

    // P4: probeFirstHealthy returns immediately on first verified winner & cancels slow/dead peers
    let fastNode = "https://r-a1b2c3d4.hk1.modex.page"
    let deadNode = "https://r-a1b2c3d4.us1.modex.page"
    let probeStart = ProcessInfo.processInfo.systemUptime
    let firstWinner = await RelayPoolResolver.probeFirstHealthy(
      candidates: [deadNode, fastNode],
      expectedGatewayID: "gw_abc123"
    ) { candidate, pinned in
      precondition(pinned == "gw_abc123")
      if candidate == fastNode {
        try? await Task.sleep(for: .milliseconds(20))
        return true
      }
      try? await Task.sleep(for: .seconds(5))
      return true
    }
    let elapsed = ProcessInfo.processInfo.systemUptime - probeStart
    precondition(firstWinner == fastNode)
    precondition(elapsed < 1.5, "Fast healthy relay must not wait for dead peer timeout: \(elapsed)s")
    let unpinnedProbe = await RelayPoolResolver.probeFirstHealthy(
      candidates: [fastNode], expectedGatewayID: nil
    ) { _, _ in
      preconditionFailure("probe must not execute when expectedGatewayID is nil")
    }
    precondition(unpinnedProbe == nil)
  }

  static func pinnedTrustAndLANHeaderChecks() throws {
    // 1. Parse X-Modex-LAN-Addresses header: private IPv4 only, deduped, capped at 6.
    let parsed = ModexE2EE.parseLANAddressesHeader(
      " 10.10.20.50 , 127.0.0.1, 8.8.8.8, 100.64.1.2, 192.168.50.88, 10.10.20.50, 172.16.0.1, 172.31.255.1, 10.0.0.2, 10.0.0.3, 10.0.0.4"
    )
    precondition(
      parsed == ["10.10.20.50", "192.168.50.88", "172.16.0.1", "172.31.255.1", "10.0.0.2", "10.0.0.3"]
    )
    precondition(ModexE2EE.parseLANAddressesHeader("127.0.0.1,203.0.113.5,invalid").isEmpty)
    precondition(ModexE2EE.parseLANAddressesHeader(nil).isEmpty)

    // 2. ModexE2EE.latestDevice merges hot-updated LAN addresses while preserving relay URL.
    let initialHost = Host(
      addresses: ["192.168.1.10"], port: 47357, pin: fingerprint,
      relayURL: "https://r-a1b2c3d4.hk1.modex.page")
    let initialDev = Device(host: initialHost, token: key, name: "Mac", id: "dev-hot-lan")
    var updatedDev = initialDev
    updatedDev.host.addresses = ["10.10.20.50", "192.168.50.88"]
    ModexE2EE.shared.updateDevice(updatedDev)
    let merged = ModexE2EE.shared.latestDevice(initialDev)
    precondition(merged.host.addresses == ["10.10.20.50", "192.168.50.88"])
    precondition(merged.host.relayURL == "https://r-a1b2c3d4.hk1.modex.page")
    ModexE2EE.shared.forgetDevice(initialDev.id)

    // 3. Real Security.framework evaluation: self-signed P-256 cert with SAN=192.168.1.10.
    let certDER = try makeSelfSignedP256CertDER(sanIPv4: [192, 168, 1, 10])
    guard let cert = SecCertificateCreateWithData(nil, certDER as CFData) else {
      preconditionFailure("Failed to construct test SecCertificate")
    }
    let pin = ModexPinnedTrust.sha256Hex(of: cert)
    let wrongPin = String(repeating: "0", count: 64)

    func eval(host: String, expectedPin: String) -> Bool {
      var trust: SecTrust?
      let policy = SecPolicyCreateSSL(true, host as CFString)
      precondition(
        SecTrustCreateWithCertificates([cert] as CFArray, policy, &trust) == errSecSuccess)
      guard let trust else { preconditionFailure("Missing SecTrust") }
      return ModexPinnedTrust.evaluate(trust: trust, host: host, fingerprint: expectedPin)
    }

    // Original SAN IP matches
    precondition(eval(host: "192.168.1.10", expectedPin: pin))
    // New RFC 1918 IP (not in SAN) succeeds when exact leaf SHA-256 pin matches
    precondition(eval(host: "10.10.20.50", expectedPin: pin))
    precondition(eval(host: "172.16.8.9", expectedPin: pin))
    // Wrong pin ALWAYS fails, even for matching or private IPs
    precondition(!eval(host: "192.168.1.10", expectedPin: wrongPin))
    precondition(!eval(host: "10.10.20.50", expectedPin: wrongPin))
    // Non-private hosts (DNS names, public IPs, loopback not in SAN) still enforce strict SAN
    precondition(!eval(host: "wrong.test", expectedPin: pin))
    precondition(!eval(host: "203.0.113.5", expectedPin: pin))
    precondition(!eval(host: "127.0.0.1", expectedPin: pin))
  }

  /// Builds an ephemeral, valid self-signed X.509 v3 ECDSA P-256 certificate in memory
  /// matching `host/cmd/cmgateway/pair.go` (DigitalSignature, ServerAuth, codex-mobile.local + IP SAN).
  private static func makeSelfSignedP256CertDER(sanIPv4: [UInt8]) throws -> Data {
    func derLen(_ n: Int) -> [UInt8] {
      if n < 0x80 { return [UInt8(n)] }
      if n < 0x100 { return [0x81, UInt8(n)] }
      return [0x82, UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)]
    }
    func der(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
      [tag] + derLen(content.count) + content
    }
    func seq(_ items: [[UInt8]]) -> [UInt8] { der(0x30, items.flatMap { $0 }) }
    func set(_ items: [[UInt8]]) -> [UInt8] { der(0x31, items.flatMap { $0 }) }
    func oid(_ bytes: [UInt8]) -> [UInt8] { der(0x06, bytes) }
    func utf8(_ s: String) -> [UInt8] { der(0x0C, Array(s.utf8)) }
    func bitString(_ bytes: [UInt8]) -> [UInt8] { der(0x03, [0x00] + bytes) }
    func octets(_ bytes: [UInt8]) -> [UInt8] { der(0x04, bytes) }
    func utcTime(_ date: Date) -> [UInt8] {
      let fmt = DateFormatter()
      fmt.calendar = Calendar(identifier: .gregorian)
      fmt.locale = Locale(identifier: "en_US_POSIX")
      fmt.timeZone = TimeZone(secondsFromGMT: 0)
      fmt.dateFormat = "yyMMddHHmmss'Z'"
      return der(0x17, Array(fmt.string(from: date).utf8))
    }

    let signingKey = P256.Signing.PrivateKey()
    let pubX963 = Array(signingKey.publicKey.x963Representation)  // 65B 0x04 || X || Y

    let oidECDSASHA256 = oid([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02])
    let oidECPublicKey = oid([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01])
    let oidPrime256v1 = oid([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07])
    let oidCN = oid([0x55, 0x04, 0x03])
    let oidKeyUsage = oid([0x55, 0x1D, 0x0F])
    let oidBasicConstraints = oid([0x55, 0x1D, 0x13])
    let oidExtKeyUsage = oid([0x55, 0x1D, 0x25])
    let oidServerAuth = oid([0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01])
    let oidSAN = oid([0x55, 0x1D, 0x11])

    let algID = seq([oidECDSASHA256])
    let name = seq([set([seq([oidCN, utf8("Modex LAN")])])])
    let now = Date()
    let validity = seq([
      utcTime(now.addingTimeInterval(-3600)),
      utcTime(now.addingTimeInterval(86400)),
    ])
    let spki = seq([seq([oidECPublicKey, oidPrime256v1]), bitString(pubX963)])

    let extBasic = seq([oidBasicConstraints, der(0x01, [0xFF]), octets(seq([]))])
    let extKeyUsage = seq([oidKeyUsage, der(0x01, [0xFF]), octets(der(0x03, [0x07, 0x80]))])
    let extEKU = seq([oidExtKeyUsage, octets(seq([oidServerAuth]))])
    let sanSeq = seq([
      der(0x82, Array("codex-mobile.local".utf8)),
      der(0x87, sanIPv4),
    ])
    let extSAN = seq([oidSAN, octets(sanSeq)])
    let extensions = der(0xA3, seq([extBasic, extKeyUsage, extEKU, extSAN]))

    let tbs = seq([
      der(0xA0, der(0x02, [0x02])),  // version v3
      der(0x02, [0x01, 0x23, 0x45, 0x67]),  // serial
      algID,
      name,
      validity,
      name,
      spki,
      extensions,
    ])
    let sigDER = Array(try signingKey.signature(for: Data(tbs)).derRepresentation)
    return Data(seq([tbs, algID, bitString(sigDER)]))
  }

  static func profiles(_ host: Host) throws {
    let encoder = JSONEncoder()
    let original = Device(host: host, token: "test", name: "Mac", id: "one")
    var list = try PairedHosts.decode(encoder.encode(original))
    precondition(list.current == original)
    let newAddress = Host(addresses: ["10.0.0.3"], port: host.port, pin: host.pin)
    do {
      try list.add(Device(host: newAddress, token: "test", name: "Copy", id: "two"))
      preconditionFailure("A new address must not duplicate a paired computer")
    } catch LinkFailure.duplicate {}
    let second = Host(
      addresses: ["10.0.0.4"], port: host.port, pin: String(repeating: "b", count: 64))
    var device = Device(host: second, token: "test", name: "Windows", id: "two")
    device.grantVersion = "temporary"
    try list.add(device)
    let restored = try PairedHosts.decode(encoder.encode(list))
    precondition(restored.activeID == device.id && restored.current?.grantVersion == nil)
    list.remove(device.id)
    precondition(list.current == original)
  }

  static func addresses(_ host: Host) async throws {
    func reply(_ r: URLRequest, _ status: Int) -> (Data, URLResponse) {
      (
        Data(),
        HTTPURLResponse(url: r.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
      )
    }
    for (path, method) in [("pair", "POST"), ("action", "POST"), ("device", "DELETE")] {
      let request = GatewayRequest(
        host: host, path: path, method: method, body: Data("sample".utf8),
        token: "example", grantVersion: "test")
      var sent: [String] = []
      do {
        _ = try await request.send { r in
          sent.append(r.httpMethod!)
          if r.httpMethod == "HEAD" {
            precondition(r.httpBody == nil && r.url?.path == "/v1/state")
            precondition(r.value(forHTTPHeaderField: "Authorization") == nil)
            precondition(r.value(forHTTPHeaderField: "X-Modex-Grant") == nil)
            return reply(r, 401)
          }
          throw URLError(.networkConnectionLost)
        }
        preconditionFailure("A lost response must not be treated as a success")
      } catch LinkFailure.unknown where path != "pair" {
      } catch LinkFailure.pairingUnconfirmed where path == "pair" {}
      precondition(sent == ["HEAD", method], "An ambiguous write reached another address")
      sent = []
      let (_, used) = try await request.send { r in
        sent.append(r.httpMethod!)
        if r.url?.host == host.addresses[0] { throw URLError(.timedOut) }
        return reply(r, r.httpMethod == "HEAD" ? 401 : 200)
      }
      precondition(used == host.addresses[1] && sent == ["HEAD", "HEAD", method])
    }
    let read = GatewayRequest(
      host: host, path: "state", method: "GET", body: nil,
      token: "test", grantVersion: nil)
    let (_, used) = try await read.send { r in
      precondition(r.httpMethod == "GET")
      if r.url?.host == host.addresses[0] { throw URLError(.networkConnectionLost) }
      return reply(r, 200)
    }
    precondition(used == host.addresses[1])
    do {
      _ = try await read.send { r in reply(r, 503) }
      preconditionFailure("503 read must throw serviceUnavailable")
    } catch LinkFailure.serviceUnavailable {}
    let write = GatewayRequest(
      host: host, path: "action", method: "POST", body: Data("{}".utf8),
      token: "test", grantVersion: "v1")
    do {
      _ = try await write.send { r in reply(r, r.httpMethod == "HEAD" ? 401 : 503) }
      preconditionFailure("503 write must stay uncertain (unknown)")
    } catch LinkFailure.unknown {}

    // S6: Malformed persisted port on multi-address write must not crash on URL(string:)!
    let badPortHost = Host(addresses: ["10.0.0.1", "10.0.0.2"], port: -1, pin: fingerprint)
    let badPortWrite = GatewayRequest(
      host: badPortHost, path: "action", method: "POST", body: Data("{}".utf8),
      token: "test", grantVersion: "v1")
    do {
      _ = try await badPortWrite.send { r in reply(r, 200) }
      preconditionFailure("Malformed port must fail as offline without crashing")
    } catch LinkFailure.offline {}
  }

  static func pictures() {
    // Generate nonfunctional invitations entirely in memory. Include both a
    // second Modex invitation and an unrelated web code in our selection tests.
    let web = "https://example.invalid"
    let expected = PairingCode.invitation(link)
    precondition(PairingCode.select([web, link, link]) == expected)
    precondition(PairingCode.select([other, link]) == .multiple)
    precondition(QRImageDecoder.decode(Data([0, 1])) == .unreadable)
    let context = CIContext(options: [.useSoftwareRenderer: true])
    func qr(_ text: String, x: CGFloat = 90, y: CGFloat = 90) -> CIImage {
      let filter = CIFilter(
        name: "CIQRCodeGenerator",
        parameters: [
          "inputMessage": Data(text.utf8), "inputCorrectionLevel": "M",
        ])!
      let scale: CGFloat = text == web ? 14 : 7
      return filter.outputImage!.transformed(by: .init(scaleX: scale, y: scale))
        .transformed(by: .init(translationX: x, y: y))
    }
    func check(
      _ items: [CIImage], _ result: PairingCode, width: Int = 730, height: Int = 730,
      dark: Bool = false
    ) {
      let box = CGRect(x: 0, y: 0, width: width, height: height)
      var page = CIImage(color: .white).cropped(to: box)
      for image in items { page = image.composited(over: page) }
      if dark { page = page.applyingFilter("CIColorInvert") }
      let bytes = context.pngRepresentation(
        of: page, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())!
      precondition(QRImageDecoder.decode(bytes) == result)
    }
    check([qr(link)], expected)
    check([qr(link)], expected, dark: true)
    check([qr(link, x: 310, y: 2180)], expected, width: 1180, height: 3000)
    check([qr(web)], .unrelated)
    check([qr(link), qr(web, x: 830)], expected, width: 1480)
    check([qr(link), qr(other, x: 820)], .multiple, width: 1480)
    check([], .missing)
  }
}
