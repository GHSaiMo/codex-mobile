import CryptoKit
import Foundation
import SwiftUI

extension Device {
  var isDemo: Bool {
    id == ModexDemoGateway.demoDeviceID
  }
}

/// Stateful, 100% offline in-memory gateway backing Modex iOS Offline Demo Mode.
/// Zero network traffic, zero Keychain mutation, zero external telemetry.
final class ModexDemoGateway: @unchecked Sendable {
  static let demoDeviceID = "modex-demo-host"
  static let demoPin = String(repeating: "0", count: 64)
  static let pinnedSectionID = "01984de2-8f74-7c91-a3b2-5c5e937cf318"
  static let shared = ModexDemoGateway()

  @inline(__always)
  func withLock<T>(_ body: () throws -> T) rethrows -> T {
    lock.lock()
    defer { lock.unlock() }
    return try body()
  }

  enum DemoLocale: Equatable {
    case zhHans, zhHant, en, ja

    static var current: DemoLocale {
      let preferred = (Bundle.main.preferredLocalizations.first ?? Locale.preferredLanguages.first ?? "zh-Hans")
        .replacingOccurrences(of: "_", with: "-")
        .lowercased()
      if preferred.hasPrefix("zh-hant")
        || preferred.contains("-hant")
        || preferred.hasPrefix("zh-tw")
        || preferred.hasPrefix("zh-hk")
        || preferred.hasPrefix("zh-mo")
      {
        return .zhHant
      }
      if preferred.hasPrefix("zh") { return .zhHans }
      if preferred.hasPrefix("ja") { return .ja }
      return .en
    }
  }

  static func t(_ zhHans: String, _ en: String) -> String {
    switch DemoLocale.current {
    case .zhHans, .zhHant: return zhHans
    case .en, .ja: return en
    }
  }

  static func t(_ zhHans: String, _ en: String, _ zhHant: String, _ ja: String) -> String {
    switch DemoLocale.current {
    case .zhHans: return zhHans
    case .zhHant: return zhHant
    case .ja: return ja
    case .en: return en
    }
  }

  /// Checks launch arguments (`-demoMode YES`, `-demoMode true`, `-demoMode 1`, `--demo-mode`).
  static func hasLaunchDemoFlag() -> Bool {
    let args = ProcessInfo.processInfo.arguments
    if args.contains("--demo-mode") { return true }
    if let idx = args.firstIndex(of: "-demoMode") {
      if idx + 1 < args.count {
        let value = args[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return value == "yes" || value == "true" || value == "1"
      }
      return true
    }
    return false
  }

  static var hostDisplayName: String {
    t(
      "MacBook Pro · 离线演示",
      "MacBook Pro · Offline Demo",
      "MacBook Pro · 離線演示",
      "MacBook Pro · オフラインデモ"
    )
  }

  // MARK: - Internal Models

  struct DemoDiffFile {
    let key: String
    let name: String
    let kind: String  // "update" | "add" | "delete"
    let moveTo: String?
    let diff: String
    let added: Int
    let removed: Int
  }

  struct DemoChangeRecord {
    let turnID: String
    let itemID: String
    let status: String
    let files: [DemoDiffFile]
  }

  struct DemoWorkspaceDoc {
    let relativePath: String
    let uri: String
    let content: String
  }

  struct DemoQueuedMessage {
    let id: String
    var text: String
    var version: String
  }

  struct DemoGoalState {
    var status: String
    var objective: String
    var tokensUsed: Int
    var timeUsedSeconds: Int
    var tokenBudget: Int?
    var version: String
  }

  struct DemoTerminalTask {
    let id: String
    let threadID: String
    let command: String
    let version: String
    let cpu: Double
    let rss: Int
  }

  struct DemoReviewState {
    let id: String
    let version: String
    let turnID: String
    let kind: String
    let command: String?
    let directory: String?
    let reason: String?
    let choices: [String]?
  }

  struct DemoThread {
    var chat: Snapshot.Chat
    var turns: [ChatTurn]
    var settings: ChatSettings
    var planSteps: [String: [PlanStep]]
    var pendingReview: DemoReviewState?
    var queue: [DemoQueuedMessage]
    var changes: [DemoChangeRecord]
    var goal: DemoGoalState?
    var memorySummary: String
    var usageTokens: Int
    var usageWindow: Int
    var usageInput: Int
    var usageCached: Int
    var usageOutput: Int
    var usageReasoning: Int
    var usageTotal: Int
    var forkParentID: String?
  }

  struct DemoQuotaAccount {
    let number: Int
    let id: String
    let label: String
    let workspace: String
    let kind: String  // "personal" | "workspace"
    let plan: String
    var primaryUsedPercent: Int
    let primaryWindowMins: Int
    var primaryResetOffsetSec: Int
    var secondaryUsedPercent: Int
    let secondaryWindowMins: Int
    var secondaryResetOffsetSec: Int
    var resetCreditsCount: Int
    let resetCreditExpireDays: Int
    let switchHandle: String
  }

  struct DemoMCPServer {
    let id: String
    let name: String
    let detail: String
    var configured: Bool
    var state: String
    let release: String
    var version: String
    let tools: [(name: String, description: String, params: [(name: String, type: String, required: Bool)])]
  }

  struct DemoSkillItem {
    let id: String
    let name: String
    let detail: String
    var enabled: Bool
    let scope: String
    var version: String?
  }

  struct DemoPluginItem {
    let id: String
    let name: String
    let detail: String
    var installed: Bool
    var enabled: Bool
    let market: String
    let release: String
    let developer: String
    let category: String
    var version: String
  }

  struct DemoScheduleItem {
    let id: String
    var name: String
    var prompt: String
    let threadID: String
    var active: Bool
    var muted: Bool
    var timing: ScheduleDraft
    var version: String
  }

  struct DemoHookItem {
    let id: String
    let name: String
    let detail: String
    let enabled: Bool
    let events: [String]
  }

  struct DemoMemoryState {
    var feature: Bool?
    var use: Bool?
    var generate: Bool?
    var count: Int
    var version: String
  }

  struct DemoPushChannelRecord {
    let id: String
    var type: String
    var name: String
    var enabled: Bool
    let source: String
    var lang: String
    var events: [String]
    var urlMasked: String
    var hasURL: Bool
    var hasSecret: Bool
    var hasBotToken: Bool
    var chatID: String
    var hasEncryptionKey: Bool
    var group: String
    var iconURL: String
    var autoRecall: Bool
    var clickMode: String
    var webBaseURL: String
  }

  struct DemoVoiceState {
    var configured: Bool
    var ready: Bool
    var baseUrl: String
    var model: String
    var language: String
    var prompt: String
    var trailingPunctuation: Bool
    var hasApiKey: Bool
    var maskedApiKey: String
    var displayName: String
    var currentRealtimeVoice: String
  }

  // MARK: - Mutable In-Memory State (Locked)

  let lock = NSLock()
  var isSeeded = false
  var seededLocale: DemoLocale = .zhHans
  var projects: [Snapshot.Project] = []
  var sections: [Snapshot.ThreadSection] = []
  var threads: [String: DemoThread] = [:]
  var threadOrder: [String] = []
  var terminals: [DemoTerminalTask] = []
  var quotaAccounts: [DemoQuotaAccount] = []
  var activeAccountIndex: Int = 0
  var mcpServers: [DemoMCPServer] = []
  var skills: [DemoSkillItem] = []
  var plugins: [DemoPluginItem] = []
  var schedules: [DemoScheduleItem] = []
  var hooks: [DemoHookItem] = []
  var memoryState = DemoMemoryState(feature: true, use: true, generate: true, count: 27, version: "mem-v1")
  var docsByPath: [String: DemoWorkspaceDoc] = [:]
  var pushSettings: ModexPushSettings = .defaultValue
  var pushChannels: [DemoPushChannelRecord] = []
  var voiceState = DemoVoiceState(
    configured: true,
    ready: true,
    baseUrl: "http://127.0.0.1:8000/v1",
    model: "FunAudioLLM/SenseVoiceSmall",
    language: "",
    prompt: "Modex, Codex, SwiftUI, E2EE, KaTeX, Mermaid",
    trailingPunctuation: false,
    hasApiKey: false,
    maskedApiKey: "",
    displayName: "Local SenseVoice",
    currentRealtimeVoice: "marin"
  )
  struct DemoStoredAttachment {
    let id: String
    let name: String
    let path: String
    let size: Int64
    let mime: String
    let sha256: String
    let kind: String
    let line: String
    let estimatedTokens: Int64
    let data: Data
  }

  var uploadedImages: [String: Data] = [:]
  var demoAttachments: [String: DemoStoredAttachment] = [:]
  var activeStreamTasks: [String: Task<Void, Never>] = [:]
  var subscribers: [String: [UUID: AsyncStream<ChatEvent>.Continuation]] = [:]
  var nextSequence: Int = 100

  private init() {}

  var demoDevice: Device {
    Device(
      host: Host(
        addresses: ["127.0.0.1"],
        port: 443,
        pin: Self.demoPin,
        relayURL: nil,
        e2eePub: nil,
        gatewayID: nil
      ),
      token: "modex-demo-local-token",
      name: Self.hostDisplayName,
      id: Self.demoDeviceID,
      alias: nil,
      e2eeKey: nil,
      grantVersion: "demo-v1"
    )
  }

  func ensureSeeded() {
    let locale = DemoLocale.current
    lock.lock()
    let needsSeed = !isSeeded || seededLocale != locale
    lock.unlock()
    if needsSeed {
      reset()
    }
  }

  func reset() {
    lock.lock()
    let tasks = Array(activeStreamTasks.values)
    activeStreamTasks.removeAll()
    for (_, map) in subscribers {
      for cont in map.values {
        cont.finish()
      }
    }
    subscribers.removeAll()
    uploadedImages.removeAll()
    demoAttachments.removeAll()
    isSeeded = false
    lock.unlock()

    for task in tasks {
      task.cancel()
    }

    lock.lock()
    seedLocked()
    isSeeded = true
    seededLocale = DemoLocale.current
    lock.unlock()
  }

  func nextID(_ prefix: String) -> String {
    nextSequence += 1
    return "\(prefix)-\(nextSequence)"
  }

  // MARK: - HTTP Router (100% Local In-Memory)

  func handleRequest(
    path rawPath: String,
    method: String,
    body: Data?,
    contentType: String
  ) async throws -> (Data, String) {
    ensureSeeded()

    // Parse path + query parameters cleanly
    let cleanRaw = rawPath.hasPrefix("/v1/") ? String(rawPath.dropFirst(4))
      : (rawPath.hasPrefix("/") ? String(rawPath.dropFirst()) : rawPath)
    let comps = URLComponents(string: "http://demo.local/" + cleanRaw)
    let endpoint = (comps?.path ?? cleanRaw).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    var query: [String: String] = [:]
    for item in comps?.queryItems ?? [] {
      query[item.name] = item.value ?? ""
    }

    let upperMethod = method.uppercased()
    let data: Data
    switch (upperMethod, endpoint) {
    case ("GET", "state"):
      data = try buildSnapshotJSON()
    case ("DELETE", "device"):
      data = Data("{}".utf8)
    case ("GET", "history"):
      data = try buildHistoryJSON(
        threadID: query["thread"] ?? "",
        cursor: query["cursor"] ?? "",
        archived: query["archived"] == "1"
      )
    case ("GET", "threads"):
      data = try buildThreadsPageJSON(
        archived: query["archived"] == "1",
        search: query["search"] ?? "",
        cursor: query["cursor"] ?? "",
        sort: query["sort"] ?? "updated_at"
      )
    case ("GET", "library"):
      data = try buildLibraryJSON(
        kind: query["kind"] ?? "",
        threadID: query["thread"] ?? "",
        refresh: query["refresh"] == "1"
      )
    case ("POST", "action"):
      data = try await handleAction(body: body)
    case ("GET", "details"):
      data = try buildDetailsJSON(threadID: query["thread"] ?? "")
    case ("GET", "queue"):
      data = try buildQueueJSON(threadID: query["thread"] ?? "")
    case ("GET", "outline"):
      data = try buildOutlineJSON(threadID: query["thread"] ?? "", cursor: query["cursor"] ?? "")
    case ("GET", "changes"):
      data = try buildChangesJSON(query: query)
    case ("GET", "workspace"):
      data = try buildWorkspaceJSON(query: query)
    case ("GET", "files"):
      data = try buildFilesJSON(threadID: query["thread"] ?? "", q: query["q"] ?? "")
    case ("GET", "image"):
      data = try buildImageJSON(query: query)
    case ("POST", "push/register"):
      data = try jsonData([
        "status": "ok",
        "device_id": Self.demoDeviceID,
        "delivery_mode": "local",
        "apns_ready": false,
      ])
    case ("GET", "push/settings"):
      data = try buildPushSettingsJSON()
    case ("PUT", "push/settings"):
      data = try updatePushSettingsJSON(body: body)
    case ("POST", "push/test"):
      data = Data("{\"status\":\"ok\"}".utf8)
    case ("GET", "push/channels"):
      data = try buildPushChannelsListJSON()
    case ("POST", "push/channels"):
      data = try createPushChannelJSON(body: body)
    case ("POST", "push/channels/test"):
      data = Data("{\"status\":\"ok\"}".utf8)
    case ("GET", "voice/settings"):
      data = try buildVoiceSettingsJSON(testConnection: false)
    case ("PUT", "voice/settings"):
      data = try updateVoiceSettingsJSON(body: body)
    case ("GET", "realtime/voices"):
      data = try buildRealtimeVoicesJSON()
    case ("PUT", "realtime/voice"):
      data = try updateRealtimeVoiceJSON(body: body)
    case ("POST", "realtime/start"):
      data = try jsonData([
        "error": Self.t(
          "离线演示模式下暂不建立实时语音通话，连接电脑端网关后可体验。",
          "Realtime voice calls require a live desktop gateway connection.",
          "離線演示模式下暫不建立即時語音通話，連線電腦端閘道後即可體驗。",
          "オフラインデモではリアルタイム音声通話は利用できません。デスクトップゲートウェイ接続後にお試しください。"
        )
      ])
    case ("POST", "realtime/audio"), ("POST", "realtime/text"), ("POST", "realtime/stop"):
      data = Data("{\"status\":\"ok\"}".utf8)
    case ("POST", "audio/dictate"):
      data = try jsonData([
        "text": Self.t(
          "请帮我检查这段代码的并发安全性",
          "Please review the concurrency safety of this implementation",
          "請幫我檢查這段程式碼的併發安全性",
          "この実装の並行安全性を確認してください"
        ),
        "latencyMs": 140,
      ])
    default:
      if endpoint.hasPrefix("push/channels/") {
        data = try handlePushChannelSubpath(endpoint: endpoint, method: upperMethod, body: body)
      } else if endpoint.hasPrefix("attachments/") {
        data = try handleDemoAttachmentRoute(endpoint: endpoint, method: upperMethod, query: query)
      } else {
        throw LinkFailure.rejected
      }
    }

    ModexConnectionPool.shared.recordActiveTransport(
      for: demoDevice.host, kind: .lan, endpoint: "127.0.0.1", rttMs: 1)
    return (data, "127.0.0.1")
  }

  // MARK: - SSE Event Stream

  func streamEvents(
    threadID: String,
    receive: @escaping @Sendable (ChatEvent) async -> Void
  ) async throws {
    ensureSeeded()

    let subID = UUID()
    let (stream, continuation) = AsyncStream<ChatEvent>.makeStream()
    continuation.onTermination = { [weak self] _ in
      guard let self else { return }
      self.lock.lock()
      self.subscribers[threadID]?.removeValue(forKey: subID)
      self.lock.unlock()
    }

    let initialEvents: [ChatEvent]? = withLock {
      guard let thread = threads[threadID] else { return nil }
      let events = buildInitialStreamEventsLocked(for: thread)
      subscribers[threadID, default: [:]][subID] = continuation
      return events
    }
    guard let initialEvents else {
      continuation.finish()
      throw LinkFailure.rejected
    }

    for event in initialEvents {
      try Task.checkCancellation()
      await receive(event)
    }

    for await event in stream {
      if Task.isCancelled { break }
      await receive(event)
    }
  }

  func broadcastLocked(_ threadID: String, event: ChatEvent) {
    guard let map = subscribers[threadID], !map.isEmpty else { return }
    for cont in map.values {
      cont.yield(event)
    }
  }

  func broadcast(_ threadID: String, dict: [String: Any]) {
    guard let event = decodeEvent(dict) else { return }
    lock.lock()
    broadcastLocked(threadID, event: event)
    lock.unlock()
  }

  func decodeEvent(_ dict: [String: Any]) -> ChatEvent? {
    guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
    return try? JSONDecoder().decode(ChatEvent.self, from: data)
  }

  func buildInitialStreamEventsLocked(for thread: DemoThread) -> [ChatEvent] {
    var out: [ChatEvent] = []
    let turnsJSON = thread.turns.map(encodeTurn)
    let snapshotDict: [String: Any] = [
      "kind": "snapshot",
      "title": thread.chat.title,
      "settings": [
        "mode": thread.settings.mode,
        "model": thread.settings.model,
        "effort": thread.settings.effort,
        "speed": thread.settings.speed ?? "default",
      ],
      "canSwitchMode": true,
      "canFork": true,
      "isFork": thread.chat.fork == true,
      "forkParentId": thread.forkParentID as Any,
      "canReadWorkspace": true,
      "canReadDocuments": true,
      "canReadChanges": true,
      "canSearchFiles": true,
      "canCompact": true,
      "history": [
        "turns": turnsJSON,
        "cursor": "",
      ],
    ]
    if let ev = decodeEvent(snapshotDict.compactMapValues { ($0 is NSNull) ? nil : $0 }) {
      out.append(ev)
    }

    // Plan checklist for the latest turn if present
    if let lastTurnID = thread.turns.last?.id,
      let steps = thread.planSteps[lastTurnID], !steps.isEmpty
    {
      let planDict: [String: Any] = [
        "kind": "plan",
        "turnId": lastTurnID,
        "steps": steps.map { ["step": $0.step, "status": $0.status] },
      ]
      if let ev = decodeEvent(planDict) { out.append(ev) }
    }

    // Context usage meter
    let usageDict: [String: Any] = [
      "kind": "usage",
      "tokens": thread.usageTokens,
      "window": thread.usageWindow,
      "input": thread.usageInput,
      "cached": thread.usageCached,
      "output": thread.usageOutput,
      "reasoning": thread.usageReasoning,
      "total": thread.usageTotal,
    ]
    if let ev = decodeEvent(usageDict) { out.append(ev) }

    // Active pending approval / question card
    if let review = thread.pendingReview, thread.turns.last?.status == "inProgress" {
      let reviewDict: [String: Any] = [
        "kind": "review",
        "review": encodeReview(review),
      ]
      if let ev = decodeEvent(reviewDict) { out.append(ev) }
    }

    return out
  }

  // MARK: - JSON Encoding Helpers

  func jsonData(_ object: Any) throws -> Data {
    try JSONSerialization.data(withJSONObject: object, options: [])
  }

  func encodeChat(_ chat: Snapshot.Chat) -> [String: Any] {
    var d: [String: Any] = [
      "id": chat.id,
      "title": chat.title,
      "project": chat.project,
      "active": chat.active,
    ]
    if let v = chat.updated { d["updated"] = v }
    if let v = chat.created { d["created"] = v }
    if let v = chat.model { d["model"] = v }
    if let v = chat.state { d["state"] = v }
    if let v = chat.branch { d["branch"] = v }
    if let v = chat.unread { d["unread"] = v }
    if let v = chat.fork { d["fork"] = v }
    if let v = chat.queuedCount { d["queuedCount"] = v }
    if let v = chat.runningCommand { d["runningCommand"] = v }
    if let v = chat.isArchived { d["isArchived"] = v }
    if let v = chat.pinned { d["pinned"] = v }
    if let v = chat.sectionId { d["sectionId"] = v }
    if let v = chat.sectionPosition { d["sectionPosition"] = v }
    return d
  }

  func encodeItem(_ item: ChatItem) -> [String: Any] {
    var d: [String: Any] = [
      "id": item.id,
      "role": item.role,
      "text": item.text,
    ]
    if let v = item.status { d["status"] = v }
    if let v = item.changes { d["changes"] = v }
    if let v = item.toolKind { d["toolKind"] = v }
    if let v = item.toolDetail { d["toolDetail"] = v }
    if let v = item.toolOutput { d["toolOutput"] = v }
    if let v = item.toolExitCode { d["toolExitCode"] = v }
    if let v = item.toolDurationMs { d["toolDurationMs"] = v }
    if let v = item.toolQuery { d["toolQuery"] = v }
    return d
  }

  func encodeTurn(_ turn: ChatTurn) -> [String: Any] {
    var d: [String: Any] = [
      "id": turn.id,
      "status": turn.status,
      "startedAt": turn.startedAt,
      "items": turn.items.map(encodeItem),
    ]
    if let ek = turn.errorKind { d["errorKind"] = ek }
    return d
  }

  func encodeReview(_ r: DemoReviewState) -> [String: Any] {
    var d: [String: Any] = [
      "id": r.id,
      "version": r.version,
      "turn": r.turnID,
      "kind": r.kind,
    ]
    if let v = r.command { d["command"] = v }
    if let v = r.directory { d["directory"] = v }
    if let v = r.reason { d["reason"] = v }
    if let v = r.choices { d["choices"] = v }
    return d
  }

  // MARK: - Demo Attachments & WeChat Archive Preview

  func handleAttachmentUpload(fileName: String, data: Data) async throws -> (Data, String) {
    ensureSeeded()
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    let id = String(digest.prefix(16))
    let cleanName = fileName
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: "/", with: "_")
    let finalName = cleanName.isEmpty ? "file.bin" : cleanName
    let ext = (finalName as NSString).pathExtension.lowercased()
    let path = "~/Modex/Inbox/demo/\(id)-\(finalName)"
    let sizeLabel = AttachmentRules.formatFileSize(Int64(data.count))
    let kind = AttachmentRules.isZipName(finalName) ? "archive" : "document"
    let line = "- \(path) (\(ext.isEmpty ? kind : ext), \(sizeLabel))"
    let tokens = AttachmentRules.estimateLocalTokens(name: finalName, size: Int64(data.count))

    let stored = DemoStoredAttachment(
      id: id,
      name: finalName,
      path: path,
      size: Int64(data.count),
      mime: "application/octet-stream",
      sha256: digest,
      kind: kind,
      line: line,
      estimatedTokens: tokens,
      data: data
    )
    withLock {
      demoAttachments[id] = stored
    }

    let payload: [String: Any] = [
      "id": stored.id,
      "path": stored.path,
      "name": stored.name,
      "size": stored.size,
      "mime": stored.mime,
      "sha256": stored.sha256,
      "kind": stored.kind,
      "line": stored.line,
      "estimatedTokens": stored.estimatedTokens,
    ]
    return (try jsonData(payload), "127.0.0.1")
  }

  func appendDemoAttachments(to text: String, ids: [String]) -> String {
    guard !ids.isEmpty else { return text }
    let lines: [String] = withLock {
      ids.compactMap { demoAttachments[$0]?.line }
    }
    guard !lines.isEmpty else { return text }
    let header = AttachmentRules.localizedBlockHeader
    let block = header + "\n" + lines.joined(separator: "\n")
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return block }
    return trimmed + "\n\n" + block
  }

  func handleDemoAttachmentRoute(
    endpoint: String, method: String, query: [String: String]
  ) throws -> Data {
    guard method == "GET" else { throw LinkFailure.rejected }
    let rest = String(endpoint.dropFirst("attachments/".count))
    let parts = rest.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    guard let id = parts.first, !id.isEmpty else { throw LinkFailure.rejected }
    let stored: DemoStoredAttachment? = withLock { demoAttachments[id] }
    guard let stored else { throw LinkFailure.rejected }

    if parts.count == 1 {
      return stored.data
    }
    if parts.count == 2 && parts[1] == "wechat-archive" {
      let isWeChat = AttachmentRules.isWeChatChatArchive(stored.name)
      let payload: [String: Any] = [
        "is_wechat_archive": isWeChat,
        "title": isWeChat
          ? stored.name.replacingOccurrences(of: ".zip", with: "", options: .caseInsensitive)
          : stored.name,
        "date_range": "2026-12-26",
        "is_multi_day": false,
        "file_name": stored.name,
        "message_count": isWeChat ? 2 : 0,
        "messages": isWeChat
          ? [
            [
              "id": 1,
              "sender": Self.t("演示成员 A", "Demo User A"),
              "sender_initial": "A",
              "color_index": 0,
              "timestamp": "2026-12-26 10:12:00",
              "display_time": "10:12",
              "kind": "text",
              "text": Self.t(
                "这是离线演示模式下的微信聊天记录压缩包预览。",
                "Offline demo preview of an exported WeChat chat archive."
              ),
            ],
            [
              "id": 2,
              "sender": Self.t("演示成员 B", "Demo User B"),
              "sender_initial": "B",
              "color_index": 1,
              "timestamp": "2026-12-26 10:14:30",
              "display_time": "10:14",
              "kind": "text",
              "text": Self.t(
                "连接真实电脑端网关后，可直接解析真实聊天记录、图片与附件。",
                "Connect to a live host gateway to inspect real WeChat messages and embedded media."
              ),
            ],
          ] : [],
        "entries": [
          [
            "path": stored.name,
            "name": stored.name,
            "size": stored.size,
          ]
        ],
      ]
      return try jsonData(payload)
    }
    if parts.count == 3 && parts[1] == "wechat-archive" && parts[2] == "entry" {
      return stored.data
    }
    throw LinkFailure.rejected
  }
}
