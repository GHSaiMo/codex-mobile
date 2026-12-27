// Native, offline checks. Build with Pairing.swift and QRImageDecoder.swift as
// described in CONTRIBUTING.md. Never read the clipboard, Keychain or network.
import CoreImage
import Foundation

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
    try e2eeAndV2Checks()
    pictures()
    print("Pairing checks passed")
  }

  static func e2eeAndV2Checks() throws {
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
