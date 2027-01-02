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
    try bind1HardeningChecks()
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
    for goodRelay in [
      "https://8.148.25.176:8443",
      "https://8.148.25.176",
      "https://1.1.1.1:443/",
      "https://relay.example.com:8443",
      "https://r-a1b2c3d4.hk1.modex.page",
      "https://relay.xn--fiqs8s:8443",
    ] {
      precondition(RelayPoolResolver.isValidRelayURL(goodRelay), "Expected valid: \(goodRelay)")
    }
    for badRelay in [
      "http://8.148.25.176:8443",
      "https://127.0.0.1:8443",
      "https://10.0.0.1:8443",
      "https://172.16.0.1:8443",
      "https://192.168.1.1:8443",
      "https://100.64.0.1:8443",
      "https://169.254.169.254",
      "https://0.0.0.0:8443",
      "https://192.0.2.1:8443",
      "https://198.51.100.1:8443",
      "https://203.0.113.1:8443",
      "https://198.18.0.1:8443",
      "https://224.0.0.1:8443",
      "https://255.255.255.255:8443",
      "https://08.148.25.176:8443",
      "https://8.148.25.999:8443",
      "https://8.148:8443",
      "https://localhost:8443",
      "https://relay.local:8443",
      "https://relay.internal:8443",
      "https://relay.test:8443",
      "https://8.148.25.176:8443/path",
      "https://user@8.148.25.176:8443",
      "https://8.148.25.176:0",
    ] {
      precondition(!RelayPoolResolver.isValidRelayURL(badRelay), "Expected rejected: \(badRelay)")
    }
    let ipRelayLink =
      "codexmobile://pair?v=2&p=47357&fp=\(fingerprint)&k=\(key)&r=https%3A%2F%2F8.148.25.176%3A8443&pk=\(gwPub)"
    let (ipHost, _) = try Host.parse(ipRelayLink)
    precondition(ipHost.relayURL == "https://8.148.25.176:8443")
    precondition(!RelayPoolResolver.isOfficialRelayHost(ipHost.relayURL ?? ""))
    precondition(RelayPoolResolver.extractSID(from: ipHost.relayURL) == nil)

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

  static func bind1HardeningChecks() throws {
    let devID = "dev-bind1-ios"
    let devKey = Data((0..<32).map { UInt8($0 &+ 0x11) })
    let tok = key

    // 1. Exact byte-for-byte AAD format matching Go host/internal/e2ee/crypto.go
    precondition(
      ModexE2EE.frameBoundAAD(deviceID: " \(devID) ", direction: "s2c", reqID: " req-0001 ")
        == Data("modex-e2ee-v1:\(devID):s2c:req-0001".utf8))
    precondition(
      ModexE2EE.frameBoundSeqAAD(
        deviceID: " \(devID) ", direction: "stream-s2c", reqID: " st-0001 ", seq: 7)
        == Data("modex-e2ee-v1:\(devID):stream-s2c:st-0001:7".utf8))

    // 2. Request ID validation (reject empty, ':', '\r', '\n', '\r\n', '\0')
    precondition(ModexE2EE.isValidBindRequestID("bind1-rpc-req-0001"))
    precondition(ModexE2EE.isValidBindRequestID(ModexE2EE.generateRequestID()))
    for badID in ["", "   ", "bad:req:id", "bad\rid", "bad\nid", "bad\r\nid", "bad\0id"] {
      precondition(!ModexE2EE.isValidBindRequestID(badID), "Must reject invalid reqID: \(badID.debugDescription)")
    }

    // 3. Token parsing accuracy (no substring false positives, case-insensitive exact tokens)
    precondition(ModexE2EE.advertisesBind1(capsHeader: "req-bin2,replay-v1,stream-sse1,bind-v1"))
    precondition(ModexE2EE.advertisesBind1(capsHeader: "req-bin2, BIND-V1 "))
    precondition(!ModexE2EE.advertisesBind1(capsHeader: "req-bin2,replay-v1,stream-sse1"))
    precondition(!ModexE2EE.advertisesBind1(capsHeader: "req-bin2,not-bind-v1,bind-v10"))
    precondition(ModexE2EE.advertisesBind1(healthEnc: ["bin2", "flate", "stream-sse1", "bind1"]))
    precondition(ModexE2EE.advertisesBind1(healthEnc: [" BIN2 ", " BIND1 "]))
    precondition(!ModexE2EE.advertisesBind1(healthEnc: ["bin2", "flate", "stream-sse1"]))
    precondition(!ModexE2EE.advertisesBind1(healthEnc: ["bind10", "pre-bind1"]))
    precondition(!ModexE2EE.advertisesBind1(capsHeader: nil, healthEnc: nil))

    // 4. Capability discovery & legacy fallback + anti-downgrade ratchet + /healthz verification
    let legacyURL = "https://r-11111111.hk1.modex.page"
    let legacyGW = "gw_1111111111111111"
    let headerModernURL = "https://r-22222222.hk1.modex.page"
    let headerModernMigratedURL = "https://r-22222222.us1.modex.page"
    let headerModernGW = "gw_2222222222222222"
    let healthModernURL = "https://r-33333333.hk1.modex.page"
    let healthModernGW = "gw_3333333333333333"
    let wrongGWURL = "https://r-44444444.hk1.modex.page"
    let wrongGW = "gw_4444444444444444"

    defer {
      ModexE2EE.shared.clearCapabilities(hostOrURL: legacyURL, gatewayID: legacyGW)
      ModexE2EE.shared.clearCapabilities(hostOrURL: headerModernURL, gatewayID: headerModernGW)
      ModexE2EE.shared.clearCapabilities(hostOrURL: headerModernMigratedURL, gatewayID: headerModernGW)
      ModexE2EE.shared.clearCapabilities(hostOrURL: healthModernURL, gatewayID: healthModernGW)
      ModexE2EE.shared.clearCapabilities(hostOrURL: wrongGWURL, gatewayID: wrongGW)
    }

    // Fresh unknown host defaults to legacy (no bind1)
    precondition(!ModexE2EE.shared.supportsBind1(hostOrURL: legacyURL, gatewayID: legacyGW))
    ModexE2EE.shared.recordServerCapabilities(
      hostOrURL: legacyURL, gatewayID: legacyGW,
      capsHeader: "req-bin2,replay-v1,stream-sse1",
      healthEnc: ["bin2", "flate", "stream-sse1"])
    precondition(!ModexE2EE.shared.supportsBind1(hostOrURL: legacyURL, gatewayID: legacyGW))

    // Legacy host RPC request omits bind1 and decrypts under legacy s2c AAD
    let legacyRPC = try ModexE2EE.shared.prepareEncryptedRPCRequest(
      relayBaseURL: legacyURL, deviceID: devID, key: devKey, token: tok,
      path: "ping", method: "GET", body: nil, grantVersion: nil, gatewayID: legacyGW)
    precondition(!legacyRPC.usesBind1 && legacyRPC.boundRequestID == nil)
    precondition(legacyRPC.urlRequest.value(forHTTPHeaderField: ModexE2EE.acceptEncHeader) == "bin2,flate")
    let legacyRespPlain = makeBinaryV2Response(status: 200, body: Data(#"{"legacy":true}"#.utf8))
    let legacyRespEnc = try ModexE2EE.encrypt(
      key: devKey, plaintext: legacyRespPlain,
      aad: ModexE2EE.frameAAD(deviceID: devID, direction: "s2c"))
    let legacyResp = try ModexE2EE.shared.unwrapRPCResponse(
      encData: legacyRespEnc, deviceID: devID, key: devKey, boundReqID: legacyRPC.boundRequestID)
    precondition(legacyResp.statusCode == 200 && legacyResp.body == Data(#"{"legacy":true}"#.utf8))

    // Legacy host normal & realtime stream requests omit bind1 and decrypt under legacy stream-s2c:<seq>
    let legacyStream = try ModexE2EE.shared.prepareEncryptedStreamRequest(
      relayBaseURL: legacyURL, deviceID: devID, key: devKey, token: tok,
      thread: "t-legacy", grantVersion: nil, gatewayID: legacyGW)
    precondition(!legacyStream.usesBind1 && legacyStream.boundRequestID == nil)
    precondition(legacyStream.urlRequest.value(forHTTPHeaderField: ModexE2EE.acceptEncHeader) == "flate")
    let legacyVoiceStream = try ModexE2EE.shared.prepareEncryptedRealtimeStreamRequest(
      relayBaseURL: legacyURL, deviceID: devID, key: devKey, token: tok,
      sessionID: "rt-legacy", grantVersion: nil, gatewayID: legacyGW)
    precondition(!legacyVoiceStream.usesBind1 && legacyVoiceStream.boundRequestID == nil)
    precondition(legacyVoiceStream.urlRequest.value(forHTTPHeaderField: ModexE2EE.acceptEncHeader) == "flate")
    let legacyFramePlain = Data(#"{"kind":"ping"}"#.utf8)
    let legacyFrameEnc = try ModexE2EE.encrypt(
      key: devKey, plaintext: Data([0x00]) + legacyFramePlain,
      aad: ModexE2EE.frameSeqAAD(deviceID: devID, direction: "stream-s2c", seq: 0))
    let legacyFrameDec = try ModexE2EE.decryptStreamEventLine(
      b64Frame: ModexE2EE.base64URLEncode(legacyFrameEnc),
      deviceID: devID, key: devKey, seq: 0, boundReqID: legacyStream.boundRequestID)
    precondition(legacyFrameDec == legacyFramePlain)

    // Discovery via X-Modex-E2EE-Caps header (`bind-v1`)
    let capsHTTP = HTTPURLResponse(
      url: URL(string: headerModernURL + "/v1/e2ee/rpc")!, statusCode: 200,
      httpVersion: nil, headerFields: [ModexE2EE.capsHeader: "req-bin2,replay-v1,stream-sse1,bind-v1"])!
    precondition(
      ModexE2EE.shared.recordServerCapabilities(
        from: capsHTTP, hostOrURL: headerModernURL, gatewayID: headerModernGW))
    precondition(ModexE2EE.shared.supportsBind1(hostOrURL: headerModernURL, gatewayID: headerModernGW))
    // Same pinned gatewayID inherits bind1 across relay node migration immediately
    precondition(
      ModexE2EE.shared.supportsBind1(hostOrURL: headerModernMigratedURL, gatewayID: headerModernGW))
    // Anti-downgrade ratchet: stripped or legacy-rewritten caps header never downgrades bind1 -> false
    let strippedHTTP = HTTPURLResponse(
      url: URL(string: headerModernURL + "/v1/e2ee/rpc")!, statusCode: 200,
      httpVersion: nil, headerFields: [ModexE2EE.capsHeader: "req-bin2,replay-v1,stream-sse1"])!
    ModexE2EE.shared.recordServerCapabilities(
      from: strippedHTTP, hostOrURL: headerModernURL, gatewayID: headerModernGW)
    precondition(ModexE2EE.shared.supportsBind1(hostOrURL: headerModernURL, gatewayID: headerModernGW))

    // Discovery via GET /healthz JSON `"enc"` containing `"bind1"` (even without X-Modex-E2EE-Caps)
    let healthResp = HTTPURLResponse(
      url: URL(string: healthModernURL + "/healthz")!, statusCode: 200,
      httpVersion: nil, headerFields: nil)!
    let healthData = Data(
      #"{"status":"ok","e2ee":true,"gateway_id":"\#(healthModernGW)","enc":["bin2","flate","stream-sse1","bind1"]}"#
        .utf8)
    precondition(
      RelayPoolResolver.verifyHealthResponse(
        data: healthData, response: healthResp, baseURL: healthModernURL,
        expectedGatewayID: healthModernGW))
    precondition(ModexE2EE.shared.supportsBind1(hostOrURL: healthModernURL, gatewayID: healthModernGW))

    // Unpinned / mismatched gateway_id on /healthz must fail and MUST NOT pollute capability cache
    let spoofHealthResp = HTTPURLResponse(
      url: URL(string: wrongGWURL + "/healthz")!, statusCode: 200,
      httpVersion: nil, headerFields: [ModexE2EE.capsHeader: "req-bin2,replay-v1,stream-sse1,bind-v1"])!
    let spoofHealthData = Data(
      #"{"status":"ok","e2ee":true,"gateway_id":"gw_attacker","enc":["bin2","flate","stream-sse1","bind1"]}"#
        .utf8)
    precondition(
      !RelayPoolResolver.verifyHealthResponse(
        data: spoofHealthData, response: spoofHealthResp, baseURL: wrongGWURL,
        expectedGatewayID: wrongGW))
    precondition(!ModexE2EE.shared.supportsBind1(hostOrURL: wrongGWURL, gatewayID: wrongGW))

    // 5. bind1 RPC round-trip + cross-reqID substitution rejection + unbound-AAD downgrade rejection
    let boundRPC = try ModexE2EE.shared.prepareEncryptedRPCRequest(
      relayBaseURL: headerModernURL, deviceID: devID, key: devKey, token: tok,
      path: "ping", method: "GET", body: nil, grantVersion: nil, gatewayID: headerModernGW)
    precondition(boundRPC.usesBind1)
    guard let rpcReqID = boundRPC.boundRequestID, ModexE2EE.isValidBindRequestID(rpcReqID) else {
      preconditionFailure("bind1 RPC must carry a valid boundRequestID")
    }
    precondition(
      boundRPC.urlRequest.value(forHTTPHeaderField: ModexE2EE.acceptEncHeader) == "bin2,flate,bind1")
    // Verify inner encrypted request metadata carries the exact same reqID
    let decInnerRPC = try ModexE2EE.decrypt(
      key: devKey, frame: boundRPC.urlRequest.httpBody!,
      aad: ModexE2EE.frameAAD(deviceID: devID, direction: "c2s"))
    precondition(decInnerRPC.first == 0x01 && decInnerRPC.count >= 5)
    let rpcMetaLen =
      (Int(decInnerRPC[1]) << 24) | (Int(decInnerRPC[2]) << 16) | (Int(decInnerRPC[3]) << 8)
      | Int(decInnerRPC[4])
    struct InnerIDCheck: Decodable { let id: String }
    let rpcInnerMeta = try JSONDecoder().decode(
      InnerIDCheck.self, from: decInnerRPC.subdata(in: 5..<(5 + rpcMetaLen)))
    precondition(rpcInnerMeta.id == rpcReqID)

    // Matching bound response succeeds
    let boundRespPlain = makeBinaryV2Response(status: 200, body: Data(#"{"ok":true}"#.utf8))
    let boundRespEnc = try ModexE2EE.encrypt(
      key: devKey, plaintext: boundRespPlain,
      aad: ModexE2EE.frameBoundAAD(deviceID: devID, direction: "s2c", reqID: rpcReqID))
    let boundResp = try ModexE2EE.shared.unwrapRPCResponse(
      encData: boundRespEnc, deviceID: devID, key: devKey, boundReqID: rpcReqID)
    precondition(boundResp.statusCode == 200 && boundResp.body == Data(#"{"ok":true}"#.utf8))

    // Cross-reqID substitution MUST fail GCM authentication
    let otherReqRespEnc = try ModexE2EE.encrypt(
      key: devKey, plaintext: boundRespPlain,
      aad: ModexE2EE.frameBoundAAD(deviceID: devID, direction: "s2c", reqID: "other-req-id-9999"))
    do {
      _ = try ModexE2EE.shared.unwrapRPCResponse(
        encData: otherReqRespEnc, deviceID: devID, key: devKey, boundReqID: rpcReqID)
      preconditionFailure("Cross-reqID substituted RPC response must fail GCM auth")
    } catch {}

    // Relay strip-downgrade (unbound legacy s2c AAD when client requested bind1) MUST fail GCM auth
    let unboundRespEnc = try ModexE2EE.encrypt(
      key: devKey, plaintext: boundRespPlain,
      aad: ModexE2EE.frameAAD(deviceID: devID, direction: "s2c"))
    do {
      _ = try ModexE2EE.shared.unwrapRPCResponse(
        encData: unboundRespEnc, deviceID: devID, key: devKey, boundReqID: rpcReqID)
      preconditionFailure("Unbound legacy RPC response must never be accepted when bind1 was requested")
    } catch {}

    // Invalid boundReqID passed to prepare/unwrap MUST throw (never silently degrade to unbound)
    do {
      _ = try ModexE2EE.shared.prepareEncryptedRPCRequest(
        relayBaseURL: headerModernURL, deviceID: devID, key: devKey, token: tok,
        path: "ping", method: "GET", body: nil, grantVersion: nil,
        gatewayID: headerModernGW, requestIDOverride: "bad:id")
      preconditionFailure("bind1 RPC with ':' in reqID must fail")
    } catch ModexE2EEError.invalidEnvelope {}
    do {
      _ = try ModexE2EE.shared.unwrapRPCResponse(
        encData: unboundRespEnc, deviceID: devID, key: devKey, boundReqID: "")
      preconditionFailure("Empty boundReqID must fail instead of falling back to unbound AAD")
    } catch ModexE2EEError.decryptionFailed {}

    // 6. bind1 SSE stream (normal thread stream + realtime voice stream) round-trip & rejections
    let boundStream = try ModexE2EE.shared.prepareEncryptedStreamRequest(
      relayBaseURL: healthModernURL, deviceID: devID, key: devKey, token: tok,
      thread: "thread-bind1", grantVersion: "g1", gatewayID: healthModernGW)
    precondition(boundStream.usesBind1)
    guard let streamReqID = boundStream.boundRequestID else {
      preconditionFailure("bind1 thread stream must carry boundRequestID")
    }
    precondition(boundStream.urlRequest.value(forHTTPHeaderField: ModexE2EE.acceptEncHeader) == "flate,bind1")
    let decStreamOpen = try ModexE2EE.decrypt(
      key: devKey, frame: boundStream.urlRequest.httpBody!,
      aad: ModexE2EE.frameAAD(deviceID: devID, direction: "stream-open"))
    let openID = try JSONDecoder().decode(InnerIDCheck.self, from: decStreamOpen)
    precondition(openID.id == streamReqID)

    // Realtime voice stream also negotiates bind1 and carries matching openReq.id + /v1/realtime/events
    let boundVoice = try ModexE2EE.shared.prepareEncryptedRealtimeStreamRequest(
      relayBaseURL: healthModernURL, deviceID: devID, key: devKey, token: tok,
      sessionID: "rt-sess-1", grantVersion: "g1", gatewayID: healthModernGW)
    precondition(boundVoice.usesBind1)
    guard let voiceReqID = boundVoice.boundRequestID else {
      preconditionFailure("bind1 realtime voice stream must carry boundRequestID")
    }
    precondition(boundVoice.urlRequest.value(forHTTPHeaderField: ModexE2EE.acceptEncHeader) == "flate,bind1")
    let decVoiceOpen = try ModexE2EE.decrypt(
      key: devKey, frame: boundVoice.urlRequest.httpBody!,
      aad: ModexE2EE.frameAAD(deviceID: devID, direction: "stream-open"))
    struct VoiceOpenCheck: Decodable {
      let session: String
      let path: String
      let id: String
    }
    let voiceMeta = try JSONDecoder().decode(VoiceOpenCheck.self, from: decVoiceOpen)
    precondition(
      voiceMeta.session == "rt-sess-1" && voiceMeta.path == "/v1/realtime/events"
        && voiceMeta.id == voiceReqID)

    // Multi-frame bound SSE round-trip (seq 0, 1) + wrong-reqID, wrong-seq, and unbound rejections
    for (reqIDForStream, payloadText) in [
      (streamReqID, #"{"kind":"ping"}"#),
      (voiceReqID, #"{"kind":"started"}"#),
    ] {
      for seq: UInt64 in [0, 1] {
        let framePlain = Data(payloadText.utf8)
        let boundFrameEnc = try ModexE2EE.encrypt(
          key: devKey, plaintext: Data([0x00]) + framePlain,
          aad: ModexE2EE.frameBoundSeqAAD(
            deviceID: devID, direction: "stream-s2c", reqID: reqIDForStream, seq: seq))
        let b64 = ModexE2EE.base64URLEncode(boundFrameEnc)

        let decOK = try ModexE2EE.decryptStreamEventLine(
          b64Frame: b64, deviceID: devID, key: devKey, seq: seq, boundReqID: reqIDForStream)
        precondition(decOK == framePlain)

        // Wrong reqID MUST fail
        do {
          _ = try ModexE2EE.decryptStreamEventLine(
            b64Frame: b64, deviceID: devID, key: devKey, seq: seq,
            boundReqID: "other-stream-req-9999")
          preconditionFailure("Bound stream frame must fail under different reqID")
        } catch {}

        // Wrong seq MUST fail
        do {
          _ = try ModexE2EE.decryptStreamEventLine(
            b64Frame: b64, deviceID: devID, key: devKey, seq: seq + 1, boundReqID: reqIDForStream)
          preconditionFailure("Bound stream frame must fail under wrong seq")
        } catch {}

        // Relay strip-downgrade (legacy unbound stream-s2c:<seq> frame) MUST fail when boundReqID is set
        let unboundFrameEnc = try ModexE2EE.encrypt(
          key: devKey, plaintext: Data([0x00]) + framePlain,
          aad: ModexE2EE.frameSeqAAD(deviceID: devID, direction: "stream-s2c", seq: seq))
        do {
          _ = try ModexE2EE.decryptStreamEventLine(
            b64Frame: ModexE2EE.base64URLEncode(unboundFrameEnc),
            deviceID: devID, key: devKey, seq: seq, boundReqID: reqIDForStream)
          preconditionFailure("Unbound legacy stream frame must fail when bind1 was requested")
        } catch {}
      }
    }

    // 7. Bounded capability cache (<= maxCapabilityEntries)
    let baseTime = Date(timeIntervalSince1970: 1_767_312_000)
    for i in 0..<(ModexE2EE.maxCapabilityEntries + 16) {
      let h = "r-cap0\(String(format: "%04x", i)).hk1.modex.page"
      ModexE2EE.shared.recordServerCapabilities(
        hostOrURL: h, capsHeader: "req-bin2,bind-v1", now: baseTime.addingTimeInterval(TimeInterval(i)))
    }
    precondition(ModexE2EE.shared.capabilityEntryCount() <= ModexE2EE.maxCapabilityEntries)
    for i in 0..<(ModexE2EE.maxCapabilityEntries + 16) {
      ModexE2EE.shared.clearCapabilities(hostOrURL: "r-cap0\(String(format: "%04x", i)).hk1.modex.page")
    }
  }

  private static func makeBinaryV2Response(status: Int, body: Data) -> Data {
    let meta = Data(#"{"s":\#(status)}"#.utf8)
    var out = Data(capacity: 1 + 4 + meta.count + body.count)
    out.append(0x01)
    var lenBE = UInt32(meta.count).bigEndian
    withUnsafeBytes(of: &lenBE) { out.append(contentsOf: $0) }
    out.append(meta)
    out.append(body)
    return out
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
