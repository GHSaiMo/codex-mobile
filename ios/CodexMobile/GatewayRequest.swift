import Foundation

// The production caller supplies a single ephemeral session pinned to this
// computer. A host can advertise multiple LAN addresses for the same pin.
struct GatewayRequest {
  let host: Host
  let path: String
  let method: String
  let body: Data?
  let token: String?
  let grantVersion: String?

  private var uncertain: LinkFailure { path == "pair" ? .pairingUnconfirmed : .unknown }
  private func certificateFailure(_ error: URLError) -> Bool {
    [.serverCertificateUntrusted, .secureConnectionFailed, .cancelled].contains(error.code)
  }

  func send(using exchange: (URLRequest) async throws -> (Data, URLResponse)) async throws -> (
    Data, String
  ) {
    let addresses = host.addresses.filter(Host.lan)
    let writing = method != "GET"
    var certError = false
    for address in addresses {
      try Task.checkCancellation()
      let base = "https://\(address):\(host.port)/v1/"
      guard let url = URL(string: base + path) else { continue }

      if writing, addresses.count > 1 {
        // No credentials, invitation, path parameters or body. A pinned
        // gateway rejects this unauthenticated request before reading state.
        guard let probeURL = URL(string: base + "state") else { continue }
        var probe = URLRequest(url: probeURL, timeoutInterval: 4)
        probe.httpMethod = "HEAD"
        do {
          let (_, response) = try await exchange(probe)
          guard (response as? HTTPURLResponse)?.statusCode == 401 else { continue }
        } catch let error as URLError {
          certError = certError || certificateFailure(error)
          continue
        }
        try Task.checkCancellation()
      }

      var request = URLRequest(url: url)
      request.httpMethod = method
      request.httpBody = body
      if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
      if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
      request.setValue(grantVersion, forHTTPHeaderField: "X-Modex-Grant")
      do {
        let (data, response) = try await exchange(request)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200, 204: return (data, address)
        case 410: throw LinkFailure.expired
        case 401: throw LinkFailure.revoked
        case 403: throw LinkFailure.denied
        case 409: throw LinkFailure.changed
        case 424: throw LinkFailure.gitUnavailable
        case 422: throw LinkFailure.modelUnavailable
        case 400, 404: throw LinkFailure.rejected
        case 503: throw writing ? uncertain : LinkFailure.serviceUnavailable
        case 500...599: throw writing ? uncertain : LinkFailure.rejected
        default: throw LinkFailure.rejected
        }
      } catch let error as URLError {
        // Only reads may move on to another address after dispatch.
        if writing {
          if Task.isCancelled { throw CancellationError() }
          if certificateFailure(error) { throw LinkFailure.certificate }
          if [.cannotConnectToHost, .cannotFindHost, .notConnectedToInternet].contains(error.code) {
            throw LinkFailure.offline
          }
          throw uncertain
        }
        certError = certError || certificateFailure(error)
      }
    }
    try Task.checkCancellation()
    throw certError ? LinkFailure.certificate : LinkFailure.offline
  }
}
