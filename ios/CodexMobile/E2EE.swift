import Compression
import CryptoKit
import Foundation
import os
import Security

enum ModexE2EEError: Error, Sendable {
  case missingCredentials
  case invalidKey
  case invalidPublicKey
  case encryptionFailed
  case decryptionFailed
  case invalidEnvelope
}

/// Zero-knowledge end-to-end encryption (modex-e2ee-v1) matching Go `host/internal/e2ee`:
/// P-256 ECDH (65B uncompressed SEC1) + single-block RFC 5869 HKDF-SHA256 + AES-256-GCM.
final class ModexE2EE: Sendable {
  static let shared = ModexE2EE()

  static let deviceHeader = "X-Modex-E2EE-Device"
  static let acceptEncHeader = "X-Modex-E2EE-Enc"
  static let cloudURLHeader = "X-Modex-Cloud-URL"
  static let lanAddressesHeader = "X-Modex-LAN-Addresses"
  static let supportedEncValue = "bin2,flate"
  static let pairSalt = Data("modex-e2ee-pair-v1".utf8)
  static let domainPrefix = "modex-e2ee-v1"
  static let deviceInfoPrefix = "modex-e2ee-device-v1:"

  static let maxClockSkewMs: Int64 = 60 * 60 * 1000
  static let minPlausibleServerTimestampMs: Int64 = 1_700_000_000_000
  static let maxClockOffsetEntries = 32

  private struct ClockOffsetEntry {
    let offsetMs: Int64
    var updatedAt: Date
  }

  private let clockOffsets = OSAllocatedUnfairLock(initialState: [String: ClockOffsetEntry]())
  private let upgradeAttemptAt = OSAllocatedUnfairLock(initialState: [String: Date]())
  private let runtimeDevices = OSAllocatedUnfairLock(initialState: [String: Device]())
  private let persistHook = OSAllocatedUnfairLock<(@Sendable (Device) -> Void)?>(initialState: nil)

  private init() {}

  func setPersistHandler(_ handler: (@Sendable (Device) -> Void)?) {
    persistHook.withLock { $0 = handler }
  }

  /// Parses an authenticated `X-Modex-LAN-Addresses` header into up to 6 unique RFC 1918 IPv4s.
  static func parseLANAddressesHeader(_ raw: String?) -> [String] {
    guard let raw else { return [] }
    var seen = Set<String>()
    var out: [String] = []
    for part in raw.split(separator: ",") {
      let ip = part.trimmingCharacters(in: .whitespacesAndNewlines)
      guard Host.lan(ip), seen.insert(ip).inserted else { continue }
      out.append(ip)
      if out.count == 6 { break }
    }
    return out
  }

  /// Returns the freshest known Device snapshot (incorporating hot-updated LAN addresses, relay URLs, or silent E2EE upgrades).
  func latestDevice(_ device: Device) -> Device {
    let cached = runtimeDevices.withLock { $0[device.id] }
    guard let cached, cached.host.pin == device.host.pin else { return device }
    var merged = device
    let cachedLAN = cached.host.addresses.filter(Host.lan)
    if !cachedLAN.isEmpty && cachedLAN.count <= 6 {
      merged.host.addresses = cachedLAN
    }
    if (1024...65535).contains(cached.host.port) {
      merged.host.port = cached.host.port
    }
    if merged.e2eeKey == nil, let k = cached.e2eeKey { merged.e2eeKey = k }
    if let r = cached.host.relayURL, !r.isEmpty { merged.host.relayURL = r }
    if merged.host.e2eePub == nil, let pk = cached.host.e2eePub { merged.host.e2eePub = pk }
    if merged.host.gatewayID == nil, let gw = cached.host.gatewayID { merged.host.gatewayID = gw }
    return merged
  }

  func updateDevice(_ updated: Device) {
    runtimeDevices.withLock { $0[updated.id] = updated }
    let hook = persistHook.withLock { $0 }
    hook?(updated)
  }

  func forgetDevice(_ id: String) {
    runtimeDevices.withLock { _ = $0.removeValue(forKey: id) }
    upgradeAttemptAt.withLock { _ = $0.removeValue(forKey: id) }
  }

  func shouldAttemptSilentUpgrade(deviceID: String, now: Date = Date()) -> Bool {
    upgradeAttemptAt.withLock { map in
      if let last = map[deviceID], now.timeIntervalSince(last) < 60 {
        return false
      }
      map[deviceID] = now
      return true
    }
  }

  // MARK: - Clock Skew & Replay Helpers

  static func currentTimestampMs(now: Date = Date()) -> Int64 {
    Int64((now.timeIntervalSince1970 * 1000.0).rounded())
  }

  static func validatedClockOffsetMs(
    serverTsMs: Int64, localMs: Int64 = currentTimestampMs()
  ) -> Int64? {
    guard serverTsMs >= minPlausibleServerTimestampMs else { return nil }
    let (delta, overflow) = serverTsMs.subtractingReportingOverflow(localMs)
    guard !overflow, delta >= -maxClockSkewMs, delta <= maxClockSkewMs else { return nil }
    return delta
  }

  func adjustedTimestampMs(forHost host: String, now: Date = Date()) -> Int64 {
    let nowMs = Self.currentTimestampMs(now: now)
    let clean = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let offset = clockOffsets.withLock { $0[clean]?.offsetMs ?? 0 }
    return nowMs + offset
  }

  @discardableResult
  func recordClockSkew(host: String, serverTsMs: Int64, now: Date = Date()) -> Bool {
    guard let delta = Self.validatedClockOffsetMs(
      serverTsMs: serverTsMs, localMs: Self.currentTimestampMs(now: now))
    else { return false }
    return recordValidatedClockOffset(host: host, offsetMs: delta, now: now)
  }

  @discardableResult
  func recordValidatedClockOffset(host: String, offsetMs: Int64, now: Date = Date()) -> Bool {
    let clean = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !clean.isEmpty, offsetMs >= -Self.maxClockSkewMs, offsetMs <= Self.maxClockSkewMs else {
      return false
    }
    clockOffsets.withLock { map in
      map[clean] = ClockOffsetEntry(offsetMs: offsetMs, updatedAt: now)
      while map.count > Self.maxClockOffsetEntries {
        if let oldestKey = map.min(by: { $0.value.updatedAt < $1.value.updatedAt })?.key {
          map.removeValue(forKey: oldestKey)
        } else {
          break
        }
      }
    }
    return true
  }

  func clearClockSkew(forHost host: String) {
    let clean = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !clean.isEmpty else { return }
    clockOffsets.withLock { _ = $0.removeValue(forKey: clean) }
  }

  func clockOffsetEntryCount() -> Int {
    clockOffsets.withLock { $0.count }
  }

  static func generateRequestID() -> String {
    var bytes = [UInt8](repeating: 0, count: 16)
    if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess {
      return bytes.map { String(format: "%02x", $0) }.joined()
    }
    return UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
  }

  static func parseClockSkewServerTimestamp(statusCode: Int, data: Data) -> Int64? {
    guard statusCode == 401 else { return nil }
    struct ClockSkewReply: Decodable {
      let error: String?
      let server_ts_ms: Int64?
    }
    guard let reply = try? JSONDecoder().decode(ClockSkewReply.self, from: data),
      reply.error == "e2ee_replay_clock_skew",
      let ts = reply.server_ts_ms,
      ts > 0
    else { return nil }
    return ts
  }

  // MARK: - Cryptographic Primitives (Byte-for-Byte Identical to Go host/internal/e2ee)

  static func base64URLEncode(_ data: Data) -> String {
    data.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  static func decodeBase64Flexible(_ raw: String) -> Data? {
    var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: "-", with: "+")
      .replacingOccurrences(of: "_", with: "/")
    guard !s.isEmpty else { return nil }
    let rem = s.count % 4
    if rem > 0 { s += String(repeating: "=", count: 4 - rem) }
    return Data(base64Encoded: s)
  }

  static func isValidPublicKeyB64(_ raw: String) -> Bool {
    guard let bytes = decodeBase64Flexible(raw), bytes.count == 65, bytes[0] == 0x04 else {
      return false
    }
    return (try? P256.KeyAgreement.PublicKey(x963Representation: bytes)) != nil
  }

  static func deriveGatewayID(fromPubKeyB64 pubB64: String) -> String? {
    guard let bytes = decodeBase64Flexible(pubB64), bytes.count == 65, bytes[0] == 0x04 else {
      return nil
    }
    let digest = SHA256.hash(data: bytes)
    let hex = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    return "gw_" + hex
  }

  static func generateEphemeralKeyPair() -> (privateKey: P256.KeyAgreement.PrivateKey, publicKeyB64: String) {
    let priv = P256.KeyAgreement.PrivateKey()
    let rawPub = priv.publicKey.x963Representation
    return (priv, base64URLEncode(rawPub))
  }

  static func sharedSecret(privateKey: P256.KeyAgreement.PrivateKey, peerPubB64: String) throws -> Data {
    guard let rawPeer = decodeBase64Flexible(peerPubB64), rawPeer.count == 65, rawPeer[0] == 0x04 else {
      throw ModexE2EEError.invalidPublicKey
    }
    let peerPub = try P256.KeyAgreement.PublicKey(x963Representation: rawPeer)
    let secret = try privateKey.sharedSecretFromKeyAgreement(with: peerPub)
    return secret.withUnsafeBytes { Data($0) }
  }

  static func hkdfSHA256(ikm: Data, salt: Data, info: Data) -> Data {
    let effectiveSalt = salt.isEmpty ? Data(repeating: 0, count: 32) : salt
    let prk = HMAC<SHA256>.authenticationCode(for: ikm, using: SymmetricKey(data: effectiveSalt))
    var expandInput = info
    expandInput.append(0x01)
    let okm = HMAC<SHA256>.authenticationCode(for: expandInput, using: SymmetricKey(data: Data(prk)))
    return Data(okm)
  }

  static func derivePairKey(sharedSecret: Data, clientPubB64: String, gatewayPubB64: String) -> Data {
    let info = Data("pair:\(clientPubB64.trimmingCharacters(in: .whitespacesAndNewlines)):\(gatewayPubB64.trimmingCharacters(in: .whitespacesAndNewlines))".utf8)
    return hkdfSHA256(ikm: sharedSecret, salt: pairSalt, info: info)
  }

  static func deriveDeviceKey(sharedSecret: Data, salt: Data, deviceID: String) -> Data {
    let info = Data("\(deviceInfoPrefix)\(deviceID.trimmingCharacters(in: .whitespacesAndNewlines))".utf8)
    return hkdfSHA256(ikm: sharedSecret, salt: salt, info: info)
  }

  static func frameAAD(deviceID: String, direction: String) -> Data {
    Data("\(domainPrefix):\(deviceID.trimmingCharacters(in: .whitespacesAndNewlines)):\(direction)".utf8)
  }

  static func frameSeqAAD(deviceID: String, direction: String, seq: UInt64) -> Data {
    Data("\(domainPrefix):\(deviceID.trimmingCharacters(in: .whitespacesAndNewlines)):\(direction):\(seq)".utf8)
  }

  static func pairFrameAAD(clientPubB64: String, direction: String) -> Data {
    Data("modex-e2ee-pair-v1:\(clientPubB64.trimmingCharacters(in: .whitespacesAndNewlines)):\(direction)".utf8)
  }

  static func encrypt(key: Data, plaintext: Data, aad: Data) throws -> Data {
    guard key.count == 32 else { throw ModexE2EEError.invalidKey }
    let sealed = try AES.GCM.seal(plaintext, using: SymmetricKey(data: key), authenticating: aad)
    guard let combined = sealed.combined else { throw ModexE2EEError.encryptionFailed }
    return combined
  }

  static func decrypt(key: Data, frame: Data, aad: Data) throws -> Data {
    guard key.count == 32 else { throw ModexE2EEError.invalidKey }
    guard frame.count >= 28 else { throw ModexE2EEError.decryptionFailed }
    let box = try AES.GCM.SealedBox(combined: frame)
    return try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: aad)
  }

  /// Decompresses RFC 1951 raw deflate data (matching Go `compress/flate`) with a hard cap.
  static func inflateRaw(_ data: Data, maxBytes: Int = 65 * 1024 * 1024) throws -> Data {
    guard !data.isEmpty else { return Data() }
    let dummy = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    dummy.initialize(to: 0)
    defer { dummy.deallocate() }
    var stream = compression_stream(
      dst_ptr: dummy, dst_size: 0, src_ptr: UnsafePointer(dummy), src_size: 0, state: nil)
    guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK
    else { throw ModexE2EEError.invalidEnvelope }
    defer { compression_stream_destroy(&stream) }

    let chunkSize = 64 * 1024
    var dstBuffer = [UInt8](repeating: 0, count: chunkSize)
    var output = Data()
    output.reserveCapacity(min(data.count * 2, min(maxBytes, 256 * 1024)))

    let ok: Bool = data.withUnsafeBytes { rawSrc in
      guard let srcBase = rawSrc.bindMemory(to: UInt8.self).baseAddress else { return false }
      stream.src_ptr = srcBase
      stream.src_size = rawSrc.count
      while true {
        let status: compression_status = dstBuffer.withUnsafeMutableBufferPointer { dstBuf in
          stream.dst_ptr = dstBuf.baseAddress!
          stream.dst_size = dstBuf.count
          return compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
        }
        let produced = chunkSize - stream.dst_size
        if produced > 0 {
          if output.count + produced > maxBytes { return false }
          output.append(dstBuffer, count: produced)
        }
        switch status {
        case COMPRESSION_STATUS_END: return true
        case COMPRESSION_STATUS_OK:
          if produced == 0 && stream.src_size == 0 { return false }
        default: return false
        }
      }
    }
    guard ok else { throw ModexE2EEError.invalidEnvelope }
    return output
  }

  // MARK: - Pairing & RPC Envelopes

  private struct InnerReqMeta: Encodable {
    let m: String
    let p: String
    let h: [String: String]?
    let ts: Int64
    let id: String
  }

  private struct InnerRespMeta: Decodable {
    let s: Int
    let h: [String: String]?
  }

  private struct InnerRespJSON: Decodable {
    let s: Int
    let h: [String: String]?
    let b: String?
  }

  struct DecryptedHTTPResponse: Sendable {
    let statusCode: Int
    let headers: [String: String]
    let body: Data
  }

  static func encryptPairEnvelope(code: String, name: String, gatewayPubB64: String) throws -> (
    privateKey: P256.KeyAgreement.PrivateKey, clientPubB64: String, bodyData: Data
  ) {
    let (priv, clientPub) = generateEphemeralKeyPair()
    let shared = try sharedSecret(privateKey: priv, peerPubB64: gatewayPubB64)
    let pairKey = derivePairKey(sharedSecret: shared, clientPubB64: clientPub, gatewayPubB64: gatewayPubB64)
    let inner = try JSONEncoder().encode(["code": code, "name": name])
    let cipher = try encrypt(key: pairKey, plaintext: inner, aad: pairFrameAAD(clientPubB64: clientPub, direction: "c2s"))
    let env = try JSONEncoder().encode([
      "client_pub": clientPub,
      "ciphertext": cipher.base64EncodedString(),
    ])
    return (priv, clientPub, env)
  }

  static func decryptPairEnvelope(
    data: Data, privateKey: P256.KeyAgreement.PrivateKey, clientPubB64: String, gatewayPubB64: String
  ) throws -> (status: Int, body: Data) {
    struct Outer: Decodable { let ciphertext: String }
    let outer = try JSONDecoder().decode(Outer.self, from: data)
    guard let enc = decodeBase64Flexible(outer.ciphertext) else { throw ModexE2EEError.invalidEnvelope }
    let shared = try sharedSecret(privateKey: privateKey, peerPubB64: gatewayPubB64)
    let pairKey = derivePairKey(sharedSecret: shared, clientPubB64: clientPubB64, gatewayPubB64: gatewayPubB64)
    let plain = try decrypt(key: pairKey, frame: enc, aad: pairFrameAAD(clientPubB64: clientPubB64, direction: "s2c"))
    guard let obj = try JSONSerialization.jsonObject(with: plain) as? [String: Any] else {
      throw ModexE2EEError.invalidEnvelope
    }
    let status = (obj["status"] as? Int) ?? 200
    let bodyObj = obj["body"] ?? [:]
    let bodyData = try JSONSerialization.data(withJSONObject: bodyObj)
    return (status, bodyData)
  }

  func buildEncryptedRPCRequest(
    relayBaseURL: String, deviceID: String, key: Data, token: String,
    path: String, method: String, body: Data?, grantVersion: String?,
    extraHeaders: [String: String] = [:], timestampOverrideMs: Int64? = nil
  ) throws -> URLRequest {
    let cleanBase = relayBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    guard let baseURL = URL(string: cleanBase), let host = baseURL.host,
      let outerURL = URL(string: cleanBase + "/v1/e2ee/rpc")
    else { throw URLError(.badURL) }

    var headers = extraHeaders
    headers["Authorization"] = "Bearer " + token
    if let grantVersion, !grantVersion.isEmpty { headers["X-Modex-Grant"] = grantVersion }
    if body != nil && headers["Content-Type"] == nil { headers["Content-Type"] = "application/json" }

    let innerPath = path.hasPrefix("/") ? path : "/v1/" + path
    let meta = InnerReqMeta(
      m: method.uppercased(), p: innerPath, h: headers,
      ts: timestampOverrideMs ?? adjustedTimestampMs(forHost: host), id: Self.generateRequestID())
    let metaData = try JSONEncoder().encode(meta)
    let rawBody = body ?? Data()
    var frame = Data(capacity: 1 + 4 + metaData.count + rawBody.count)
    frame.append(0x01)
    var metaLenBE = UInt32(metaData.count).bigEndian
    withUnsafeBytes(of: &metaLenBE) { frame.append(contentsOf: $0) }
    frame.append(metaData)
    frame.append(rawBody)

    let enc = try Self.encrypt(key: key, plaintext: frame, aad: Self.frameAAD(deviceID: deviceID, direction: "c2s"))
    var req = URLRequest(url: outerURL)
    req.httpMethod = "POST"
    req.httpBody = enc
    req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
    req.setValue(deviceID, forHTTPHeaderField: Self.deviceHeader)
    req.setValue(Self.supportedEncValue, forHTTPHeaderField: Self.acceptEncHeader)
    return req
  }

  func unwrapRPCResponse(encData: Data, deviceID: String, key: Data) throws -> DecryptedHTTPResponse {
    let plain = try Self.decrypt(key: key, frame: encData, aad: Self.frameAAD(deviceID: deviceID, direction: "s2c"))
    guard let first = plain.first else { throw ModexE2EEError.invalidEnvelope }
    if first == 0x01 || first == 0x02 {
      let unpacked = first == 0x02 ? try Self.inflateRaw(Data(plain.dropFirst())) : Data(plain.dropFirst())
      guard unpacked.count >= 4 else { throw ModexE2EEError.invalidEnvelope }
      let b = [UInt8](unpacked.prefix(4))
      let metaLen = (Int(b[0]) << 24) | (Int(b[1]) << 16) | (Int(b[2]) << 8) | Int(b[3])
      guard metaLen >= 2, metaLen <= unpacked.count - 4 else { throw ModexE2EEError.invalidEnvelope }
      let meta = try JSONDecoder().decode(InnerRespMeta.self, from: unpacked.subdata(in: 4..<(4 + metaLen)))
      let body = unpacked.subdata(in: (4 + metaLen)..<unpacked.count)
      return DecryptedHTTPResponse(statusCode: meta.s, headers: meta.h ?? [:], body: body)
    }
    let decoded = try JSONDecoder().decode(InnerRespJSON.self, from: plain)
    let body: Data
    if let b64 = decoded.b, !b64.isEmpty {
      guard let d = Data(base64Encoded: b64) else { throw ModexE2EEError.invalidEnvelope }
      body = d
    } else {
      body = Data()
    }
    return DecryptedHTTPResponse(statusCode: decoded.s, headers: decoded.h ?? [:], body: body)
  }

  func buildEncryptedStreamRequest(
    relayBaseURL: String, deviceID: String, key: Data, token: String,
    thread: String, grantVersion: String?, sync: StreamSyncParams? = nil,
    timestampOverrideMs: Int64? = nil
  ) throws -> URLRequest {
    let cleanBase = relayBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    guard let baseURL = URL(string: cleanBase), let host = baseURL.host,
      let outerURL = URL(string: cleanBase + "/v1/e2ee/stream")
    else { throw URLError(.badURL) }

    struct StreamOpen: Encodable {
      let thread: String
      let grant: String?
      let itemWindow: Int?
      let sinceRev: String?
      let anchorTurn: String?
      let anchorItem: String?
      let auth: String
      let ts: Int64
      let id: String
    }
    let open = StreamOpen(
      thread: thread,
      grant: grantVersion,
      itemWindow: sync?.itemWindow,
      sinceRev: sync?.sinceRev,
      anchorTurn: sync?.anchorTurn,
      anchorItem: sync?.anchorItem,
      auth: "Bearer " + token,
      ts: timestampOverrideMs ?? adjustedTimestampMs(forHost: host),
      id: Self.generateRequestID())
    let plain = try JSONEncoder().encode(open)
    let enc = try Self.encrypt(key: key, plaintext: plain, aad: Self.frameAAD(deviceID: deviceID, direction: "stream-open"))

    var req = URLRequest(url: outerURL)
    req.httpMethod = "POST"
    req.httpBody = enc
    req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
    req.setValue(deviceID, forHTTPHeaderField: Self.deviceHeader)
    req.setValue("flate", forHTTPHeaderField: Self.acceptEncHeader)
    return req
  }

  static func decryptStreamEventLine(b64Frame: String, deviceID: String, key: Data, seq: UInt64) throws -> Data {
    guard let raw = decodeBase64Flexible(b64Frame) else { throw ModexE2EEError.invalidEnvelope }
    let plain = try decrypt(key: key, frame: raw, aad: frameSeqAAD(deviceID: deviceID, direction: "stream-s2c", seq: seq))
    guard let flag = plain.first else { throw ModexE2EEError.invalidEnvelope }
    switch flag {
    case 0x00: return Data(plain.dropFirst())
    case 0x01: return try inflateRaw(Data(plain.dropFirst()))
    default: throw ModexE2EEError.invalidEnvelope
    }
  }
}

struct StreamSyncParams: Sendable {
  let itemWindow: Int
  let sinceRev: String?
  let anchorTurn: String?
  let anchorItem: String?
}
