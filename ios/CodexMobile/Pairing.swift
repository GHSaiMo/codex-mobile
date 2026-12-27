import Foundation

enum LinkFailure: LocalizedError {
  case duplicate, code, expired, revoked, offline, serviceUnavailable, keychain, certificate,
    denied, changed, rejected, gitUnavailable, modelUnavailable, unknown, pairingUnconfirmed
  var errorDescription: String? {
    switch self {
    case .denied: return String(localized: "当前操作或文件无法访问，请确认电脑端 Codex 正常运行后重试。")
    case .changed: return String(localized: "电脑端的任务已变化，请核对最新消息后再操作。")
    case .rejected: return String(localized: "Codex 暂时无法完成操作，请检查电脑端服务状态。")
    case .serviceUnavailable:
      return String(localized: "电脑上的 Codex 暂不可用，正在等待共享桌面恢复。")
    case .gitUnavailable: return String(localized: "网关未找到 Git。请在电脑上安装 Git，或检查安装位置后重启网关。")
    case .modelUnavailable: return String(localized: "当前模型或选项已不可用，请重新选择模型、强度或速度。")
    case .unknown: return String(localized: "没有收到回执。请先核对对话，避免重复发送。")
    case .pairingUnconfirmed: return String(localized: "未收到配对回执。请先在电脑上核对已配对设备，再决定是否重新生成配对码。")
    case .duplicate: return String(localized: "这台主机已配对，可直接在「已配对主机」中切换。")
    case .code: return String(localized: "请扫描 Modex 网关生成的二维码。")
    case .expired: return String(localized: "二维码已过期或已使用，请在电脑上重新生成。")
    case .revoked: return String(localized: "这台 iPhone 的配对已移除，请重新扫码配对。")
    case .offline: return String(localized: "无法连接网关。请检查局域网、Tailscale 或远程中继连接。")
    case .keychain: return String(localized: "无法保存设备配对信息，请先解锁手机再试。")
    case .certificate: return String(localized: "未能验证这台电脑的身份。请检查网关并重新扫码。")
    }
  }
}
struct Host: Codable, Equatable {
  var addresses: [String]
  let port: Int
  let pin: String
  var relayURL: String? = nil
  var e2eePub: String? = nil
  var gatewayID: String? = nil

  var relayHost: String? {
    guard let relayURL, let host = URL(string: relayURL)?.host, !host.isEmpty else { return nil }
    return host
  }
  var displayEndpoint: String {
    addresses.first ?? relayHost ?? ""
  }
  var expectedGatewayID: String? {
    if let gatewayID, !gatewayID.isEmpty { return gatewayID }
    if let e2eePub { return ModexE2EE.deriveGatewayID(fromPubKeyB64: e2eePub) }
    return nil
  }

  static func lan(_ text: String) -> Bool {
    let octets = text.components(separatedBy: ".").compactMap(UInt8.init)
    guard octets.count == 4, octets.map({ String($0) }).joined(separator: ".") == text else {
      return false
    }
    return octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1]))
      || (octets[0] == 192 && octets[1] == 168)
  }
  static func parse(_ text: String) throws -> (Host, String) {
    guard text.utf8.count < 1200 else { throw LinkFailure.code }
    let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard line.hasPrefix("codexmobile://pair?"), !line.contains(where: \.isWhitespace),
      let url = URLComponents(string: line), url.fragment == nil,
      let items = url.queryItems, Set(items.map(\.name)).count == items.count
    else { throw LinkFailure.code }
    let keys = Set(items.map(\.name))
    func get(_ key: String) -> String { items.first(where: { $0.name == key })?.value ?? "" }
    let version = get("v")
    guard let port = Int(get("p")), (1024...65535).contains(port),
      get("k").range(of: #"^[A-Za-z0-9_-]{43}\z"#, options: .regularExpression) != nil,
      get("fp").range(of: #"^[0-9a-f]{64}\z"#, options: .regularExpression) != nil
    else { throw LinkFailure.code }
    if version == "1" {
      let addresses = get("h").components(separatedBy: ",")
      guard keys == Set(["v", "h", "fp", "p", "k"]),
        (1...6).contains(addresses.count), addresses.allSatisfy(lan)
      else { throw LinkFailure.code }
      return (Host(addresses: addresses, port: port, pin: get("fp")), get("k"))
    }
    guard version == "2",
      keys.isSubset(of: Set(["v", "h", "fp", "p", "k", "r", "pk"])),
      keys.isSuperset(of: Set(["v", "fp", "p", "k", "r", "pk"]))
    else { throw LinkFailure.code }
    let rawH = get("h")
    let addresses = rawH.isEmpty ? [] : rawH.components(separatedBy: ",")
    guard addresses.count <= 6, addresses.allSatisfy(lan) else { throw LinkFailure.code }
    let relay = get("r").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let pk = get("pk")
    guard RelayPoolResolver.isValidRelayURL(relay), ModexE2EE.isValidPublicKeyB64(pk) else {
      throw LinkFailure.code
    }
    return (
      Host(
        addresses: addresses, port: port, pin: get("fp"),
        relayURL: relay, e2eePub: pk, gatewayID: ModexE2EE.deriveGatewayID(fromPubKeyB64: pk)),
      get("k")
    )
  }
  // Terminal output contains a warning on the preceding line. Import only one
  // unambiguous, complete invitation. Leave the connection to the user.
  static func pastedLink(_ strings: [String]) -> String? {
    guard strings.count == 1, let text = strings.first, text.utf8.count <= 4096 else { return nil }
    let parts = text.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { $0.contains("codexmobile://") }
    guard parts.count == 1, let link = parts.first, (try? parse(link)) != nil else { return nil }
    return link
  }
}
struct Device: Codable, Equatable, Identifiable {
  var host: Host
  let token: String
  let name: String
  let id: String
  var alias: String? = nil
  var e2eeKey: String? = nil
  // Only the active view's copy has a version. Keep this out of Keychain.
  var grantVersion: String? = nil
  enum CodingKeys: String, CodingKey { case host, token, name, id, alias, e2eeKey }
  var displayName: String { alias ?? name }
  var e2eeKeyData: Data? {
    guard let e2eeKey, let raw = ModexE2EE.decodeBase64Flexible(e2eeKey), raw.count == 32 else {
      return nil
    }
    return raw
  }
}

// Keep the selected ID and credentials in one atomic Keychain update. The
// original single-device entry is readable without migrating it on launch.
struct PairedHosts: Codable, Equatable {
  var devices: [Device] = []
  var activeID: String?
  var current: Device? { devices.first(where: { $0.id == activeID }) }
  func contains(_ host: Host) -> Bool { devices.contains { $0.host.pin == host.pin } }
  mutating func add(_ device: Device) throws {
    guard !device.id.isEmpty, !device.token.isEmpty else { throw LinkFailure.code }
    guard !contains(device.host), !devices.contains(where: { $0.id == device.id }) else {
      throw LinkFailure.duplicate
    }
    devices.append(device)
    activeID = device.id
  }
  mutating func remove(_ id: String) {
    devices.removeAll { $0.id == id }
    if activeID == id { activeID = devices.first?.id }
  }
  static func decode(_ data: Data) throws -> PairedHosts {
    if let old = try? JSONDecoder().decode(Device.self, from: data) {
      return PairedHosts(devices: [old], activeID: old.id)
    }
    guard let hosts = try? JSONDecoder().decode(Self.self, from: data),
      hosts.current != nil, Set(hosts.devices.map(\.id)).count == hosts.devices.count,
      Set(hosts.devices.map(\.host.pin)).count == hosts.devices.count
    else {
      throw LinkFailure.keychain
    }
    return hosts
  }
}
