// Two-tier session, media, and Markdown document-link caches adapted from
// Multigravity's CacheManager+SessionAndMedia. See ../Multigravity-LICENSE.txt.
import CryptoKit
import Foundation
import UIKit

// MARK: - Configurable Cache Policy

enum ModexCachePolicy {
  static let retentionDaysKey = "cache.retentionDays"
  static let mediaLimitMBKey = "cache.mediaLimitMB"
  static let defaultRetentionDays = 7
  static let defaultMediaLimitMB = 256
  static let retentionDayOptions = [1, 3, 7, 14, 30]
  static let mediaLimitMBOptions = [64, 128, 256, 512]

  static var retentionDays: Int {
    let raw = UserDefaults.standard.integer(forKey: retentionDaysKey)
    return raw > 0 ? min(max(raw, 1), 365) : defaultRetentionDays
  }

  static var retentionSeconds: TimeInterval {
    TimeInterval(retentionDays) * 86_400
  }

  static var mediaLimitMB: Int {
    let raw = UserDefaults.standard.integer(forKey: mediaLimitMBKey)
    return raw > 0 ? min(max(raw, 32), 4096) : defaultMediaLimitMB
  }

  static var mediaLimitBytes: Int64 {
    Int64(mediaLimitMB) * 1024 * 1024
  }
}

// MARK: - Persistent Session Cache (L1 Memory LRU + L2 Protected Disk JSON)

struct CachedModexSession: Codable {
  let deviceID: String
  let threadID: String
  let turns: [ChatTurn]
  let cursor: String
  let itemsRevision: String?
  let earlier: [OutlineRow]?
  let settings: ChatSettings?
  let canReadWorkspace: Bool
  let canReadDocuments: Bool
  let canSearchFiles: Bool
  let canReadChanges: Bool
  let canFork: Bool
  let canSwitchMode: Bool
  let canCompact: Bool
  let savedAt: Date

  init(
    deviceID: String,
    threadID: String,
    turns: [ChatTurn],
    cursor: String,
    itemsRevision: String? = nil,
    earlier: [OutlineRow]?,
    settings: ChatSettings?,
    canReadWorkspace: Bool,
    canReadDocuments: Bool,
    canSearchFiles: Bool,
    canReadChanges: Bool,
    canFork: Bool,
    canSwitchMode: Bool,
    canCompact: Bool,
    savedAt: Date
  ) {
    self.deviceID = deviceID
    self.threadID = threadID
    self.turns = turns
    self.cursor = cursor
    self.itemsRevision = itemsRevision
    self.earlier = earlier
    self.settings = settings
    self.canReadWorkspace = canReadWorkspace
    self.canReadDocuments = canReadDocuments
    self.canSearchFiles = canSearchFiles
    self.canReadChanges = canReadChanges
    self.canFork = canFork
    self.canSwitchMode = canSwitchMode
    self.canCompact = canCompact
    self.savedAt = savedAt
  }

  func withSavedAt(_ date: Date) -> CachedModexSession {
    CachedModexSession(
      deviceID: deviceID, threadID: threadID, turns: turns, cursor: cursor,
      itemsRevision: itemsRevision, earlier: earlier, settings: settings,
      canReadWorkspace: canReadWorkspace, canReadDocuments: canReadDocuments,
      canSearchFiles: canSearchFiles, canReadChanges: canReadChanges,
      canFork: canFork, canSwitchMode: canSwitchMode, canCompact: canCompact,
      savedAt: date)
  }
}

final class ModexSessionCache: @unchecked Sendable {
  static let shared = ModexSessionCache()

  private static let maxMemSessions = 16
  private static let maxDiskSessionsPerDevice = 120
  private static let maxDiskBytesPerDevice: Int64 = 128 * 1024 * 1024
  private static let idleWriteDelay: TimeInterval = 2.5
  private static let streamingWriteDelay: TimeInterval = 12.0
  private static let pruneMinInterval: TimeInterval = 180.0

  private let lock = NSLock()
  private let ioQueue = DispatchQueue(label: "com.modex.cache.session.io", qos: .utility)
  private let prewarmQueue = DispatchQueue(label: "com.modex.cache.prewarm", qos: .utility)
  private let rootDir: URL
  private let decoder = JSONDecoder()
  private let deterministicEncoder: JSONEncoder = {
    let enc = JSONEncoder()
    enc.outputFormatting = [.sortedKeys]
    return enc
  }()

  private var memSessions: [String: CachedModexSession] = [:]
  private var memOrder: [String] = []
  private var pendingWrites: [String: CachedModexSession] = [:]
  private var pendingTimers: [String: (item: DispatchWorkItem, isStreaming: Bool)] = [:]
  private var lastFileDigests: [String: Data] = [:]
  private var lastSavedDates: [String: Date] = [:]
  private var lastPrunedAt: Date = .distantPast
  private var prewarmedKeys = Set<String>()
  private nonisolated(unsafe) var memoryWarningObserver: NSObjectProtocol?
  private nonisolated(unsafe) var backgroundObserver: NSObjectProtocol?

  private init() {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    rootDir = caches.appendingPathComponent("ModexCache", isDirectory: true)
    try? FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
    memoryWarningObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didReceiveMemoryWarningNotification,
      object: nil,
      queue: nil
    ) { [weak self] _ in
      self?.clearMemoryOnly()
    }
    backgroundObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didEnterBackgroundNotification,
      object: nil,
      queue: nil
    ) { [weak self] _ in
      self?.flushPendingWrites()
    }
  }

  deinit {
    if let obs = memoryWarningObserver { NotificationCenter.default.removeObserver(obs) }
    if let obs = backgroundObserver { NotificationCenter.default.removeObserver(obs) }
  }

  nonisolated static func stableHash(_ raw: String) -> String {
    let digest = SHA256.hash(data: Data(raw.utf8))
    return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
  }

  private func key(deviceID: String, threadID: String) -> String {
    "\(deviceID)|\(threadID)"
  }

  private func sessionsDir(forDeviceID deviceID: String) -> URL {
    rootDir
      .appendingPathComponent(Self.stableHash(deviceID), isDirectory: true)
      .appendingPathComponent("sessions", isDirectory: true)
  }

  private func fileURL(deviceID: String, threadID: String) -> URL {
    sessionsDir(forDeviceID: deviceID)
      .appendingPathComponent("\(Self.stableHash(threadID)).json")
  }

  private func insertMemLocked(_ session: CachedModexSession, forKey k: String) {
    memSessions[k] = session
    if let idx = memOrder.firstIndex(of: k) {
      memOrder.remove(at: idx)
    }
    memOrder.append(k)
    while memOrder.count > Self.maxMemSessions {
      let oldest = memOrder.removeFirst()
      memSessions.removeValue(forKey: oldest)
    }
  }

  /// Synchronous O(1) memory lookup — safe to call from `Conversation.init`.
  func loadMemory(deviceID: String, threadID: String) -> CachedModexSession? {
    guard !deviceID.isEmpty, !threadID.isEmpty else { return nil }
    let k = key(deviceID: deviceID, threadID: threadID)
    lock.lock()
    defer { lock.unlock() }
    if let hit = pendingWrites[k] ?? memSessions[k] {
      if let idx = memOrder.firstIndex(of: k) {
        memOrder.remove(at: idx)
        memOrder.append(k)
      }
      return hit
    }
    return nil
  }

  /// Off-main-thread disk lookup (checks memory first).
  func loadAsync(deviceID: String, threadID: String) async -> CachedModexSession? {
    if let mem = loadMemory(deviceID: deviceID, threadID: threadID) {
      return mem
    }
    guard !deviceID.isEmpty, !threadID.isEmpty else { return nil }
    let k = key(deviceID: deviceID, threadID: threadID)
    let url = fileURL(deviceID: deviceID, threadID: threadID)
    return await withCheckedContinuation { continuation in
      ioQueue.async { [weak self] in
        guard let self else {
          continuation.resume(returning: nil)
          return
        }
        guard let data = try? Data(contentsOf: url),
          let decoded = try? self.decoder.decode(CachedModexSession.self, from: data),
          decoded.deviceID == deviceID, decoded.threadID == threadID
        else {
          continuation.resume(returning: nil)
          return
        }
        self.lock.lock()
        self.insertMemLocked(decoded, forKey: k)
        let pathKey = url.standardizedFileURL.path
        if self.lastSavedDates[pathKey] == nil {
          self.lastSavedDates[pathKey] = decoded.savedAt
        }
        self.lock.unlock()
        continuation.resume(returning: decoded)
      }
    }
  }

  /// Saves to L1 memory immediately and schedules a SHA-256 deduplicated background disk write.
  func save(_ session: CachedModexSession, isStreaming: Bool) {
    guard !session.deviceID.isEmpty, !session.threadID.isEmpty, !session.turns.isEmpty else { return }
    let k = key(deviceID: session.deviceID, threadID: session.threadID)
    var workToSchedule: (DispatchWorkItem, TimeInterval)?

    lock.lock()
    insertMemLocked(session, forKey: k)
    pendingWrites[k] = session
    let existing = pendingTimers[k]
    let shouldSchedule: Bool
    if let existing {
      if existing.isStreaming && !isStreaming {
        existing.item.cancel()
        pendingTimers.removeValue(forKey: k)
        shouldSchedule = true
      } else {
        shouldSchedule = false
      }
    } else {
      shouldSchedule = true
    }
    if shouldSchedule {
      let delay = isStreaming ? Self.streamingWriteDelay : Self.idleWriteDelay
      let item = DispatchWorkItem { [weak self] in
        self?.writePending(forKey: k)
      }
      pendingTimers[k] = (item: item, isStreaming: isStreaming)
      workToSchedule = (item, delay)
    }
    lock.unlock()

    if let (item, delay) = workToSchedule {
      ioQueue.asyncAfter(deadline: .now() + delay, execute: item)
    }
  }

  func flushPendingWrites() {
    lock.lock()
    let snapshots = pendingWrites
    pendingWrites.removeAll()
    for entry in pendingTimers.values {
      entry.item.cancel()
    }
    pendingTimers.removeAll()
    lock.unlock()
    guard !snapshots.isEmpty else { return }
    ioQueue.async { [weak self] in
      guard let self else { return }
      for session in snapshots.values {
        self.writeSnapshotOnIOQueue(session)
      }
    }
  }

  /// Prewarms top recent sessions from disk into memory + pre-parses tail Markdown blocks & links
  /// on a background utility queue so opening a conversation hits 100% warm caches.
  func prewarmSessions(deviceID: String, threadIDs: [String]) {
    guard !deviceID.isEmpty, !threadIDs.isEmpty else { return }
    let candidates = Array(threadIDs.prefix(6))
    ioQueue.async { [weak self] in
      guard let self else { return }
      var markdownTexts: [String] = []
      markdownTexts.reserveCapacity(16)

      for (idx, tid) in candidates.enumerated() {
        let k = self.key(deviceID: deviceID, threadID: tid)
        self.lock.lock()
        let alreadyWarmed = self.prewarmedKeys.contains(k)
        let existingMem = self.memSessions[k]
        self.lock.unlock()
        if alreadyWarmed && existingMem != nil { continue }

        let session: CachedModexSession?
        if let existingMem {
          session = existingMem
        } else {
          let url = self.fileURL(deviceID: deviceID, threadID: tid)
          if let data = try? Data(contentsOf: url),
            let decoded = try? self.decoder.decode(CachedModexSession.self, from: data),
            decoded.deviceID == deviceID, decoded.threadID == tid
          {
            self.lock.lock()
            self.insertMemLocked(decoded, forKey: k)
            self.lock.unlock()
            session = decoded
          } else {
            session = nil
          }
        }

        guard let session else { continue }
        self.lock.lock()
        self.prewarmedKeys.insert(k)
        self.lock.unlock()

        if idx < 4 {
          var picked = 0
          for turn in session.turns.reversed() {
            for item in turn.items.reversed() where item.role == "assistant" {
              if item.text.utf16.count >= 60 {
                markdownTexts.append(item.text)
                picked += 1
                if picked >= 5 { break }
              }
            }
            if picked >= 5 { break }
          }
        }
      }

      if !markdownTexts.isEmpty {
        self.prewarmQueue.async {
          MarkdownBlockCache.shared.prewarmCompletedMessages(markdownTexts, maxTotalChars: 120_000)
          for text in markdownTexts where text.contains("](") || text.contains("][") {
            _ = DocumentLinkCache.shared.analyze(text)
          }
        }
      }
    }
  }

  func clearMemoryOnly() {
    lock.lock()
    memSessions.removeAll(keepingCapacity: false)
    memOrder.removeAll(keepingCapacity: false)
    prewarmedKeys.removeAll(keepingCapacity: false)
    lock.unlock()
  }

  func clear(deviceID: String) {
    guard !deviceID.isEmpty else { return }
    let prefix = deviceID + "|"
    let dir = rootDir.appendingPathComponent(Self.stableHash(deviceID), isDirectory: true)
    lock.lock()
    memSessions = memSessions.filter { !$0.key.hasPrefix(prefix) }
    memOrder.removeAll { $0.hasPrefix(prefix) }
    prewarmedKeys = prewarmedKeys.filter { !$0.hasPrefix(prefix) }
    for (k, entry) in pendingTimers where k.hasPrefix(prefix) {
      entry.item.cancel()
    }
    pendingTimers = pendingTimers.filter { !$0.key.hasPrefix(prefix) }
    pendingWrites = pendingWrites.filter { !$0.key.hasPrefix(prefix) }
    let dirPath = dir.standardizedFileURL.path
    lastFileDigests = lastFileDigests.filter { !$0.key.hasPrefix(dirPath) }
    lastSavedDates = lastSavedDates.filter { !$0.key.hasPrefix(dirPath) }
    lock.unlock()
    ioQueue.async {
      try? FileManager.default.removeItem(at: dir)
    }
  }

  func clearThread(deviceID: String, threadID: String) {
    guard !deviceID.isEmpty, !threadID.isEmpty else { return }
    let k = key(deviceID: deviceID, threadID: threadID)
    let url = fileURL(deviceID: deviceID, threadID: threadID)
    let pathKey = url.standardizedFileURL.path
    lock.lock()
    memSessions.removeValue(forKey: k)
    memOrder.removeAll { $0 == k }
    prewarmedKeys.remove(k)
    pendingTimers.removeValue(forKey: k)?.item.cancel()
    pendingWrites.removeValue(forKey: k)
    lastFileDigests.removeValue(forKey: pathKey)
    lastSavedDates.removeValue(forKey: pathKey)
    lock.unlock()
    ioQueue.async {
      try? FileManager.default.removeItem(at: url)
    }
  }

  func clearAll() {
    resetInMemoryState()
    let dir = rootDir
    ioQueue.async {
      try? FileManager.default.removeItem(at: dir)
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
  }

  private func resetInMemoryState() {
    lock.lock()
    memSessions.removeAll(keepingCapacity: false)
    memOrder.removeAll(keepingCapacity: false)
    prewarmedKeys.removeAll(keepingCapacity: false)
    for entry in pendingTimers.values { entry.item.cancel() }
    pendingTimers.removeAll(keepingCapacity: false)
    pendingWrites.removeAll(keepingCapacity: false)
    lastFileDigests.removeAll(keepingCapacity: false)
    lastSavedDates.removeAll(keepingCapacity: false)
    lock.unlock()
  }

  /// Computes total bytes occupied by session, media, and KaTeX formula caches off the main thread.
  func totalDiskUsageBytes() async -> Int64 {
    let dir = rootDir
    let katexDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appendingPathComponent("KaTeXFormulaCache", isDirectory: true)
    return await Task.detached(priority: .utility) {
      let fm = FileManager.default
      var total: Int64 = 0
      for target in [dir, katexDir].compactMap({ $0 }) {
        guard fm.fileExists(atPath: target.path),
          let enumerator = fm.enumerator(
            at: target,
            includingPropertiesForKeys: [
              .isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey,
            ],
            options: [.skipsHiddenFiles]
          )
        else { continue }
        while let item = enumerator.nextObject() as? URL {
          guard
            let values = try? item.resourceValues(forKeys: [
              .isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey,
            ]),
            values.isRegularFile == true
          else { continue }
          let size = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0
          total += Int64(max(0, size))
        }
      }
      return total
    }.value
  }

  /// Immediately applies updated retention limits across all cached device directories off-main.
  func pruneAllDevicesAsync() async {
    let dir = rootDir
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      ioQueue.async { [weak self] in
        defer { continuation.resume() }
        guard let self else { return }
        let fm = FileManager.default
        guard
          let deviceDirs = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        else { return }
        for devDir in deviceDirs {
          let sessions = devDir.appendingPathComponent("sessions", isDirectory: true)
          if fm.fileExists(atPath: sessions.path) {
            self.pruneDeviceSessions(in: sessions)
          }
        }
        self.lock.lock()
        self.lastPrunedAt = Date()
        self.lock.unlock()
      }
    }
  }

  /// Purges session disk cache, media disk cache, and all in-memory image/markdown/document caches.
  func clearAllLocalCaches() async {
    resetInMemoryState()
    ModexMediaDiskCache.shared.resetTrackingOnly()
    ModexImageCache.shared.clearAll()
    MarkdownBlockCache.shared.clearAll()
    InlineMarkdownCache.shared.clearAll()
    CodeSyntaxHighlighter.clearCache()
    DocumentLinkCache.shared.clearAll()

    let dir = rootDir
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      ioQueue.async {
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        AttachmentPreviewTempStore.clearAllPreviewFiles()
        continuation.resume()
      }
    }
    await ModexMediaDiskCache.shared.clearAllAsync()
    await KaTeXRenderEngine.shared.clearDiskCacheAsync()
  }

  private func writePending(forKey k: String) {
    lock.lock()
    let session = pendingWrites.removeValue(forKey: k)
    pendingTimers.removeValue(forKey: k)
    lock.unlock()
    guard let session else { return }
    writeSnapshotOnIOQueue(session)
  }

  private func writeSnapshotOnIOQueue(_ session: CachedModexSession) {
    let dir = sessionsDir(forDeviceID: session.deviceID)
    let url = fileURL(deviceID: session.deviceID, threadID: session.threadID)
    let pathKey = url.standardizedFileURL.path

    lock.lock()
    let canonicalSavedAt = lastSavedDates[pathKey] ?? session.savedAt
    lock.unlock()

    let normalized = session.withSavedAt(canonicalSavedAt)
    guard let data = try? deterministicEncoder.encode(normalized) else { return }
    let digest = Data(SHA256.hash(data: data))

    lock.lock()
    let unchanged = lastFileDigests[pathKey] == digest
    lock.unlock()
    if unchanged && FileManager.default.fileExists(atPath: url.path) {
      return
    }

    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    do {
      try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    } catch {
      return
    }

    lock.lock()
    lastFileDigests[pathKey] = digest
    lastSavedDates[pathKey] = canonicalSavedAt
    let now = Date()
    let shouldPrune = now.timeIntervalSince(lastPrunedAt) >= Self.pruneMinInterval
    if shouldPrune { lastPrunedAt = now }
    lock.unlock()

    if shouldPrune {
      pruneDeviceSessions(in: dir)
    }
  }

  private func pruneDeviceSessions(in dir: URL) {
    let fm = FileManager.default
    guard let urls = try? fm.contentsOfDirectory(
      at: dir,
      includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
      options: [.skipsHiddenFiles]
    ) else { return }

    let now = Date()
    let cutoff = now.addingTimeInterval(-ModexCachePolicy.retentionSeconds)
    var alive: [(url: URL, date: Date, size: Int64)] = []
    var totalBytes: Int64 = 0
    var removed: [String] = []

    for u in urls where u.pathExtension == "json" {
      let rv = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
      let date = rv?.contentModificationDate ?? .distantPast
      let size = Int64(rv?.fileSize ?? 0)
      if date < cutoff {
        try? fm.removeItem(at: u)
        removed.append(u.standardizedFileURL.path)
      } else {
        alive.append((u, date, size))
        totalBytes += size
      }
    }

    if alive.count > Self.maxDiskSessionsPerDevice || totalBytes > Self.maxDiskBytesPerDevice {
      let sorted = alive.sorted { $0.date < $1.date }
      var count = alive.count
      for stale in sorted {
        guard count > Self.maxDiskSessionsPerDevice || totalBytes > Self.maxDiskBytesPerDevice else { break }
        try? fm.removeItem(at: stale.url)
        removed.append(stale.url.standardizedFileURL.path)
        count -= 1
        totalBytes -= stale.size
      }
    }

    if !removed.isEmpty {
      lock.lock()
      for p in removed {
        lastFileDigests.removeValue(forKey: p)
        lastSavedDates.removeValue(forKey: p)
      }
      lock.unlock()
    }
  }
}

// MARK: - Persistent Media Disk Cache (L2 Rolling LRU) + Request Coalescer

final class ModexMediaDiskCache: @unchecked Sendable {
  static let shared = ModexMediaDiskCache()

  private static let pruneMinInterval: TimeInterval = 300.0
  private static let touchMinInterval: TimeInterval = 600.0

  private let lock = NSLock()
  private let ioQueue = DispatchQueue(label: "com.modex.cache.media.io", qos: .utility)
  private let rootDir: URL
  private var lastTouched: [String: Date] = [:]
  private var lastPrunedAt: Date = .distantPast

  private init() {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    rootDir = caches.appendingPathComponent("ModexCache", isDirectory: true)
  }

  private func mediaDir(forDeviceID deviceID: String) -> URL {
    rootDir
      .appendingPathComponent(ModexSessionCache.stableHash(deviceID), isDirectory: true)
      .appendingPathComponent("media", isDirectory: true)
  }

  private func fileURL(deviceID: String, cacheKey: String) -> URL {
    mediaDir(forDeviceID: deviceID)
      .appendingPathComponent(ModexSessionCache.stableHash(cacheKey) + ".img")
  }

  nonisolated func readDataSync(deviceID: String, cacheKey: String) -> Data? {
    guard !deviceID.isEmpty, !cacheKey.isEmpty else { return nil }
    let url = fileURL(deviceID: deviceID, cacheKey: cacheKey)
    let fm = FileManager.default
    guard fm.fileExists(atPath: url.path) else { return nil }
    let now = Date()
    let cutoff = now.addingTimeInterval(-ModexCachePolicy.retentionSeconds)
    if let mdate = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
      mdate < cutoff
    {
      try? fm.removeItem(at: url)
      return nil
    }
    guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
    let stdPath = url.standardizedFileURL.path
    var shouldTouch = false
    lock.lock()
    if let last = lastTouched[stdPath] {
      if now.timeIntervalSince(last) >= Self.touchMinInterval {
        lastTouched[stdPath] = now
        shouldTouch = true
      }
    } else {
      lastTouched[stdPath] = now
      shouldTouch = true
    }
    lock.unlock()
    if shouldTouch {
      ioQueue.async {
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
      }
    }
    return data
  }

  func store(_ data: Data, deviceID: String, cacheKey: String) {
    guard !deviceID.isEmpty, !cacheKey.isEmpty, !data.isEmpty, data.count <= 10 << 20 else { return }
    let dir = mediaDir(forDeviceID: deviceID)
    let url = fileURL(deviceID: deviceID, cacheKey: cacheKey)
    ioQueue.async { [weak self] in
      guard let self else { return }
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      let now = Date()
      self.lock.lock()
      self.lastTouched[url.standardizedFileURL.path] = now
      let shouldPrune = now.timeIntervalSince(self.lastPrunedAt) >= Self.pruneMinInterval
      if shouldPrune { self.lastPrunedAt = now }
      self.lock.unlock()
      if shouldPrune {
        self.pruneMedia(in: dir)
      }
    }
  }

  func clear(deviceID: String) {
    guard !deviceID.isEmpty else { return }
    let dir = mediaDir(forDeviceID: deviceID)
    let prefix = dir.standardizedFileURL.path
    lock.lock()
    lastTouched = lastTouched.filter { !$0.key.hasPrefix(prefix) }
    lock.unlock()
    ioQueue.async {
      try? FileManager.default.removeItem(at: dir)
    }
  }

  fileprivate func resetTrackingOnly() {
    lock.lock()
    lastTouched.removeAll(keepingCapacity: false)
    lastPrunedAt = .distantPast
    lock.unlock()
  }

  func clearAllAsync() async {
    resetTrackingOnly()
    let dir = rootDir
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      ioQueue.async {
        let fm = FileManager.default
        if let deviceDirs = try? fm.contentsOfDirectory(
          at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        {
          for devDir in deviceDirs {
            let media = devDir.appendingPathComponent("media", isDirectory: true)
            if fm.fileExists(atPath: media.path) {
              try? fm.removeItem(at: media)
            }
          }
        }
        continuation.resume()
      }
    }
  }

  /// Immediately applies updated retention and media cap settings across all cached device directories off-main.
  func pruneAllDevicesAsync() async {
    let dir = rootDir
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      ioQueue.async { [weak self] in
        defer { continuation.resume() }
        guard let self else { return }
        let fm = FileManager.default
        guard
          let deviceDirs = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        else { return }
        for devDir in deviceDirs {
          let media = devDir.appendingPathComponent("media", isDirectory: true)
          if fm.fileExists(atPath: media.path) {
            self.pruneMedia(in: media)
          }
        }
        self.lock.lock()
        self.lastPrunedAt = Date()
        self.lock.unlock()
      }
    }
  }

  private func pruneMedia(in dir: URL) {
    let fm = FileManager.default
    guard let urls = try? fm.contentsOfDirectory(
      at: dir,
      includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
      options: [.skipsHiddenFiles]
    ) else { return }
    let now = Date()
    let cutoff = now.addingTimeInterval(-ModexCachePolicy.retentionSeconds)
    let limitBytes = ModexCachePolicy.mediaLimitBytes
    var alive: [(url: URL, date: Date, size: Int64)] = []
    var totalBytes: Int64 = 0
    for u in urls {
      let rv = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
      let date = rv?.contentModificationDate ?? .distantPast
      let size = Int64(rv?.fileSize ?? 0)
      if date < cutoff {
        try? fm.removeItem(at: u)
      } else {
        alive.append((u, date, size))
        totalBytes += size
      }
    }
    if totalBytes > limitBytes {
      for stale in alive.sorted(by: { $0.date < $1.date }) {
        guard totalBytes > limitBytes else { break }
        try? fm.removeItem(at: stale.url)
        totalBytes -= stale.size
      }
    }
  }
}

/// Deduplicates concurrent image loads for the exact same `(device, thread, source, tier)` key.
actor ModexImageRequestCoalescer {
  static let shared = ModexImageRequestCoalescer()

  private var inFlight: [String: Task<UIImage, Error>] = [:]

  func load(
    key: String,
    operation: @escaping @Sendable () async throws -> UIImage
  ) async throws -> UIImage {
    if let existing = inFlight[key] {
      return try await existing.value
    }
    let task = Task<UIImage, Error> {
      try await operation()
    }
    inFlight[key] = task
    defer {
      if inFlight[key] == task {
        inFlight.removeValue(forKey: key)
      }
    }
    return try await task.value
  }
}

// MARK: - Message Document/Image Link Analysis Cache

struct AnalyzedMessageLinks: Equatable, Sendable {
  static let empty = AnalyzedMessageLinks(
    allLinks: [],
    allImageRefs: [],
    linkedImages: [],
    nonImageDocs: [],
    imageCaptions: [:]
  )

  let allLinks: [DocumentReference]
  let allImageRefs: [DocumentReference]
  let linkedImages: [DocumentReference]
  let nonImageDocs: [DocumentReference]
  let imageCaptions: [String: String]
}

/// Eliminates redundant full-text `AttributedString(markdown:)` parses during `MessageBubble.body`.
final class DocumentLinkCache: @unchecked Sendable {
  static let shared = DocumentLinkCache()

  private struct Entry {
    let text: String
    let value: AnalyzedMessageLinks
    var generation: UInt64
  }

  private let lock = NSLock()
  private let maxEntries = 512
  private var generation: UInt64 = 0
  private var storage: [String: Entry] = [:]
  private nonisolated(unsafe) var memoryWarningObserver: NSObjectProtocol?

  private init() {
    memoryWarningObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didReceiveMemoryWarningNotification,
      object: nil,
      queue: nil
    ) { [weak self] _ in
      self?.clearAll()
    }
  }

  deinit {
    if let obs = memoryWarningObserver { NotificationCenter.default.removeObserver(obs) }
  }

  func clearAll() {
    lock.lock()
    storage.removeAll(keepingCapacity: false)
    lock.unlock()
  }

  func analyze(_ text: String) -> AnalyzedMessageLinks {
    guard text.contains("](") || text.contains("][") else {
      return .empty
    }
    guard text.utf8.count <= 128 * 1024 else {
      return .empty
    }

    let key = "\(text.utf8.count):\(text.hashValue)"
    lock.lock()
    if var hit = storage[key], hit.text == text {
      generation &+= 1
      hit.generation = generation
      storage[key] = hit
      lock.unlock()
      return hit.value
    }
    lock.unlock()

    // Single pass: scan explicit `![alt](path)` blocks + Foundation markdown links.
    let explicitBlocks = DocumentReference.imageBlocks(in: text)
    let explicitPaths = Set(explicitBlocks.map(\.ref.path))
    let captions = Dictionary(
      explicitBlocks.map { ($0.ref.path, $0.alt) },
      uniquingKeysWith: { first, _ in first }
    )
    let allLinks = DocumentReference.links(in: text)
    var allImages: [DocumentReference] = []
    var seenImages = Set<String>()
    for block in explicitBlocks where seenImages.insert(block.ref.path).inserted {
      allImages.append(block.ref)
    }
    var linkedImages: [DocumentReference] = []
    var nonImageDocs: [DocumentReference] = []
    for ref in allLinks {
      if ref.isImage {
        if seenImages.insert(ref.path).inserted {
          allImages.append(ref)
        }
        if !explicitPaths.contains(ref.path) {
          linkedImages.append(ref)
        }
      } else {
        nonImageDocs.append(ref)
      }
    }

    let result = AnalyzedMessageLinks(
      allLinks: allLinks,
      allImageRefs: allImages,
      linkedImages: linkedImages,
      nonImageDocs: nonImageDocs,
      imageCaptions: captions
    )

    lock.lock()
    if storage.count >= maxEntries,
      let oldest = storage.min(by: { $0.value.generation < $1.value.generation })?.key
    {
      storage.removeValue(forKey: oldest)
    }
    generation &+= 1
    storage[key] = Entry(text: text, value: result, generation: generation)
    lock.unlock()
    return result
  }
}
