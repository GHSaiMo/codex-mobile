// Adapted from Multigravity's APIClient+Attachments. See ../Multigravity-LICENSE.txt.
import CryptoKit
import Foundation
import os

struct AttachmentUploadError: LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

extension API {
  static func isRelayUploadActive(for device: Device) -> Bool {
    if device.isDemo { return false }
    let current = ModexE2EE.shared.latestDevice(device)
    if let active = ModexConnectionPool.shared.lastActiveTransport(for: current.host) {
      return active.isRelay
    }
    let hasLAN = !current.host.addresses.filter(Host.lan).isEmpty
    let hasRelay = current.host.relayURL != nil && current.e2eeKeyData != nil
    return !hasLAN && hasRelay
  }

  /// Uploads a local file to `POST /v1/attachments` with chunked progress reporting (0...0.95).
  /// Supports direct TLS-pinned LAN streaming, E2EE Relay Binary v2 upload, and Offline Demo Mode.
  static func uploadAttachment(
    _ peer: Device,
    fileURL: URL,
    displayName: String,
    onProgress: (@Sendable (Double) -> Void)? = nil
  ) async throws -> UploadedAttachment {
    if peer.isDemo {
      onProgress?(0.5)
      let raw = try Data(contentsOf: fileURL)
      let (data, _) = try await ModexDemoGateway.shared.handleAttachmentUpload(
        fileName: displayName, data: raw)
      onProgress?(1.0)
      return try JSONDecoder().decode(UploadedAttachment.self, from: data)
    }

    let current = ModexE2EE.shared.latestDevice(peer)
    let hasRelay = current.host.relayURL != nil && current.e2eeKeyData != nil
    let totalBytes =
      ((try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.size] as? NSNumber)?
      .int64Value ?? 0
    guard totalBytes > 0 else {
      throw AttachmentUploadError(message: String(localized: "文件为空：\(displayName)"))
    }

    let encodedName =
      displayName.addingPercentEncoding(
        withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
      ) ?? displayName
    let timeout: TimeInterval = totalBytes > 100 * 1024 * 1024 ? 300 : 120

    // 1. Prefer direct TLS-pinned LAN streaming when reachable.
    let lanAddrs = current.host.addresses.filter(Host.lan)
    if !lanAddrs.isEmpty {
      let targetIP: String?
      if hasRelay {
        switch ModexConnectionPool.shared.cachedLANRoute(for: current.host, writing: true) {
        case .hit(let ip):
          targetIP = ip
        case .unreachable:
          targetIP = nil
        case .miss:
          let probed = await probeLANAddressForAttachment(current.host)
          ModexConnectionPool.shared.recordLANRoute(for: current.host, ip: probed)
          targetIP = probed
        }
      } else {
        targetIP = await probeLANAddressForAttachment(current.host) ?? lanAddrs.first
      }

      if let ip = targetIP,
        let url = URL(string: "https://\(ip):\(current.host.port)/v1/attachments")
      {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue(encodedName, forHTTPHeaderField: "X-File-Name")
        req.setValue("Bearer " + current.token, forHTTPHeaderField: "Authorization")
        if let gv = peer.grantVersion, !gv.isEmpty {
          req.setValue(gv, forHTTPHeaderField: "X-Modex-Grant")
        }
        do {
          let (data, resp) = try await uploadViaPinnedLANStream(
            pin: current.host.pin,
            request: req,
            fileURL: fileURL,
            totalBytes: totalBytes,
            timeout: timeout,
            onProgress: onProgress
          )
          ModexConnectionPool.shared.recordLANRoute(for: current.host, ip: ip)
          ModexConnectionPool.shared.recordActiveTransport(
            for: current.host, kind: .lan, endpoint: ip, rttMs: 1)
          return try decodeAttachmentResponse(data: data, response: resp)
        } catch let err as URLError where hasRelay && isPreDispatchConnectError(err) {
          ModexConnectionPool.shared.invalidateLANRoute(for: current.host)
        } catch {
          throw error
        }
      }
    }

    // 2. Fallback to E2EE Relay Binary v2 upload (`POST /v1/e2ee/rpc`, 64 MiB cap).
    guard current.host.relayURL != nil, current.e2eeKeyData != nil else {
      throw LinkFailure.offline
    }
    let relayCap = AttachmentRules.maxFileBytes(isRelay: true)
    if totalBytes > relayCap {
      let capMB = relayCap / 1024 / 1024
      throw AttachmentUploadError(
        message: String(
          localized:
            "当前通过中继连接，单文件上限 \(capMB)MB（局域网直连最高 \(AttachmentRules.configuredMaxUploadMB)MB）：\(displayName)"
        ))
    }
    let fileData = try Data(contentsOf: fileURL, options: .mappedIfSafe)
    onProgress?(0.15)
    let (respData, _) = try await call(
      peer,
      path: "attachments",
      method: "POST",
      body: fileData,
      contentType: "application/octet-stream",
      extraHeaders: ["X-File-Name": encodedName],
      timeout: max(timeout, 180),
      grantVersion: peer.grantVersion
    )
    onProgress?(0.95)
    return try JSONDecoder().decode(UploadedAttachment.self, from: respData)
  }

  static func fetchAttachmentData(_ device: Device, attachmentId: String) async throws -> Data {
    let (data, _) = try await call(
      device,
      path: "attachments/\(attachmentId)",
      method: "GET",
      timeout: 120,
      grantVersion: device.grantVersion
    )
    return data
  }

  static func fetchWeChatArchive(
    _ device: Device, attachmentId: String
  ) async throws -> WeChatChatArchive {
    let (data, _) = try await call(
      device,
      path: "attachments/\(attachmentId)/wechat-archive",
      method: "GET",
      timeout: 60,
      grantVersion: device.grantVersion
    )
    return try JSONDecoder().decode(WeChatChatArchive.self, from: data)
  }

  static func fetchWeChatArchiveEntry(
    _ device: Device, attachmentId: String, entryPath: String
  ) async throws -> Data {
    let (data, _) = try await call(
      device,
      path: path("attachments/\(attachmentId)/wechat-archive/entry", ["entry": entryPath]),
      method: "GET",
      timeout: 90,
      grantVersion: device.grantVersion
    )
    return data
  }

  private static func isPreDispatchConnectError(_ err: URLError) -> Bool {
    [.cannotConnectToHost, .cannotFindHost, .notConnectedToInternet, .networkConnectionLost]
      .contains(err.code)
  }

  private static func probeLANAddressForAttachment(_ mac: Host) async -> String? {
    let addrs = mac.addresses.filter(Host.lan)
    guard !addrs.isEmpty else { return nil }
    let session = ModexConnectionPool.shared.probeSession(pin: mac.pin)
    for ip in addrs {
      guard let url = URL(string: "https://\(ip):\(mac.port)/v1/state") else { continue }
      var req = URLRequest(url: url, timeoutInterval: 1.8)
      req.httpMethod = "HEAD"
      if let (_, resp) = try? await session.data(for: req),
        (resp as? HTTPURLResponse)?.statusCode == 401
      {
        return ip
      }
    }
    return nil
  }

  private static func decodeAttachmentResponse(
    data: Data, response: URLResponse
  ) throws -> UploadedAttachment {
    guard let http = response as? HTTPURLResponse else { throw LinkFailure.unknown }
    guard (200...299).contains(http.statusCode) else {
      struct ErrBody: Decodable {
        let message: String?
        let error: String?
      }
      if let parsed = try? JSONDecoder().decode(ErrBody.self, from: data) {
        if let msg = parsed.message?.trimmingCharacters(in: .whitespacesAndNewlines), !msg.isEmpty {
          throw AttachmentUploadError(message: msg)
        }
        if let code = parsed.error?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty {
          throw AttachmentUploadError(message: code)
        }
      }
      switch http.statusCode {
      case 401: throw LinkFailure.revoked
      case 403: throw LinkFailure.denied
      case 409: throw LinkFailure.changed
      case 413: throw AttachmentUploadError(message: String(localized: "文件超过上传上限"))
      default: throw LinkFailure.rejected
      }
    }
    return try JSONDecoder().decode(UploadedAttachment.self, from: data)
  }

  private static func uploadViaPinnedLANStream(
    pin: String,
    request: URLRequest,
    fileURL: URL,
    totalBytes: Int64,
    timeout: TimeInterval,
    onProgress: (@Sendable (Double) -> Void)?
  ) async throws -> (Data, URLResponse) {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = timeout
    config.timeoutIntervalForResource = max(timeout + 60, 360)
    config.urlCache = nil
    config.httpShouldSetCookies = false
    config.urlCredentialStorage = nil
    config.tlsMinimumSupportedProtocolVersion = .TLSv13

    let reporter = ModexUploadProgressReporter(onProgress: onProgress)
    let delegate = PinnedUploadDelegate(pin: pin, reporter: reporter)
    let streamer = try ModexBoundedFileUploadStream(
      fileURL: fileURL,
      totalBytes: totalBytes,
      pipeBufferSize: 16 * 1024,
      readChunkSize: 32 * 1024,
      reporter: reporter
    )
    var streamedReq = request
    streamedReq.httpBody = nil
    streamedReq.setValue("\(totalBytes)", forHTTPHeaderField: "Content-Length")
    streamedReq.httpBodyStream = streamer.inputStream

    let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    defer {
      streamer.cancel()
      session.finishTasksAndInvalidate()
    }
    streamer.start()
    return try await withTaskCancellationHandler {
      try await session.data(for: streamedReq, delegate: delegate)
    } onCancel: {
      streamer.cancel()
    }
  }
}

nonisolated private final class ModexUploadProgressReporter: Sendable {
  private let onProgress: (@Sendable (Double) -> Void)?
  private let lastPercent = OSAllocatedUnfairLock(initialState: -1)

  init(onProgress: (@Sendable (Double) -> Void)?) {
    self.onProgress = onProgress
  }

  func report(bytesSent: Int64, totalBytes: Int64) {
    guard totalBytes > 0, bytesSent > 0 else { return }
    let raw = max(0, min(1, Double(bytesSent) / Double(totalBytes)))
    let scaled = min(0.95, raw * 0.95)
    let pct = Int((scaled * 100).rounded(.down))
    let emit = lastPercent.withLock { last -> Bool in
      if pct > last {
        last = pct
        return true
      }
      return false
    }
    if emit { onProgress?(scaled) }
  }
}

nonisolated private final class PinnedUploadDelegate: NSObject, URLSessionTaskDelegate,
  @unchecked Sendable
{
  let fingerprint: String
  let reporter: ModexUploadProgressReporter

  init(pin: String, reporter: ModexUploadProgressReporter) {
    self.fingerprint = pin
    self.reporter = reporter
  }

  func urlSession(
    _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      let trust = challenge.protectionSpace.serverTrust,
      let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first,
      SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map({ String(format: "%02x", $0) })
        .joined() == fingerprint,
      SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess,
      SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
      SecTrustEvaluateWithError(trust, nil)
    else {
      completionHandler(.cancelAuthenticationChallenge, nil)
      return
    }
    completionHandler(.useCredential, URLCredential(trust: trust))
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    urlSession(session, didReceive: challenge, completionHandler: completionHandler)
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64
  ) {
    guard totalBytesExpectedToSend > 0 else { return }
    reporter.report(bytesSent: totalBytesSent, totalBytes: totalBytesExpectedToSend)
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

nonisolated private final class ModexBoundedFileUploadStream: NSObject, StreamDelegate,
  @unchecked Sendable
{
  let inputStream: InputStream
  private let outputStream: OutputStream
  private let fileHandle: FileHandle
  private let totalBytes: Int64
  private let pipeBufferSize: Int
  private let readChunkSize: Int
  private let reporter: ModexUploadProgressReporter
  private let queue = DispatchQueue(
    label: "page.modex.attachment-upload-stream", qos: .userInitiated)

  private var bytesWritten: Int64 = 0
  private var pendingBuffer = Data()
  private var pendingOffset = 0
  private var eof = false
  private var isFinished = false

  init(
    fileURL: URL,
    totalBytes: Int64,
    pipeBufferSize: Int,
    readChunkSize: Int,
    reporter: ModexUploadProgressReporter
  ) throws {
    self.fileHandle = try FileHandle(forReadingFrom: fileURL)
    self.totalBytes = totalBytes
    self.pipeBufferSize = pipeBufferSize
    self.readChunkSize = readChunkSize
    self.reporter = reporter
    var boundInput: InputStream?
    var boundOutput: OutputStream?
    Stream.getBoundStreams(
      withBufferSize: pipeBufferSize, inputStream: &boundInput, outputStream: &boundOutput)
    guard let input = boundInput, let output = boundOutput else {
      try? fileHandle.close()
      throw URLError(.cannotOpenFile)
    }
    self.inputStream = input
    self.outputStream = output
    super.init()
    self.outputStream.delegate = self
  }

  func start() {
    queue.async { [self] in
      guard !isFinished else { return }
      CFWriteStreamSetDispatchQueue(outputStream, queue)
      outputStream.open()
    }
  }

  func cancel() {
    queue.async { [self] in finish() }
  }

  private func finish() {
    guard !isFinished else { return }
    isFinished = true
    outputStream.delegate = nil
    outputStream.close()
    CFWriteStreamSetDispatchQueue(outputStream, nil)
    try? fileHandle.close()
  }

  func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
    switch eventCode {
    case .hasSpaceAvailable: pump()
    case .errorOccurred, .endEncountered: finish()
    default: break
    }
  }

  private func pump() {
    guard !isFinished else { return }
    while outputStream.hasSpaceAvailable {
      if pendingOffset >= pendingBuffer.count {
        if eof {
          finish()
          return
        }
        do {
          if let chunk = try fileHandle.read(upToCount: readChunkSize), !chunk.isEmpty {
            pendingBuffer = chunk
            pendingOffset = 0
          } else {
            eof = true
            finish()
            return
          }
        } catch {
          finish()
          return
        }
      }
      let remaining = pendingBuffer.count - pendingOffset
      let written = pendingBuffer.withUnsafeBytes { raw -> Int in
        guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
        return outputStream.write(base.advanced(by: pendingOffset), maxLength: remaining)
      }
      if written > 0 {
        pendingOffset += written
        bytesWritten += Int64(written)
        let drained = bytesWritten - Int64(pipeBufferSize)
        if drained > 0 {
          reporter.report(bytesSent: drained, totalBytes: totalBytes)
        }
      } else {
        if written < 0 { finish() }
        return
      }
    }
  }
}
