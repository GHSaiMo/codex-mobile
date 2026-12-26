import Foundation

extension ModexDemoGateway {
  // MARK: - Snapshot & Thread Browsing

  func buildSnapshotJSON() throws -> Data {
    lock.lock()
    defer { lock.unlock() }

    let activeChats = orderedThreadsLocked().filter { $0.chat.isArchived != true }.map(\.chat)
    let archivedCount = threads.values.filter { $0.chat.isArchived == true }.count
    let pendingAttention = activeChats.filter {
      $0.state == "approval" || $0.state == "question"
    }.count

    let payload: [String: Any] = [
      "host": Self.hostDisplayName,
      "connected": true,
      "platform": "darwin",
      "gatewayVersion": "0.3.0-demo",
      "projects": projects.map { p -> [String: Any] in
        ["id": p.id, "name": p.name, "unavailable": p.unavailable == true]
      },
      "projectsPartial": false,
      "sections": sections.map { s -> [String: Any] in
        var d: [String: Any] = ["id": s.id, "name": s.name]
        if let c = s.color { d["color"] = c }
        if let i = s.icon { d["icon"] = i }
        return d
      },
      "accountChanged": false,
      "grantVersion": "demo-v1",
      "chats": activeChats.map(encodeChat),
      "archivedCount": archivedCount,
      "activeTerminals": terminals.count,
      "pendingAttention": pendingAttention,
      "scope": "*",
      "workspace": true,
      "documents": true,
      "patchApproval": true,
      "review": true,
      "changes": true,
      "goals": true,
      "files": true,
      "skillAdmin": true,
      "mcpDetails": true,
      "terminalCommands": true,
      "terminalStop": true,
      "mcpAdmin": true,
      "memoryAdmin": true,
      "schedules": true,
      "scheduleAdmin": true,
      "usageHistory": true,
      "cockpitQuotas": true,
      "turnSpeed": true,
      "accountSwitch": true,
      "resetCredit": true,
      "pushReady": true,
      "voiceReady": true,
      "pluginLifecycle": true,
      "pluginAdmin": true,
      "compact": true,
      "attachments": true,
      "maxUploadMB": 200,
      "relayMaxUploadMB": 64,
      "cursor": "",
    ]
    return try jsonData(payload)
  }

  func buildHistoryJSON(threadID: String, cursor: String, archived: Bool) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    guard let thread = threads[threadID] else { throw LinkFailure.rejected }
    if !cursor.isEmpty {
      return try jsonData(["turns": [], "cursor": ""])
    }
    return try jsonData([
      "turns": thread.turns.map(encodeTurn),
      "cursor": "",
    ])
  }

  func buildThreadsPageJSON(
    archived: Bool, search: String, cursor: String, sort: String
  ) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    guard cursor.isEmpty else {
      return try jsonData(["chats": [], "cursor": ""])
    }
    let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
    var items = orderedThreadsLocked()
      .map(\.chat)
      .filter { ($0.isArchived == true) == archived }

    if !term.isEmpty {
      let projectNames = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0.name) })
      items = items.filter { chat in
        chat.title.localizedCaseInsensitiveContains(term)
          || (projectNames[chat.project]?.localizedCaseInsensitiveContains(term) == true)
          || (chat.branch?.localizedCaseInsensitiveContains(term) == true)
      }
    }

    if sort == "created_at" {
      items.sort { ($0.created ?? $0.updated ?? 0) > ($1.created ?? $1.updated ?? 0) }
    } else {
      items.sort { ($0.updated ?? 0) > ($1.updated ?? 0) }
    }

    return try jsonData([
      "chats": items.map(encodeChat),
      "cursor": "",
    ])
  }

  private func orderedThreadsLocked() -> [DemoThread] {
    var out: [DemoThread] = []
    var seen = Set<String>()
    for id in threadOrder {
      if let t = threads[id], seen.insert(id).inserted {
        out.append(t)
      }
    }
    for (id, t) in threads where seen.insert(id).inserted {
      out.append(t)
    }
    return out
  }

  // MARK: - Library Endpoints (`models`, `limits`, `sessions`, `cockpit`, `usage`, `mcp`, `skills`, `plugins`, `market`, `scheduling`, `terminals`, `memory`, `hooks`, `tasks`)

  func buildLibraryJSON(kind: String, threadID: String, refresh: Bool) throws -> Data {
    switch kind {
    case "models":
      return try buildModelsJSON()
    case "limits":
      return try buildLimitsJSON()
    case "sessions":
      return try buildNativeSessionsJSON()
    case "cockpit":
      return try buildCockpitJSON()
    case "usage":
      return try buildTokenHistoryJSON()
    case "mcp":
      return try buildMCPJSON()
    case "skills":
      return try buildSkillsJSON()
    case "plugins":
      return try buildPluginsJSON(installedOnly: true)
    case "market":
      return try buildPluginsJSON(installedOnly: false)
    case "scheduling":
      return try buildSchedulingJSON()
    case "terminals":
      return try buildTerminalsJSON()
    case "memory":
      return try buildMemoryJSON()
    case "hooks":
      return try buildHooksJSON()
    case "tasks":
      return try buildRunningTasksResourceJSON()
    default:
      return try jsonData([])
    }
  }

  private func buildModelsJSON() throws -> Data {
    let models: [[String: Any]] = [
      [
        "id": "gpt-6.3-astra",
        "name": "GPT-6.3 Astra",
        "detail": Self.t(
          "旗舰编程与深度推理模型，适合复杂代码重构、多文件调试与系统架构设计。",
          "Flagship coding & reasoning model for complex refactors, multi-file debugging, and architecture design.",
          "旗艦程式設計與深度推理模型，適合複雜程式碼重構、多檔案除錯與系統架構設計。",
          "複雑なリファクタリング・複数ファイルデバッグ・設計向けの主力コーディング推論モデル。"
        ),
        "enabled": true,
        "options": ["low", "medium", "high", "persistent"],
        "preferred": "high",
        "images": true,
        "speeds": ["priority", "ultrafast"],
      ],
      [
        "id": "gpt-6.2-sol",
        "name": "GPT-6.2 Sol",
        "detail": Self.t(
          "均衡型编程与技术分析模型，兼具高速响应与长上下文稳定性。",
          "Balanced coding & analysis model combining fast turnaround with strong long-context accuracy.",
          "均衡型程式設計與技術分析模型，兼具高速回應與長上下文穩定性。",
          "高速応答と長文コンテキスト精度を両立するバランス型コーディングモデル。"
        ),
        "enabled": false,
        "options": ["low", "medium", "high"],
        "preferred": "medium",
        "images": true,
        "speeds": ["priority"],
      ],
      [
        "id": "gpt-6.2-mini",
        "name": "GPT-6.2 Mini",
        "detail": Self.t(
          "轻量极速模型，适合快速检索、单元测试补全与高频轻量任务。",
          "Lightweight high-throughput model for rapid lookups, unit tests, and quick edits.",
          "輕量極速模型，適合快速檢索、單元測試補全與高頻輕量任務。",
          "高速検索・単体テスト生成・軽量編集に最適な省リソース高速モデル。"
        ),
        "enabled": false,
        "options": ["low", "medium"],
        "preferred": "low",
        "images": true,
        "speeds": ["priority", "ultrafast"],
      ],
    ]
    return try jsonData(models)
  }

  private func encodeQuotaDict(_ acc: DemoQuotaAccount, now: Int) -> [String: Any] {
    var credits: [[String: Any]] = []
    for i in 0..<max(0, acc.resetCreditsCount) {
      credits.append([
        "index": i,
        "expiresAt": now + (acc.resetCreditExpireDays + i * 7) * 86_400,
        "resetType": "codexRateLimits",
      ])
    }
    return [
      "primary": [
        "usedPercent": acc.primaryUsedPercent,
        "windowDurationMins": acc.primaryWindowMins,
        "resetsAt": now + acc.primaryResetOffsetSec,
      ],
      "secondary": [
        "usedPercent": acc.secondaryUsedPercent,
        "windowDurationMins": acc.secondaryWindowMins,
        "resetsAt": now + acc.secondaryResetOffsetSec,
      ],
      "email": acc.label,
      "plan": acc.plan,
      "resets": acc.resetCreditsCount,
      "updated": now,
      "resetCredits": credits,
      "partial": false,
      "spendLimited": false,
      "ordinaryAllowed": true,
    ]
  }

  private func buildLimitsJSON() throws -> Data {
    let now = Int(Date().timeIntervalSince1970)
    lock.lock()
    defer { lock.unlock() }
    let acc = quotaAccounts[min(activeAccountIndex, max(0, quotaAccounts.count - 1))]
    return try jsonData(encodeQuotaDict(acc, now: now))
  }

  private func buildNativeSessionsJSON() throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    let items: [[String: Any]] = quotaAccounts.enumerated().map { idx, acc in
      [
        "number": acc.number,
        "label": acc.label,
        "workspace": acc.workspace,
        "kind": acc.kind,
        "current": idx == activeAccountIndex,
        "switchHandle": acc.switchHandle,
      ]
    }
    return try jsonData([
      "supported": true,
      "sessions": items,
    ])
  }

  private func buildCockpitJSON() throws -> Data {
    let now = Int(Date().timeIntervalSince1970)
    lock.lock()
    defer { lock.unlock() }
    let active = quotaAccounts[min(activeAccountIndex, max(0, quotaAccounts.count - 1))]
    var backups: [[String: Any]] = []
    for (idx, acc) in quotaAccounts.enumerated() where idx != activeAccountIndex {
      var dict = encodeQuotaDict(acc, now: now)
      dict["number"] = acc.number
      dict["label"] = acc.label
      dict["status"] = "available"
      dict["switchHandle"] = acc.switchHandle
      backups.append(dict)
    }
    return try jsonData([
      "status": "available",
      "currentLabel": active.label,
      "backups": backups,
      "partial": false,
      "refreshAfter": 60,
    ])
  }

  private func buildTokenHistoryJSON() throws -> Data {
    let cal = Calendar.current
    let df = DateFormatter()
    df.locale = Locale(identifier: "en_US_POSIX")
    df.dateFormat = "yyyy-MM-dd"
    let today = Date()

    let pattern: [Int64] = [
      1_420_000, 2_180_000, 1_890_000, 940_000, 2_640_000, 3_410_000, 2_050_000,
      1_760_000, 1_310_000, 2_490_000, 2_820_000, 1_650_000, 820_000, 1_940_000,
      2_310_000, 1_580_000, 2_110_000, 2_790_000, 1_430_000, 1_190_000, 2_460_000,
    ]

    var buckets: [[String: Any]] = []
    for offset in stride(from: pattern.count - 1, through: 0, by: -1) {
      if let day = cal.date(byAdding: .day, value: -offset, to: today) {
        let tokens = pattern[(pattern.count - 1) - offset]
        buckets.append([
          "startDate": df.string(from: day),
          "tokens": tokens,
        ])
      }
    }

    return try jsonData([
      "summary": [
        "lifetimeTokens": 48_620_000,
        "peakDailyTokens": 3_410_000,
        "currentStreakDays": 14,
        "longestStreakDays": 21,
        "longestRunningTurnSec": 286,
      ],
      "dailyUsageBuckets": buckets,
    ])
  }

  private func buildMCPJSON() throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    let list: [[String: Any]] = mcpServers.map { s in
      [
        "id": s.id,
        "name": s.name,
        "detail": s.detail,
        "enabled": s.configured,
        "options": s.tools.map(\.name),
        "version": s.version,
        "server": [
          "configured": s.configured,
          "state": s.state,
          "release": s.release,
          "tools": s.tools.map { tool -> [String: Any] in
            [
              "name": tool.name,
              "description": tool.description,
              "limited": false,
              "parameters": tool.params.map { p -> [String: Any] in
                ["name": p.name, "type": p.type, "required": p.required]
              },
            ]
          },
        ],
      ]
    }
    return try jsonData(list)
  }

  private func buildSkillsJSON() throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    let list: [[String: Any]] = skills.map { sk in
      var d: [String: Any] = [
        "id": sk.id,
        "name": sk.name,
        "detail": sk.detail,
        "enabled": sk.enabled,
        "skillScope": sk.scope,
      ]
      if let v = sk.version { d["version"] = v }
      return d
    }
    return try jsonData(list)
  }

  private func buildPluginsJSON(installedOnly: Bool) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    let filtered = plugins.filter { installedOnly ? $0.installed : !$0.installed }
    let list: [[String: Any]] = filtered.map { p in
      [
        "id": p.id,
        "name": p.name,
        "detail": p.detail,
        "enabled": p.enabled,
        "version": p.version,
        "plugin": [
          "market": p.market,
          "installed": p.installed,
          "toggle": true,
          "package": true,
          "release": p.release,
          "available": p.release,
          "developer": p.developer,
          "category": p.category,
        ],
      ]
    }
    return try jsonData(list)
  }

  private func buildSchedulingJSON() throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    let items: [[String: Any]] = schedules.compactMap { s in
      guard let thread = threads[s.threadID] else { return nil }
      return [
        "id": s.id,
        "name": s.name,
        "prompt": s.prompt,
        "chat": encodeChat(thread.chat),
        "active": s.active,
        "muted": s.muted,
        "timing": [
          "name": s.timing.name,
          "frequency": s.timing.frequency,
          "hour": s.timing.hour,
          "minute": s.timing.minute,
          "weekday": s.timing.weekday,
          "interval": s.timing.interval,
        ],
        "version": s.version,
      ]
    }
    return try jsonData([
      "available": true,
      "offset": TimeZone.current.secondsFromGMT(),
      "read": true,
      "create": true,
      "partial": false,
      "items": items,
    ])
  }

  private func buildTerminalsJSON() throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    var grouped: [String: [DemoTerminalTask]] = [:]
    for t in terminals {
      grouped[t.threadID, default: []].append(t)
    }
    var sectionsJSON: [[String: Any]] = []
    for thread in orderedThreadsLocked() where thread.chat.isArchived != true {
      let list = grouped[thread.chat.id] ?? []
      if !list.isEmpty || thread.chat.active {
        sectionsJSON.append([
          "chat": encodeChat(thread.chat),
          "tasks": list.map { t -> [String: Any] in
            [
              "id": t.id,
              "thread": t.threadID,
              "command": t.command,
              "version": t.version,
              "cpu": t.cpu,
              "rss": t.rss,
            ]
          },
        ])
      }
    }
    return try jsonData([
      "sections": sectionsJSON,
      "partial": false,
    ])
  }

  private func buildMemoryJSON() throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    var userFlags: [String: Any] = [:]
    if let f = memoryState.feature { userFlags["feature"] = f }
    if let u = memoryState.use { userFlags["use"] = u }
    if let g = memoryState.generate { userFlags["generate"] = g }

    let effectiveFlags: [String: Any] = [
      "feature": memoryState.feature ?? true,
      "use": memoryState.use ?? true,
      "generate": memoryState.generate ?? true,
    ]
    return try jsonData([
      [
        "id": "memory",
        "name": "Agent Memory",
        "detail": Self.t("跨会话自动记忆索引已就绪", "Cross-session automatic memory index is ready"),
        "enabled": memoryState.feature ?? true,
        "version": memoryState.version,
        "memory": [
          "ready": true,
          "count": memoryState.count,
          "user": userFlags,
          "effective": effectiveFlags,
        ],
      ]
    ])
  }

  private func buildHooksJSON() throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    let list: [[String: Any]] = hooks.map { h in
      [
        "id": h.id,
        "name": h.name,
        "detail": h.detail,
        "enabled": h.enabled,
        "options": h.events,
      ]
    }
    return try jsonData(list)
  }

  private func buildRunningTasksResourceJSON() throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    let active = orderedThreadsLocked().filter { $0.chat.active }.map { t -> [String: Any] in
      ["id": t.chat.id, "name": t.chat.title, "detail": t.chat.project, "enabled": true]
    }
    return try jsonData(active)
  }

  // MARK: - Details, Queue, Outline, Changes, Workspace, Files, Image

  func buildDetailsJSON(threadID: String) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    guard let thread = threads[threadID] else { throw LinkFailure.rejected }
    let threadTerms = terminals.filter { $0.threadID == threadID }
    var dict: [String: Any] = [
      "moreTerminals": false,
      "tasks": threadTerms.map { t -> [String: Any] in
        [
          "id": t.id,
          "thread": t.threadID,
          "command": t.command,
          "version": t.version,
          "cpu": t.cpu,
          "rss": t.rss,
        ]
      },
      "goalsEnabled": true,
      "goalVersion": thread.goal?.version ?? "goal-empty-v1",
      "memory": thread.memorySummary,
    ]
    if let g = thread.goal {
      var gd: [String: Any] = [
        "status": g.status,
        "objective": g.objective,
        "tokensUsed": g.tokensUsed,
        "timeUsedSeconds": g.timeUsedSeconds,
      ]
      if let b = g.tokenBudget { gd["tokenBudget"] = b }
      dict["goal"] = gd
    }
    return try jsonData(dict)
  }

  func buildQueueJSON(threadID: String) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    let items = threads[threadID]?.queue ?? []
    return try jsonData([
      "order": "fifo",
      "items": items.map { q -> [String: Any] in
        ["id": q.id, "text": q.text, "version": q.version, "editable": true]
      },
      "more": false,
    ])
  }

  func buildOutlineJSON(threadID: String, cursor: String) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    guard cursor.isEmpty, let thread = threads[threadID] else {
      return try jsonData(["items": [], "cursor": ""])
    }
    let rows: [[String: Any]] = thread.turns.map { turn in
      let prompt = turn.items.first(where: { $0.role == "user" })?.text ?? ""
      let reply = turn.items.last(where: { $0.role == "assistant" || $0.role == "plan" })?.text ?? ""
      return [
        "id": turn.id,
        "status": turn.status,
        "startedAt": turn.startedAt,
        "prompt": prompt,
        "reply": reply,
      ]
    }
    return try jsonData(["items": rows, "cursor": ""])
  }

  func buildChangesJSON(query: [String: String]) throws -> Data {
    let threadID = query["thread"] ?? ""
    lock.lock()
    defer { lock.unlock() }
    guard let thread = threads[threadID] else { throw LinkFailure.rejected }

    if query["scope"] == "conversation" {
      var applied: [[String: Any]] = []
      for record in thread.changes {
        for file in record.files {
          var row: [String: Any] = [
            "id": file.key,
            "turn": record.turnID,
            "item": record.itemID,
            "name": file.name,
            "kind": file.kind,
            "added": file.added,
            "removed": file.removed,
            "truncated": false,
          ]
          if let moveTo = file.moveTo { row["moveTo"] = moveTo }
          applied.append(row)
        }
      }
      return try jsonData(["items": applied, "cursor": "", "partial": false])
    }

    let turnID = query["turn"] ?? ""
    let itemID = query["item"] ?? ""
    if let matched = thread.changes.first(where: { $0.turnID == turnID && $0.itemID == itemID })
      ?? thread.changes.first
    {
      let filesJSON: [[String: Any]] = matched.files.map { f in
        var d: [String: Any] = [
          "key": f.key,
          "name": f.name,
          "kind": f.kind,
          "truncated": false,
          "diff": f.diff,
        ]
        if let moveTo = f.moveTo { d["moveTo"] = moveTo }
        return d
      }
      return try jsonData([
        "status": matched.status,
        "files": filesJSON,
        "omitted": 0,
      ])
    }
    return try jsonData(["status": "completed", "files": [], "omitted": 0])
  }

  func buildWorkspaceJSON(query: [String: String]) throws -> Data {
    let kind = query["kind"] ?? ""
    let q = query["q"] ?? ""
    let entry = query["entry"] ?? ""

    lock.lock()
    defer { lock.unlock() }

    switch kind {
    case "document":
      let doc = findDocLocked(path: q)
      guard let doc else { throw LinkFailure.rejected }
      let fileName = (q as NSString).lastPathComponent
      let rawData = Data(doc.content.utf8)
      return try jsonData([
        "name": fileName.isEmpty ? (doc.relativePath as NSString).lastPathComponent : fileName,
        "data": rawData.base64EncodedString(),
      ])

    case "resolve":
      if let doc = findDocLocked(path: q) {
        return try jsonData([
          "items": [[
            "relativePath": doc.relativePath,
            "uri": doc.uri,
          ]],
          "partial": false,
        ])
      }
      return try jsonData(["items": [], "partial": false])

    case "preview":
      if let doc = docsByPath.values.first(where: { $0.uri == entry || $0.relativePath == entry }) {
        return try jsonData([
          "relativePath": doc.relativePath,
          "content": doc.content,
        ])
      }
      throw LinkFailure.rejected

    case "files":
      let uniqueDocs = uniqueWorkspaceDocsLocked()
      let trimmed = q.trimmingCharacters(in: .whitespacesAndNewlines)
      let matches = uniqueDocs.filter {
        trimmed.isEmpty || $0.relativePath.localizedCaseInsensitiveContains(trimmed)
      }
      return try jsonData([
        "items": matches.map { d -> [String: Any] in
          ["relativePath": d.relativePath, "uri": d.uri]
        },
        "partial": false,
      ])

    case "code":
      let uniqueDocs = uniqueWorkspaceDocsLocked()
      let trimmed = q.trimmingCharacters(in: .whitespacesAndNewlines)
      var hits: [[String: Any]] = []
      for doc in uniqueDocs {
        let lines = doc.content.components(separatedBy: "\n")
        for (idx, line) in lines.enumerated() {
          if trimmed.isEmpty || line.localizedCaseInsensitiveContains(trimmed) {
            hits.append([
              "relativePath": doc.relativePath,
              "uri": doc.uri,
              "lineNumber": idx + 1,
              "snippet": line.trimmingCharacters(in: .whitespaces),
            ])
            if hits.count >= 25 { break }
          }
        }
        if hits.count >= 25 { break }
      }
      return try jsonData(["items": hits, "partial": false])

    default:
      return try jsonData(["items": [], "partial": false])
    }
  }

  func buildFilesJSON(threadID: String, q: String) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    let trimmed = q.trimmingCharacters(in: .whitespacesAndNewlines)
    let paths = uniqueWorkspaceDocsLocked()
      .map(\.relativePath)
      .filter { trimmed.isEmpty || $0.localizedCaseInsensitiveContains(trimmed) }
    return try jsonData(paths)
  }

  func buildImageJSON(query: [String: String]) throws -> Data {
    // 1x1 transparent PNG fallback if an image request is ever triggered in demo mode
    let fallbackPNG = Data(
      base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="
    ) ?? Data()
    return try jsonData([
      "image": fallbackPNG.base64EncodedString(),
      "name": "ModexDemo.png",
    ])
  }

  private func uniqueWorkspaceDocsLocked() -> [DemoWorkspaceDoc] {
    var seen = Set<String>()
    return docsByPath.values
      .filter { seen.insert($0.relativePath).inserted }
      .sorted { $0.relativePath < $1.relativePath }
  }

  private func findDocLocked(path raw: String) -> DemoWorkspaceDoc? {
    let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if let direct = docsByPath[clean] { return direct }
    let base = (clean as NSString).lastPathComponent
    return docsByPath.values.first {
      $0.relativePath.caseInsensitiveCompare(clean) == .orderedSame
        || ($0.relativePath as NSString).lastPathComponent.caseInsensitiveCompare(base) == .orderedSame
    }
  }

  // MARK: - Push Settings & 7 External Push Channels

  func buildPushSettingsJSON() throws -> Data {
    lock.lock()
    let current = pushSettings
    lock.unlock()
    return try JSONEncoder().encode(current)
  }

  func updatePushSettingsJSON(body: Data?) throws -> Data {
    let patch = (body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
    lock.lock()
    if let v = patch["enabled"] as? Bool { pushSettings.enabled = v }
    if let v = patch["notify_completed"] as? Bool { pushSettings.notifyCompleted = v }
    if let v = patch["notify_approval"] as? Bool { pushSettings.notifyApproval = v }
    if let v = patch["notify_question"] as? Bool { pushSettings.notifyQuestion = v }
    if let v = patch["notify_error"] as? Bool { pushSettings.notifyError = v }
    if let v = patch["desktop_active_mute"] as? Bool { pushSettings.desktopActiveMute = v }
    if let v = patch["desktop_idle_seconds"] as? Int { pushSettings.desktopIdleSeconds = v }
    if let v = patch["desktop_active_mute_approvals"] as? Bool {
      pushSettings.desktopActiveMuteApprovals = v
    }
    if let v = patch["desktop_approval_delay_seconds"] as? Int {
      pushSettings.desktopApprovalDelaySeconds = v
    }
    if let v = patch["mute_app_push_when_external_active"] as? Bool {
      pushSettings.muteAppPushWhenExternalActive = v
    }
    if let v = patch["quiet_hours_enabled"] as? Bool { pushSettings.quietHoursEnabled = v }
    if let v = patch["quiet_hours_start"] as? String { pushSettings.quietHoursStart = v }
    if let v = patch["quiet_hours_end"] as? String { pushSettings.quietHoursEnd = v }
    if let v = patch["quiet_hours_allow"] as? String { pushSettings.quietHoursAllow = v }
    if let v = patch["quiet_hours_tz"] as? String { pushSettings.quietHoursTZ = v }
    let updated = pushSettings
    lock.unlock()
    return try JSONEncoder().encode(updated)
  }

  private func encodeChannel(_ ch: DemoPushChannelRecord) -> [String: Any] {
    [
      "id": ch.id,
      "type": ch.type,
      "name": ch.name,
      "enabled": ch.enabled,
      "source": ch.source,
      "lang": ch.lang,
      "events": ch.events,
      "url_masked": ch.urlMasked,
      "has_url": ch.hasURL,
      "has_secret": ch.hasSecret,
      "has_bot_token": ch.hasBotToken,
      "chat_id": ch.chatID,
      "has_encryption_key": ch.hasEncryptionKey,
      "group": ch.group,
      "icon_url": ch.iconURL,
      "auto_recall": ch.autoRecall,
      "click_mode": ch.clickMode,
      "web_base_url": ch.webBaseURL,
    ]
  }

  func buildPushChannelsListJSON() throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    return try jsonData(["channels": pushChannels.map(encodeChannel)])
  }

  func createPushChannelJSON(body: Data?) throws -> Data {
    guard let body,
      let dict = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    else { throw LinkFailure.rejected }

    lock.lock()
    defer { lock.unlock() }
    let type = (dict["type"] as? String ?? "bark").lowercased()
    let rawURL = dict["url"] as? String ?? ""
    let ch = DemoPushChannelRecord(
      id: nextID("demo-ch"),
      type: type,
      name: (dict["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? type,
      enabled: dict["enabled"] as? Bool ?? true,
      source: "store",
      lang: dict["lang"] as? String ?? "",
      events: dict["events"] as? [String] ?? ["approval", "question", "completed", "error"],
      urlMasked: maskDemoURL(rawURL),
      hasURL: !rawURL.isEmpty,
      hasSecret: !(dict["secret"] as? String ?? "").isEmpty,
      hasBotToken: !(dict["bot_token"] as? String ?? "").isEmpty,
      chatID: dict["chat_id"] as? String ?? "",
      hasEncryptionKey: !(dict["encryption_key"] as? String ?? "").isEmpty,
      group: dict["group"] as? String ?? "",
      iconURL: dict["icon_url"] as? String ?? "",
      autoRecall: dict["auto_recall"] as? Bool ?? false,
      clickMode: dict["click_mode"] as? String ?? "auto",
      webBaseURL: dict["web_base_url"] as? String ?? ""
    )
    pushChannels.append(ch)
    return try jsonData(["channel": encodeChannel(ch)])
  }

  func handlePushChannelSubpath(endpoint: String, method: String, body: Data?) throws -> Data {
    let suffix = String(endpoint.dropFirst("push/channels/".count))
    if method == "POST" && suffix.hasSuffix("/test") {
      return Data("{\"status\":\"ok\"}".utf8)
    }
    let id = suffix.removingPercentEncoding ?? suffix
    lock.lock()
    defer { lock.unlock() }
    guard let idx = pushChannels.firstIndex(where: { $0.id == id }) else {
      throw LinkFailure.rejected
    }
    if method == "DELETE" {
      pushChannels.remove(at: idx)
      return Data("{\"status\":\"deleted\"}".utf8)
    }
    if method == "PUT",
      let body,
      let dict = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    {
      if let v = dict["enabled"] as? Bool { pushChannels[idx].enabled = v }
      if let v = dict["name"] as? String, !v.isEmpty { pushChannels[idx].name = v }
      if let v = dict["type"] as? String, !v.isEmpty { pushChannels[idx].type = v.lowercased() }
      if let v = dict["lang"] as? String { pushChannels[idx].lang = v }
      if let v = dict["events"] as? [String] { pushChannels[idx].events = v }
      if let v = dict["url"] as? String, !v.isEmpty {
        pushChannels[idx].urlMasked = maskDemoURL(v)
        pushChannels[idx].hasURL = true
      }
      if let v = dict["secret"] as? String, !v.isEmpty { pushChannels[idx].hasSecret = true }
      if let v = dict["bot_token"] as? String, !v.isEmpty { pushChannels[idx].hasBotToken = true }
      if let v = dict["chat_id"] as? String { pushChannels[idx].chatID = v }
      if let v = dict["encryption_key"] as? String, !v.isEmpty {
        pushChannels[idx].hasEncryptionKey = true
      }
      if let v = dict["group"] as? String { pushChannels[idx].group = v }
      if let v = dict["icon_url"] as? String { pushChannels[idx].iconURL = v }
      if let v = dict["auto_recall"] as? Bool { pushChannels[idx].autoRecall = v }
      if let v = dict["click_mode"] as? String { pushChannels[idx].clickMode = v }
      if let v = dict["web_base_url"] as? String { pushChannels[idx].webBaseURL = v }
      return try jsonData(["channel": encodeChannel(pushChannels[idx])])
    }
    return try jsonData(["channel": encodeChannel(pushChannels[idx])])
  }

  private func maskDemoURL(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count > 16 else { return trimmed }
    return "\(trimmed.prefix(24))••••\(trimmed.suffix(4))"
  }

  // MARK: - Voice & Realtime Voices Settings

  func buildVoiceSettingsJSON(testConnection: Bool) throws -> Data {
    lock.lock()
    let v = voiceState
    lock.unlock()
    var dict: [String: Any] = [
      "configured": v.configured,
      "ready": v.ready,
      "baseUrl": v.baseUrl,
      "model": v.model,
      "language": v.language,
      "prompt": v.prompt,
      "trailingPunctuation": v.trailingPunctuation ? "keep" : "strip",
      "hasApiKey": v.hasApiKey,
      "maskedApiKey": v.maskedApiKey,
      "displayName": v.displayName,
      "realtimeSupported": true,
      "presets": ModexVoiceSTTPreset.builtInDefaults.map { p -> [String: Any] in
        ["id": p.id, "label": p.label, "baseUrl": p.baseUrl, "defaultModel": p.defaultModel]
      },
    ]
    if testConnection {
      dict["testOk"] = true
      dict["testLatencyMs"] = 38
      dict["testMessage"] = Self.t(
        "离线演示模拟测试通过（38 ms，无外网请求）",
        "Offline demo test succeeded (38 ms, zero network requests)",
        "離線演示模擬測試通過（38 ms，無外網請求）",
        "オフラインデモテスト成功（38 ms・ネットワーク通信なし）"
      )
    }
    return try jsonData(dict)
  }

  func updateVoiceSettingsJSON(body: Data?) throws -> Data {
    let dict = (body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
    let testConnection = dict["testConnection"] as? Bool ?? false
    lock.lock()
    if let u = dict["baseUrl"] as? String {
      voiceState.baseUrl = u
      voiceState.configured = !u.isEmpty
      voiceState.ready = !u.isEmpty
    }
    if let m = dict["model"] as? String { voiceState.model = m }
    if let l = dict["language"] as? String { voiceState.language = l }
    if let p = dict["prompt"] as? String { voiceState.prompt = p }
    if let tp = dict["trailingPunctuation"] as? String {
      voiceState.trailingPunctuation = tp.lowercased() == "keep"
    }
    if dict["clearApiKey"] as? Bool == true {
      voiceState.hasApiKey = false
      voiceState.maskedApiKey = ""
    } else if let k = dict["apiKey"] as? String, !k.isEmpty {
      voiceState.hasApiKey = true
      voiceState.maskedApiKey = "sk-••••\(k.suffix(4))"
    }
    lock.unlock()
    return try buildVoiceSettingsJSON(testConnection: testConnection)
  }

  func buildRealtimeVoicesJSON() throws -> Data {
    lock.lock()
    let current = voiceState.currentRealtimeVoice
    lock.unlock()
    return try jsonData([
      "supported": true,
      "voice": current,
      "voices": [
        ["id": "marin", "name": "Marin", "accent": Self.t("自然温暖", "Warm & Natural"), "description": "Balanced desktop coding companion"],
        ["id": "cedar", "name": "Cedar", "accent": Self.t("沉稳清晰", "Calm & Clear"), "description": "Crisp technical walkthroughs"],
        ["id": "alloy", "name": "Alloy", "accent": Self.t("中性干练", "Neutral"), "description": "Concise neutral voice"],
        ["id": "shimmer", "name": "Shimmer", "accent": Self.t("明快轻盈", "Bright"), "description": "Upbeat conversational pacing"],
      ],
    ])
  }

  func updateRealtimeVoiceJSON(body: Data?) throws -> Data {
    let dict = (body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
    let next = (dict["voice"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "marin"
    lock.lock()
    voiceState.currentRealtimeVoice = next
    lock.unlock()
    return try jsonData(["status": "ok", "voice": next])
  }
}
