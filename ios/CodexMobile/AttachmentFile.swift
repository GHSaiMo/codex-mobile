// Adapted from Multigravity's AttachmentFile & WeChatChatArchive models. See ../Multigravity-LICENSE.txt.
import Foundation

public enum UploadState: String, Codable, Sendable {
  case pending, uploading, done, failed
}

/// A non-image file attached to a conversation draft (ZIP, WeChat chat archive, PDF, Office, code, audio, video).
/// Copied immediately to `DraftFileStore` and uploaded to `POST /v1/attachments` in the background.
public struct DraftFile: Identifiable, Codable, Equatable, Sendable {
  public var id: String
  public var name: String
  public var size: Int64
  public var fileName: String
  public var state: UploadState
  public var progress: Double
  public var attachmentId: String?
  public var line: String?
  public var error: String?
  public var estimatedTokens: Int64?
  public var mimeType: String?
  public var sha256: String?
  public var gatewayPath: String?
  public var kind: String?
  // Attachments can outlive the bounded text draft cache. Older metadata omits this flag.
  var needsPermissionConfirmation: Bool?

  public init(
    id: String = UUID().uuidString,
    name: String,
    size: Int64,
    fileName: String,
    state: UploadState = .pending,
    progress: Double = 0,
    attachmentId: String? = nil,
    line: String? = nil,
    error: String? = nil,
    estimatedTokens: Int64? = nil,
    mimeType: String? = nil,
    sha256: String? = nil,
    gatewayPath: String? = nil,
    kind: String? = nil
  ) {
    self.id = id
    self.name = name
    self.size = size
    self.fileName = fileName
    self.state = state
    self.progress = progress
    self.attachmentId = attachmentId
    self.line = line
    self.error = error
    self.estimatedTokens = estimatedTokens
    self.mimeType = mimeType
    self.sha256 = sha256
    self.gatewayPath = gatewayPath
    self.kind = kind
  }

  public var isUploaded: Bool { state == .done && attachmentId != nil }

  public var resolvedEstimatedTokens: Int64 {
    if let est = estimatedTokens, est > 0 { return est }
    return AttachmentRules.estimateLocalTokens(name: name, size: size)
  }
}

/// Response of `POST /v1/attachments`.
public struct UploadedAttachment: Codable, Sendable {
  public let id: String
  public let path: String
  public let name: String
  public let size: Int64
  public let mime: String
  public let sha256: String
  public let kind: String
  public let line: String
  public let estimatedTokens: Int64?
}

/// Structured WeChat exported chat archive returned by `GET /v1/attachments/{id}/wechat-archive`.
public struct WeChatChatArchive: Codable, Sendable {
  public let isWeChatArchive: Bool
  public let title: String
  public let dateRange: String
  public let isMultiDay: Bool
  public let fileName: String
  public let messageCount: Int
  public let rawText: String?
  public let messages: [WeChatChatMessage]
  public let entries: [WeChatZipFileInfo]?

  enum CodingKeys: String, CodingKey {
    case isWeChatArchive = "is_wechat_archive"
    case title
    case dateRange = "date_range"
    case isMultiDay = "is_multi_day"
    case fileName = "file_name"
    case messageCount = "message_count"
    case rawText = "raw_text"
    case messages
    case entries
  }
}

public struct WeChatZipFileInfo: Codable, Identifiable, Hashable, Sendable {
  public var id: String { path }
  public let path: String
  public let name: String
  public let size: UInt64
}

public struct WeChatChatMessage: Codable, Identifiable, Hashable, Sendable {
  public let id: Int
  public let sender: String
  public let senderInitial: String
  public let colorIndex: Int
  public let timestamp: String
  public let displayTime: String
  public let kind: String
  public let text: String
  public let mediaEntry: String?
  public let mediaName: String?
  public let mediaSize: UInt64?
  public let durationLabel: String?

  enum CodingKeys: String, CodingKey {
    case id, sender, timestamp, kind, text
    case senderInitial = "sender_initial"
    case colorIndex = "color_index"
    case displayTime = "display_time"
    case mediaEntry = "media_entry"
    case mediaName = "media_name"
    case mediaSize = "media_size"
    case durationLabel = "duration_label"
  }
}

/// Client-side mirror of `host/cmd/cmgateway/attachments.go`.
public enum AttachmentRules {
  public static let maxRelayFileBytes: Int64 = 64 * 1024 * 1024
  public static let maxFilesPerMessage = 24
  public static let maxTotalBytes: Int64 = 100 * 1024 * 1024
  public static let maxMediaTotalBytes: Int64 = 400 * 1024 * 1024
  public static let blockHeader = "📎 附件（已上传到本机，可直接读取）："

  public static var localizedBlockHeader: String {
    String(localized: "📎 附件（已上传到本机，可直接读取）：")
  }

  private static let knownBlockHeaders: [String] = [
    blockHeader,
    "📎 附件（已上傳至本機，可直接讀取）：",
    "📎 Attachments (uploaded locally, ready to read):",
    "📎 添付ファイル（ローカルにアップロード済み・読み取り可能）：",
  ]

  private static let structuralHeaderRegex = try! NSRegularExpression(
    pattern: #"^(📎 [^\r\n]{2,120}[:：])\r?\n-\s+.+?\s+\([^,()]*,\s*[^()]+\)\s*$"#,
    options: [.anchorsMatchLines]
  )

  private static let largeMediaExtensions: Set<String> = [
    "mp3", "m4a", "wav", "aac", "flac", "ogg", "oga", "opus", "aif", "aiff", "wma", "amr", "caf",
    "mp4", "mov", "m4v", "webm", "mkv", "avi", "flv", "wmv", "3gp",
  ]

  public static let imageExtensions: Set<String> = [
    "jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "bmp", "tiff", "tif",
  ]

  public static func isImageName(_ name: String) -> Bool {
    imageExtensions.contains((name as NSString).pathExtension.lowercased())
  }

  public static func isLargeMediaName(_ name: String) -> Bool {
    largeMediaExtensions.contains((name as NSString).pathExtension.lowercased())
  }

  public static func isWeChatChatArchive(_ name: String) -> Bool {
    let base = (name as NSString).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !base.isEmpty else { return false }
    let lower = base.lowercased()
    return base.hasPrefix("聊天记录") && lower.hasSuffix(".zip")
  }

  public static func isZipName(_ name: String) -> Bool {
    (name as NSString).pathExtension.lowercased() == "zip"
  }

  public static var configuredMaxUploadMB: Int {
    ShareExtensionHandoff.configuredMaxUploadMB()
  }

  public static var configuredMaxUploadBytes: Int64 {
    Int64(configuredMaxUploadMB) * 1024 * 1024
  }

  public static var configuredRelayMaxUploadMB: Int {
    ShareExtensionHandoff.configuredRelayMaxUploadMB()
  }

  public static var configuredRelayMaxUploadBytes: Int64 {
    Int64(configuredRelayMaxUploadMB) * 1024 * 1024
  }

  public static func syncUploadLimits(
    maxUploadMB: Int?,
    relayMaxUploadMB: Int? = nil,
    officialRelayHost: Bool = false
  ) {
    if let maxUploadMB, maxUploadMB >= ShareExtensionHandoff.minMaxUploadMB {
      ShareExtensionHandoff.saveConfiguredMaxUploadMB(maxUploadMB)
    }
    if let relayMaxUploadMB, relayMaxUploadMB >= ShareExtensionHandoff.minRelayMaxUploadMB {
      ShareExtensionHandoff.saveConfiguredRelayMaxUploadMB(
        relayMaxUploadMB, officialHost: officialRelayHost)
    } else if officialRelayHost {
      ShareExtensionHandoff.saveConfiguredRelayMaxUploadMB(
        ShareExtensionHandoff.defaultRelayMaxUploadMB, officialHost: true)
    }
  }

  public static func maxFileBytes(isRelay: Bool) -> Int64 {
    let directCap = configuredMaxUploadBytes
    return isRelay ? min(directCap, configuredRelayMaxUploadBytes) : directCap
  }

  public static func estimateLocalTokens(name: String, size: Int64) -> Int64 {
    guard size > 0 else { return 0 }
    let ext = (name as NSString).pathExtension.lowercased()
    switch ext {
    case "pdf": return max(250, min(size / 24, 500_000))
    case "docx", "doc", "pptx", "ppt", "xlsx", "xls", "xlsm", "odt", "rtf", "epub":
      return max(150, min(size / 10, 500_000))
    case "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "avif":
      return max(258, min(size / 1500, 2048))
    case "mp3", "m4a", "wav", "aac", "ogg", "amr", "flac":
      return max(64, min(size / 512, 200_000))
    case "mp4", "mov", "webm", "mkv":
      return max(256, min(size / 1200, 300_000))
    case "zip", "tar", "gz", "tgz", "7z", "rar", "exe", "dmg", "apk", "bin":
      return 0
    default:
      return max(1, size / 4)
    }
  }

  public static func validate(
    name: String, size: Int64, existing: [DraftFile], isRelay: Bool = false
  ) -> String? {
    if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return String(localized: "文件名无效")
    }
    if size <= 0 {
      return String(localized: "文件为空：\(name)")
    }
    if existing.count >= maxFilesPerMessage {
      return String(localized: "一条消息最多附带 \(maxFilesPerMessage) 个文件")
    }
    let directCap = configuredMaxUploadBytes
    let fileCap = maxFileBytes(isRelay: isRelay)
    let relayCapped = isRelay && directCap > fileCap
    if size > fileCap {
      let capMB = fileCap / 1024 / 1024
      if relayCapped {
        return String(localized: "当前通过中继连接，单文件上限 \(capMB)MB（局域网直连最高 \(configuredMaxUploadMB)MB）：\(name)")
      }
      return String(localized: "文件超过 \(capMB)MB：\(name)")
    }
    let hasMedia = isLargeMediaName(name) || existing.contains { isLargeMediaName($0.name) }
    let totalCap = max(hasMedia ? maxMediaTotalBytes : maxTotalBytes, directCap * 2)
    let existingBytes = existing.reduce(Int64(0)) { $0 + $1.size }
    if existingBytes + size > totalCap {
      return String(localized: "附件总大小超过 \(totalCap / 1024 / 1024)MB")
    }
    return nil
  }

  public static func formatBlock(_ files: [DraftFile]) -> String {
    let lines = files.compactMap(\.line).filter { !$0.isEmpty }
    guard !lines.isEmpty else { return "" }
    return localizedBlockHeader + "\n" + lines.joined(separator: "\n")
  }

  public static func appendBlock(to text: String, files: [DraftFile]) -> String {
    let block = formatBlock(files)
    guard !block.isEmpty else { return text }
    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return block }
    var base = text
    while base.hasSuffix("\n") { base.removeLast() }
    return base + "\n\n" + block
  }

  public struct ParsedFile: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let attachmentId: String?
    public let name: String
    public let ext: String
    public let sizeLabel: String
  }

  private static let lineRegex = try! NSRegularExpression(
    pattern: #"^- (.+) \(([^,()]*), ([^()]+)\)$"#
  )

  private static func lastHeaderRange(in text: String) -> Range<String.Index>? {
    var best: Range<String.Index>? = nil
    for header in [localizedBlockHeader] + knownBlockHeaders {
      if let r = text.range(of: header, options: .backwards) {
        if best == nil || r.lowerBound > best!.lowerBound { best = r }
      }
    }
    let ns = text as NSString
    let matches = structuralHeaderRegex.matches(
      in: text, range: NSRange(location: 0, length: ns.length))
    if let last = matches.last, last.numberOfRanges >= 2,
      let r = Range(last.range(at: 1), in: text)
    {
      if best == nil || r.lowerBound > best!.lowerBound { best = r }
    }
    return best
  }

  public static func parseBlock(_ text: String) -> (body: String, files: [ParsedFile]) {
    guard let headerRange = lastHeaderRange(in: text) else { return (text, []) }
    let tail = text[headerRange.upperBound...].trimmingCharacters(in: .newlines)
    var files: [ParsedFile] = []
    for raw in tail.components(separatedBy: "\n") {
      let line = raw.trimmingCharacters(in: .whitespaces)
      let ns = line as NSString
      guard let m = lineRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
        m.numberOfRanges == 4
      else { continue }
      let path = ns.substring(with: m.range(at: 1))
      var name = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
      var extractedId: String? = nil
      if name.count > 17 {
        let idx = name.index(name.startIndex, offsetBy: 16)
        let prefix = name[name.startIndex..<idx]
        if name[idx] == "-" && prefix.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) {
          extractedId = String(prefix)
          name = String(name[name.index(after: idx)...])
        }
      }
      let rawSize = ns.substring(with: m.range(at: 3))
      let localizedSize = (rawSize == "已上传") ? String(localized: "已上传") : rawSize
      files.append(
        ParsedFile(
          path: path,
          attachmentId: extractedId,
          name: name,
          ext: ns.substring(with: m.range(at: 2)),
          sizeLabel: localizedSize
        ))
    }
    guard !files.isEmpty else { return (text, []) }
    let body = String(text[text.startIndex..<headerRange.lowerBound])
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return (body, files)
  }

  public static func formatFileSize(_ bytes: Int64) -> String {
    if bytes >= 1 << 20 { return String(format: "%.1f MB", Double(bytes) / 1_048_576.0) }
    if bytes >= 1 << 10 { return "\(Int((Double(bytes) / 1024.0).rounded())) KB" }
    return "\(bytes) B"
  }

  /// Validates an attachment identifier before interpolating it into a single URL path segment.
  /// Rejects empty values, traversal/separators (`/`, `\`, `..`), query/fragment delimiters,
  /// percent-escapes, and whitespace/control characters.
  public static func validatedAttachmentPathSegment(_ rawID: String) -> String? {
    guard !rawID.isEmpty, rawID.utf8.count <= 128 else { return nil }
    guard rawID.unicodeScalars.allSatisfy({ scalar in
      (scalar.value >= 0x30 && scalar.value <= 0x39)
        || (scalar.value >= 0x41 && scalar.value <= 0x5A)
        || (scalar.value >= 0x61 && scalar.value <= 0x7A)
        || scalar.value == 0x2D
        || scalar.value == 0x5F
    }) else { return nil }
    return rawID
  }

  /// Sanitizes an untrusted filename for local temporary preview/share storage while preserving
  /// its file extension for QuickLook and eliminating path separators, control chars, and dot-only names.
  public static func sanitizedPreviewFilename(
    _ rawName: String, fallback: String = "attachment"
  ) -> String {
    let normalized = rawName.replacingOccurrences(of: "\\", with: "/")
    let leaf = normalized.split(separator: "/").last.map(String.init) ?? ""
    var cleaned = ""
    cleaned.reserveCapacity(leaf.count)
    for scalar in leaf.unicodeScalars {
      if scalar.value < 0x20 || scalar.value == 0x7F || scalar == ":" {
        cleaned.append("_")
      } else {
        cleaned.unicodeScalars.append(scalar)
      }
    }
    cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    while cleaned.hasPrefix(".") {
      cleaned.removeFirst()
    }
    if cleaned.isEmpty || cleaned.allSatisfy({ $0 == "." || $0 == " " }) {
      return fallback
    }
    if cleaned.utf8.count > 160 {
      let ext = (cleaned as NSString).pathExtension
      let stem = (cleaned as NSString).deletingPathExtension
      let suffix = (!ext.isEmpty && ext.utf8.count <= 16) ? ".\(ext)" : ""
      let budget = max(16, 160 - suffix.utf8.count)
      var truncated = ""
      var bytes = 0
      for ch in stem {
        let len = String(ch).utf8.count
        if bytes + len > budget { break }
        truncated.append(ch)
        bytes += len
      }
      cleaned = (truncated.isEmpty ? fallback : truncated) + suffix
    }
    return cleaned
  }
}

/// Manages short-lived, file-protected temporary preview files under `tmp/modex_preview/<uuid>/`.
enum AttachmentPreviewTempStore {
  static let previewRootName = "modex_preview"

  static func previewRootURL(baseTempDir: URL = FileManager.default.temporaryDirectory) -> URL {
    baseTempDir.appendingPathComponent(previewRootName, isDirectory: true)
  }

  static func writeProtectedPreviewFile(
    data: Data,
    name: String,
    baseTempDir: URL = FileManager.default.temporaryDirectory
  ) throws -> URL {
    let fm = FileManager.default
    let root = previewRootURL(baseTempDir: baseTempDir)
    let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let safeName = AttachmentRules.sanitizedPreviewFilename(name)
    let fileURL = dir.appendingPathComponent(safeName, isDirectory: false)
    guard ShareExtensionHandoff.isPathContained(fileURL, inside: dir, resolveSymlinks: false),
      ShareExtensionHandoff.isPathContained(dir, inside: root, resolveSymlinks: false)
    else {
      try? fm.removeItem(at: dir)
      throw CocoaError(.fileWriteInvalidFileName)
    }
    do {
      try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
      return fileURL
    } catch {
      try? fm.removeItem(at: dir)
      throw error
    }
  }

  static func removePreviewFile(
    _ fileURL: URL?,
    baseTempDir: URL = FileManager.default.temporaryDirectory
  ) {
    guard let fileURL else { return }
    let root = previewRootURL(baseTempDir: baseTempDir)
    let parentDir = fileURL.deletingLastPathComponent()
    if ShareExtensionHandoff.isPathContained(parentDir, inside: root, resolveSymlinks: false) {
      try? FileManager.default.removeItem(at: parentDir)
    } else if ShareExtensionHandoff.isPathContained(fileURL, inside: root, resolveSymlinks: false) {
      try? FileManager.default.removeItem(at: fileURL)
    }
  }

  static func clearAllPreviewFiles(baseTempDir: URL = FileManager.default.temporaryDirectory) {
    try? FileManager.default.removeItem(at: previewRootURL(baseTempDir: baseTempDir))
  }
}

/// Manages local staging copies and lightweight metadata of draft attachments under `Caches/modex_draft_files/`.
final class DraftFileStore: @unchecked Sendable {
  static let shared = DraftFileStore()

  private let lock = NSLock()

  private init() {}

  private var rootDir: URL {
    let base =
      FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return base.appendingPathComponent("modex_draft_files", isDirectory: true)
  }

  private func safeKeyDir(_ key: String) -> URL {
    let clean = key.map { c -> Character in
      c.isASCII && (c.isLetter || c.isNumber || c == "-" || c == "_") ? c : "_"
    }
    let folder = String(clean).prefix(64)
    return rootDir.appendingPathComponent(folder.isEmpty ? "default" : String(folder), isDirectory: true)
  }

  func draftDir(for key: String) -> URL {
    let dir = safeKeyDir(key)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  func localURL(for file: DraftFile, key: String) -> URL {
    safeKeyDir(key).appendingPathComponent(file.fileName)
  }

  func copyIntoDraft(from sourceURL: URL, displayName: String, key: String) -> (fileName: String, size: Int64)? {
    let fm = FileManager.default
    let dir = draftDir(for: key)
    let safeName = displayName
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "\\", with: "_")
      .replacingOccurrences(of: ":", with: "_")
      .prefix(100)
    let storedName = "\(UUID().uuidString.prefix(8))-\(safeName.isEmpty ? "file" : String(safeName))"
    let dst = dir.appendingPathComponent(storedName)
    guard ShareExtensionHandoff.isPathContained(dst, inside: dir, resolveSymlinks: false) else {
      return nil
    }
    let scoped = sourceURL.startAccessingSecurityScopedResource()
    defer { if scoped { sourceURL.stopAccessingSecurityScopedResource() } }
    do {
      if fm.fileExists(atPath: dst.path) { try? fm.removeItem(at: dst) }
      try fm.copyItem(at: sourceURL, to: dst)
      try? fm.setAttributes(
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
        ofItemAtPath: dst.path)
      let size = ((try? fm.attributesOfItem(atPath: dst.path))?[.size] as? NSNumber)?.int64Value ?? 0
      return (storedName, size)
    } catch {
      try? fm.removeItem(at: dst)
      return nil
    }
  }

  func saveMetadata(_ files: [DraftFile], key: String, confirm: Bool) {
    guard !key.isEmpty else { return }
    let metaURL = safeKeyDir(key).appendingPathComponent(".meta.json")
    lock.lock()
    defer { lock.unlock() }
    if files.isEmpty {
      try? FileManager.default.removeItem(at: metaURL)
      return
    }
    _ = draftDir(for: key)
    var stored = files
    for i in stored.indices {
      stored[i].needsPermissionConfirmation = confirm ? true : nil
    }
    if let data = try? JSONEncoder().encode(stored) {
      try? data.write(to: metaURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
  }

  func loadMetadata(key: String) -> [DraftFile] {
    guard !key.isEmpty else { return [] }
    let metaURL = safeKeyDir(key).appendingPathComponent(".meta.json")
    lock.lock()
    defer { lock.unlock() }
    guard let data = try? Data(contentsOf: metaURL),
      let files = try? JSONDecoder().decode([DraftFile].self, from: data)
    else { return [] }
    let fm = FileManager.default
    return files.filter { f in
      f.isUploaded || fm.fileExists(atPath: localURL(for: f, key: key).path)
    }
  }

  func removeFile(_ file: DraftFile, key: String) {
    let url = localURL(for: file, key: key)
    if ShareExtensionHandoff.isPathContained(url, inside: safeKeyDir(key), resolveSymlinks: false) {
      try? FileManager.default.removeItem(at: url)
    }
  }

  func clearDraft(key: String) {
    guard !key.isEmpty else { return }
    lock.lock()
    defer { lock.unlock() }
    try? FileManager.default.removeItem(at: safeKeyDir(key))
  }

  func clearAll() {
    lock.lock()
    defer { lock.unlock() }
    try? FileManager.default.removeItem(at: rootDir)
  }
}
