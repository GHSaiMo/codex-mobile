import Foundation

extension ModexDemoGateway {
  // MARK: - Action Mutation Dispatcher (`POST /v1/action`)

  func handleAction(body: Data?) async throws -> Data {
    guard let body,
      let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
      let kind = json["kind"] as? String
    else {
      throw LinkFailure.rejected
    }

    let threadID = json["thread"] as? String ?? ""
    let turnID = json["turn"] as? String ?? ""
    let text = json["text"] as? String ?? ""
    let model = json["model"] as? String ?? ""
    let effort = json["effort"] as? String ?? ""
    let project = json["project"] as? String ?? ""
    let entry = json["entry"] as? String ?? ""
    let attachmentIDs = json["attachments"] as? [String] ?? []
    let enrichedText = appendDemoAttachments(to: text, ids: attachmentIDs)

    switch kind {
    case "create", "standalone":
      return try handleCreateThread(
        project: kind == "standalone" ? "" : project,
        text: enrichedText,
        model: model,
        effort: effort
      )

    case "start":
      return try handleStartTurn(
        threadID: threadID,
        text: enrichedText,
        model: model,
        effort: effort,
        mode: json["mode"] as? [String: Any]
      )

    case "steer":
      return try handleSteerTurn(threadID: threadID, turnID: turnID, text: enrichedText)

    case "interrupt":
      return try handleInterruptTurn(threadID: threadID, turnID: turnID)

    case "review":
      return try handleReviewReply(
        threadID: threadID,
        turnID: turnID,
        reply: json["reply"] as? [String: Any]
      )

    case "enqueue":
      return try handleEnqueue(threadID: threadID, turnID: turnID, text: enrichedText)

    case "editQueued":
      return try handleEditQueued(threadID: threadID, entryID: entry, text: text)

    case "deleteQueued":
      return try handleDeleteQueued(threadID: threadID, entryID: entry)

    case "reorderQueued":
      return try handleReorderQueued(
        threadID: threadID,
        entryID: entry,
        directionOrOrder: json["version"] as? String ?? ""
      )

    case "startQueued":
      return try handleStartQueued(threadID: threadID, entryID: entry)

    case "pinThread", "unpinThread":
      return try handlePin(threadID: threadID, pinned: kind == "pinThread")

    case "moveSection":
      return try handleMoveSection(threadID: threadID, sectionID: entry)

    case "createSection":
      return try handleCreateSection(name: text)

    case "updateSection":
      return try handleUpdateSection(sectionID: entry, name: text)

    case "deleteSection":
      return try handleDeleteSection(sectionID: entry)

    case "reorderProject":
      return try handleReorderProject(projectID: project, beforeProjectID: entry)

    case "renameProject":
      return try handleRenameProject(projectID: project, name: text)

    case "moveProject":
      return try handleMoveProject(threadID: threadID, projectID: project)

    case "rename":
      return try handleRenameThread(threadID: threadID, title: text)

    case "archive", "unarchive":
      return try handleArchiveThread(threadID: threadID, archived: kind == "archive")

    case "delete":
      return try handleDeleteThread(threadID: threadID)

    case "markRead", "markUnread":
      return try handleMarkRead(threadID: threadID, unread: kind == "markUnread")

    case "fork":
      return try handleForkThread(threadID: threadID, turnID: turnID)

    case "revert":
      return try handleRevertTurn(threadID: threadID, turnID: turnID)

    case "compact":
      return try handleCompactContext(threadID: threadID, turnID: turnID)

    case "goal":
      return try handleGoalMutation(threadID: threadID, goal: json["goal"] as? [String: Any])

    case "enableMCP", "disableMCP":
      return try handleToggleMCP(serverID: entry, enable: kind == "enableMCP")

    case "reloadMCP":
      return try receiptData(thread: threadID, turn: "", outcome: "reloaded")

    case "enableSkill", "disableSkill":
      return try handleToggleSkill(threadID: threadID, skillID: entry, enable: kind == "enableSkill")

    case "enablePlugin", "disablePlugin", "installPlugin", "uninstallPlugin":
      return try handlePluginMutation(kind: kind, pluginID: entry)

    case "pauseSchedule", "resumeSchedule", "muteSchedule", "unmuteSchedule",
      "editSchedule", "createSchedule", "schedule":
      return try handleScheduleMutation(
        kind: kind,
        threadID: threadID,
        entryID: entry,
        text: text,
        scheduleDict: json["schedule"] as? [String: Any]
      )

    case "stopTerminal":
      return try handleStopTerminal(threadID: threadID, terminalID: entry)

    case "enableMemory", "disableMemory", "inheritMemory":
      return try handleMemoryMutation(kind: kind, entry: entry)

    case "consumeResetCredit":
      return try handleConsumeResetCredit()

    case "switchAccount":
      return try handleSwitchAccount(handle: entry)

    default:
      return try receiptData(thread: threadID, turn: turnID, outcome: "ok")
    }
  }

  private func receiptData(
    thread: String,
    turn: String,
    needsLogin: Bool? = nil,
    grantVersion: String? = nil,
    outcome: String? = nil
  ) throws -> Data {
    var d: [String: Any] = ["thread": thread, "turn": turn]
    if let needsLogin { d["needsLogin"] = needsLogin }
    if let grantVersion { d["grantVersion"] = grantVersion }
    if let outcome { d["outcome"] = outcome }
    return try jsonData(d)
  }

  // MARK: - Thread Creation & Live Streaming Simulation

  private func handleCreateThread(
    project: String, text: String, model: String, effort: String
  ) throws -> Data {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let chosenModel = model.isEmpty ? "gpt-6.3-astra" : model
    let chosenEffort = effort.isEmpty ? "high" : effort
    let now = Int(Date().timeIntervalSince1970)

    lock.lock()
    let newThreadID = nextID("demo-chat")
    let newTurnID = nextID("turn")
    let userItemID = nextID("item-u")
    let title = trimmed.isEmpty
      ? Self.t("新离线演示会话", "New Offline Demo Chat", "新離線演示會話", "新しいオフラインデモ")
      : String(trimmed.prefix(44))

    let userItem = ChatItem(id: userItemID, role: "user", text: trimmed.isEmpty ? Self.t("[图片]", "[Image]") : trimmed)
    let turn = ChatTurn(id: newTurnID, status: "inProgress", startedAt: now, items: [userItem])

    let chat = Snapshot.Chat(
      id: newThreadID,
      title: title,
      project: project,
      active: true,
      updated: now,
      created: now,
      model: chosenModel,
      state: nil,
      branch: project.isEmpty ? nil : "main",
      unread: false,
      fork: false,
      queuedCount: 0,
      runningCommand: false,
      isArchived: false,
      pinned: false,
      sectionId: nil,
      sectionPosition: nil
    )

    threads[newThreadID] = DemoThread(
      chat: chat,
      turns: [turn],
      settings: ChatSettings(mode: "default", model: chosenModel, effort: chosenEffort, speed: "default"),
      planSteps: [:],
      pendingReview: nil,
      queue: [],
      changes: [],
      goal: nil,
      memorySummary: "",
      usageTokens: 4_200,
      usageWindow: 200_000,
      usageInput: 3_600,
      usageCached: 1_800,
      usageOutput: 600,
      usageReasoning: 220,
      usageTotal: 4_200,
      forkParentID: nil
    )
    threadOrder.insert(newThreadID, at: 0)
    lock.unlock()

    spawnSimulatedReply(threadID: newThreadID, turnID: newTurnID, prompt: trimmed, initialDelayMs: 280)
    return try receiptData(thread: newThreadID, turn: newTurnID)
  }

  private func handleStartTurn(
    threadID: String, text: String, model: String, effort: String, mode: [String: Any]?
  ) throws -> Data {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let now = Int(Date().timeIntervalSince1970)

    lock.lock()
    guard var thread = threads[threadID] else {
      lock.unlock()
      throw LinkFailure.rejected
    }
    let nextMode = (mode?["to"] as? String) ?? thread.settings.mode
    let nextModel = model.isEmpty ? thread.settings.model : model
    let nextEffort = effort.isEmpty ? thread.settings.effort : effort
    thread.settings = ChatSettings(
      mode: nextMode, model: nextModel, effort: nextEffort, speed: thread.settings.speed)

    let newTurnID = nextID("turn")
    let userItem = ChatItem(
      id: nextID("item-u"),
      role: "user",
      text: trimmed.isEmpty ? Self.t("[图片]", "[Image]") : trimmed
    )
    let turn = ChatTurn(id: newTurnID, status: "inProgress", startedAt: now, items: [userItem])
    thread.turns.append(turn)
    thread.chat = Snapshot.Chat(
      id: thread.chat.id,
      title: thread.chat.title,
      project: thread.chat.project,
      active: true,
      updated: now,
      created: thread.chat.created,
      model: nextModel,
      state: nil,
      branch: thread.chat.branch,
      unread: false,
      fork: thread.chat.fork,
      queuedCount: thread.queue.count,
      runningCommand: false,
      isArchived: thread.chat.isArchived,
      pinned: thread.chat.pinned,
      sectionId: thread.chat.sectionId,
      sectionPosition: thread.chat.sectionPosition
    )
    threads[threadID] = thread

    let turnEvent = decodeEvent(["kind": "turn", "turn": encodeTurn(turn)])
    if let turnEvent { broadcastLocked(threadID, event: turnEvent) }
    lock.unlock()

    spawnSimulatedReply(threadID: threadID, turnID: newTurnID, prompt: trimmed, initialDelayMs: 120)
    return try receiptData(thread: threadID, turn: newTurnID)
  }

  private func handleSteerTurn(threadID: String, turnID: String, text: String) throws -> Data {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    lock.lock()
    guard var thread = threads[threadID],
      let idx = thread.turns.lastIndex(where: { $0.id == turnID }),
      thread.turns[idx].status == "inProgress"
    else {
      lock.unlock()
      throw LinkFailure.changed
    }
    activeStreamTasks[threadID]?.cancel()
    activeStreamTasks.removeValue(forKey: threadID)

    let steerItem = ChatItem(id: nextID("item-steer"), role: "user", text: trimmed)
    thread.turns[idx].items.append(steerItem)
    threads[threadID] = thread

    if let ev = decodeEvent(["kind": "item", "turnId": turnID, "item": encodeItem(steerItem)]) {
      broadcastLocked(threadID, event: ev)
    }
    lock.unlock()

    spawnSimulatedReply(
      threadID: threadID,
      turnID: turnID,
      prompt: trimmed,
      isSteering: true,
      initialDelayMs: 100
    )
    return try receiptData(thread: threadID, turn: turnID)
  }

  private func handleInterruptTurn(threadID: String, turnID: String) throws -> Data {
    lock.lock()
    activeStreamTasks[threadID]?.cancel()
    activeStreamTasks.removeValue(forKey: threadID)

    guard var thread = threads[threadID],
      let idx = thread.turns.lastIndex(where: { $0.id == turnID || turnID.isEmpty })
    else {
      lock.unlock()
      throw LinkFailure.changed
    }
    let resolvedTurnID = thread.turns[idx].id
    thread.turns[idx].status = "interrupted"
    thread.pendingReview = nil
    thread.chat = copyChat(thread.chat, active: false, state: nil, runningCommand: false)
    threads[threadID] = thread
    let finishedTurn = thread.turns[idx]
    if let ev = decodeEvent(["kind": "turn", "turn": encodeTurn(finishedTurn)]) {
      broadcastLocked(threadID, event: ev)
    }
    lock.unlock()
    return try receiptData(thread: threadID, turn: resolvedTurnID)
  }

  // MARK: - Live Pending Approval / Question Resolution

  private func handleReviewReply(
    threadID: String, turnID: String, reply: [String: Any]?
  ) throws -> Data {
    let decision = reply?["decision"] as? String ?? "accept"
    let reviewID = reply?["id"] as? String ?? ""

    lock.lock()
    guard var thread = threads[threadID],
      let pending = thread.pendingReview,
      reviewID.isEmpty || pending.id == reviewID
    else {
      lock.unlock()
      throw LinkFailure.changed
    }
    thread.pendingReview = nil
    thread.chat = copyChat(
      thread.chat,
      active: decision == "accept",
      state: nil,
      runningCommand: decision == "accept"
    )
    threads[threadID] = thread

    if let resolvedEv = decodeEvent(["kind": "resolved", "reviewID": pending.id]) {
      broadcastLocked(threadID, event: resolvedEv)
    }
    lock.unlock()

    let isZH = (DemoLocale.current == .zhHans || DemoLocale.current == .zhHant)
    let task = Task { [weak self] in
      guard let self else { return }
      if decision == "cancel" {
        self.withLock {
          if var t = self.threads[threadID],
            let tidx = t.turns.lastIndex(where: { $0.id == turnID })
          {
            if let aidx = t.turns[tidx].items.lastIndex(where: { $0.role == "activity" }) {
              t.turns[tidx].items[aidx].status = "declined"
            }
            t.turns[tidx].status = "interrupted"
            t.chat = self.copyChat(t.chat, active: false, state: nil, runningCommand: false)
            self.threads[threadID] = t
            if let ev = self.decodeEvent(["kind": "turn", "turn": self.encodeTurn(t.turns[tidx])]) {
              self.broadcastLocked(threadID, event: ev)
            }
          }
        }
        return
      }

      if decision == "decline" {
        try? await Task.sleep(for: .milliseconds(160))
        guard !Task.isCancelled else { return }
        let replyText = isZH
          ? "已收到拒绝，跳过本次 `go test -race -count=1 ./...` 执行。若稍后需要验证并发竞态，可在本地终端手动运行或再次发送指令。"
          : "Understood — skipped running `go test -race -count=1 ./...`. Whenever you're ready to verify race freedom, run it locally or ask me again."
        await self.finishReviewTurn(
          threadID: threadID,
          turnID: turnID,
          activityStatus: "declined",
          activityOutput: nil,
          activityExitCode: nil,
          activityDurationMs: nil,
          assistantText: replyText
        )
        return
      }

      // Accepted: simulate real `go test -race` running & streaming completion!
      try? await Task.sleep(for: .milliseconds(550))
      guard !Task.isCancelled else { return }

      let raceOutput = """
        ok  \tgithub.com/GHSaiMo/codex-mobile/host/internal/auth\t0.312s
        ok  \tgithub.com/GHSaiMo/codex-mobile/host/internal/bridge\t0.428s
        ok  \tgithub.com/GHSaiMo/codex-mobile/host/internal/e2ee\t0.519s
        ok  \tgithub.com/GHSaiMo/codex-mobile/host/internal/relay\t0.842s
        ok  \tgithub.com/GHSaiMo/codex-mobile/host/internal/push\t0.214s
        ok  \tgithub.com/GHSaiMo/codex-mobile/host/internal/voice\t0.185s
        """

      let summary = isZH
        ? """
        全量竞态测试 `go test -race -count=1 ./...` 已全部通过（6 个核心包，**0 data races**）：

        - `internal/relay`（`0.84s`）：并发断线重连、陈旧 `epoch` 过滤与心跳抖动退避均无数据竞争。
        - `internal/e2ee`（`0.52s`）：双向 AES-256-GCM 帧加密与流序校验通过并发压测。

        当前分支 `feat/e2ee-reconnect` 已就绪，可直接合入主分支。
        """
        : """
        Full race suite `go test -race -count=1 ./...` passed across all 6 packages (**0 data races**):

        - `internal/relay` (`0.84s`): concurrent reconnects, stale `epoch` rejection, and jittered backoff passed cleanly.
        - `internal/e2ee` (`0.52s`): bidirectional AES-256-GCM framing and stream sequence checks are race-free.

        Branch `feat/e2ee-reconnect` is clean and ready to merge.
        """

      await self.finishReviewTurn(
        threadID: threadID,
        turnID: turnID,
        activityStatus: "completed",
        activityOutput: raceOutput,
        activityExitCode: 0,
        activityDurationMs: 1_840,
        assistantText: summary
      )
    }

    lock.lock()
    activeStreamTasks[threadID] = task
    lock.unlock()

    return try receiptData(thread: threadID, turn: turnID)
  }

  private func finishReviewTurn(
    threadID: String,
    turnID: String,
    activityStatus: String,
    activityOutput: String?,
    activityExitCode: Int?,
    activityDurationMs: Int?,
    assistantText: String
  ) async {
    let assistantItemID: String? = withLock {
      guard var thread = threads[threadID],
        let tidx = thread.turns.lastIndex(where: { $0.id == turnID })
      else {
        return nil
      }
      if let aidx = thread.turns[tidx].items.lastIndex(where: { $0.role == "activity" }) {
        thread.turns[tidx].items[aidx].status = activityStatus
        if let activityOutput { thread.turns[tidx].items[aidx].toolOutput = activityOutput }
        if let activityExitCode { thread.turns[tidx].items[aidx].toolExitCode = activityExitCode }
        if let activityDurationMs { thread.turns[tidx].items[aidx].toolDurationMs = activityDurationMs }
        let updatedActivity = thread.turns[tidx].items[aidx]
        if let ev = decodeEvent(["kind": "item", "turnId": turnID, "item": encodeItem(updatedActivity)]) {
          broadcastLocked(threadID, event: ev)
        }
      }
      let newID = nextID("item-as")
      threads[threadID] = thread
      return newID
    }
    guard let assistantItemID else { return }

    await streamTextChunks(
      threadID: threadID, turnID: turnID, itemID: assistantItemID, role: "assistant",
      fullText: assistantText)
    guard !Task.isCancelled else { return }
    completeTurn(threadID: threadID, turnID: turnID, addedTokens: 1_420)
  }

  // MARK: - Incremental Realistic SSE Stream Generator

  private func spawnSimulatedReply(
    threadID: String,
    turnID: String,
    prompt: String,
    isSteering: Bool = false,
    initialDelayMs: Int = 120
  ) {
    let task = Task { [weak self] in
      guard let self else { return }
      if initialDelayMs > 0 {
        try? await Task.sleep(for: .milliseconds(initialDelayMs))
      }
      guard !Task.isCancelled else { return }

      let isZH = (DemoLocale.current == .zhHans || DemoLocale.current == .zhHant)
      let plan = self.buildSimulatedReplyContent(prompt: prompt, isZH: isZH, isSteering: isSteering)

      let (reasonID, toolID, replyID) = self.withLock {
        (self.nextID("item-r"), self.nextID("item-t"), self.nextID("item-as"))
      }

      // 1. Stream collapsible reasoning deltas
      await self.streamTextChunks(
        threadID: threadID, turnID: turnID, itemID: reasonID, role: "reasoning",
        fullText: plan.reasoning, chunkSize: 18, stepDelayMs: 40)
      guard !Task.isCancelled else { return }

      // 2. Emit shell/search activity (inProgress -> completed)
      let startTool = ChatItem(
        id: toolID,
        role: "activity",
        text: plan.toolTitle,
        status: "inProgress",
        toolKind: "command",
        toolDetail: plan.toolDetail
      )
      self.upsertItemAndBroadcast(threadID: threadID, turnID: turnID, item: startTool)
      try? await Task.sleep(for: .milliseconds(420))
      guard !Task.isCancelled else { return }

      let doneTool = ChatItem(
        id: toolID,
        role: "activity",
        text: plan.toolTitle,
        status: "completed",
        toolKind: "command",
        toolDetail: plan.toolDetail,
        toolOutput: plan.toolOutput,
        toolExitCode: 0,
        toolDurationMs: plan.toolDurationMs
      )
      self.upsertItemAndBroadcast(threadID: threadID, turnID: turnID, item: doneTool)
      try? await Task.sleep(for: .milliseconds(140))
      guard !Task.isCancelled else { return }

      // 3. Stream rich Markdown / code / formula reply
      if isSteering {
        self.broadcast(threadID, dict: [
          "kind": "textStart",
          "turnId": turnID,
          "item": ["id": replyID, "role": "assistant", "text": ""],
        ])
      }
      await self.streamTextChunks(
        threadID: threadID, turnID: turnID, itemID: replyID, role: "assistant",
        fullText: plan.reply, chunkSize: 24, stepDelayMs: 36)
      guard !Task.isCancelled else { return }

      // 4. Finalize turn & auto-drain queued message if present
      self.completeTurn(threadID: threadID, turnID: turnID, addedTokens: 1_860)
      self.drainNextQueuedIfAny(threadID: threadID)
    }

    lock.lock()
    activeStreamTasks[threadID] = task
    lock.unlock()
  }

  private func streamTextChunks(
    threadID: String,
    turnID: String,
    itemID: String,
    role: String,
    fullText: String,
    chunkSize: Int = 22,
    stepDelayMs: Int = 38
  ) async {
    var cursor = fullText.startIndex
    var accumulated = ""
    while cursor < fullText.endIndex {
      if Task.isCancelled { return }
      let next = fullText.index(cursor, offsetBy: chunkSize, limitedBy: fullText.endIndex) ?? fullText.endIndex
      let slice = String(fullText[cursor..<next])
      accumulated += slice
      cursor = next

      withLock {
        if var thread = threads[threadID],
          let tidx = thread.turns.lastIndex(where: { $0.id == turnID })
        {
          if let iidx = thread.turns[tidx].items.firstIndex(where: { $0.id == itemID }) {
            thread.turns[tidx].items[iidx].text = accumulated
          } else {
            thread.turns[tidx].items.append(ChatItem(id: itemID, role: role, text: accumulated))
          }
          threads[threadID] = thread
          if let ev = decodeEvent([
            "kind": "delta",
            "turnId": turnID,
            "item": ["id": itemID, "role": role, "text": slice],
          ]) {
            broadcastLocked(threadID, event: ev)
          }
        }
      }

      try? await Task.sleep(for: .milliseconds(stepDelayMs))
    }
  }

  private func upsertItemAndBroadcast(threadID: String, turnID: String, item: ChatItem) {
    lock.lock()
    defer { lock.unlock() }
    guard var thread = threads[threadID],
      let tidx = thread.turns.lastIndex(where: { $0.id == turnID })
    else { return }
    if let iidx = thread.turns[tidx].items.firstIndex(where: { $0.id == item.id }) {
      thread.turns[tidx].items[iidx] = item
    } else {
      thread.turns[tidx].items.append(item)
    }
    threads[threadID] = thread
    if let ev = decodeEvent(["kind": "item", "turnId": turnID, "item": encodeItem(item)]) {
      broadcastLocked(threadID, event: ev)
    }
  }

  private func completeTurn(threadID: String, turnID: String, addedTokens: Int) {
    let now = Int(Date().timeIntervalSince1970)
    lock.lock()
    defer { lock.unlock() }
    activeStreamTasks.removeValue(forKey: threadID)
    guard var thread = threads[threadID],
      let tidx = thread.turns.lastIndex(where: { $0.id == turnID })
    else { return }
    thread.turns[tidx].status = "completed"
    thread.usageTokens = min(thread.usageWindow - 4_000, thread.usageTokens + addedTokens)
    thread.usageInput += addedTokens * 3 / 4
    thread.usageCached += addedTokens / 2
    thread.usageOutput += addedTokens / 4
    thread.usageTotal += addedTokens
    thread.chat = copyChat(thread.chat, active: false, state: nil, updated: now, runningCommand: false)
    threads[threadID] = thread

    if let usageEv = decodeEvent([
      "kind": "usage",
      "turnId": turnID,
      "tokens": thread.usageTokens,
      "window": thread.usageWindow,
      "input": thread.usageInput,
      "cached": thread.usageCached,
      "output": thread.usageOutput,
      "reasoning": thread.usageReasoning,
      "total": thread.usageTotal,
    ]) {
      broadcastLocked(threadID, event: usageEv)
    }

    if let turnEv = decodeEvent(["kind": "turn", "turn": encodeTurn(thread.turns[tidx])]) {
      broadcastLocked(threadID, event: turnEv)
    }
  }

  private struct SimulatedReplyPlan {
    let reasoning: String
    let toolTitle: String
    let toolDetail: String
    let toolOutput: String
    let toolDurationMs: Int
    let reply: String
  }

  private func buildSimulatedReplyContent(
    prompt: String, isZH: Bool, isSteering: Bool
  ) -> SimulatedReplyPlan {
    let lower = prompt.lowercased()
    let wantsMath = lower.contains("公式") || lower.contains("math") || lower.contains("latex") || lower.contains("katex") || lower.contains("方程")
    let wantsDiagram = lower.contains("图") || lower.contains("mermaid") || lower.contains("架构") || lower.contains("diagram") || lower.contains("flow")

    if wantsMath {
      return SimulatedReplyPlan(
        reasoning: isZH
          ? "检测到公式需求，组织一段包含行内与块级 KaTeX 方程的离线推导示例。"
          : "Detected a math request; preparing an offline KaTeX derivation with inline and display equations.",
        toolTitle: "搜索代码",
        toolDetail: "rg -n \"KaTeXRenderEngine\" ios/CodexMobile/Markdown/",
        toolOutput: "ios/CodexMobile/Markdown/KaTeXRenderEngine.swift:12:final class KaTeXRenderEngine",
        toolDurationMs: 29,
        reply: isZH
          ? """
          这是一段离线渲染的数值优化推导（无需外网 CDN）：

          设损失函数在步长 $\\eta > 0$ 下采用动量项 $\\beta \\in (0, 1)$ 更新：

          $$
          v_{t} = \\beta v_{t-1} + (1 - \\beta) \\nabla \\mathcal{L}(\\theta_t), \\quad \\theta_{t+1} = \\theta_t - \\eta \\frac{v_t}{\\sqrt{\\hat{s}_t} + \\epsilon}
          $$

          你可以长按本条消息体验**选择文本**、**复制 Markdown** 或**分享长图**。
          """
          : """
          Here is an offline-rendered KaTeX derivation (zero external CDN requests):

          For learning rate $\\eta > 0$ and momentum $\\beta \\in (0, 1)$:

          $$
          v_{t} = \\beta v_{t-1} + (1 - \\beta) \\nabla \\mathcal{L}(\\theta_t), \\quad \\theta_{t+1} = \\theta_t - \\eta \\frac{v_t}{\\sqrt{\\hat{s}_t} + \\epsilon}
          $$

          Long-press this message to try **Select Text**, **Copy Markdown**, or **Share Long Image**.
          """
      )
    }

    if wantsDiagram {
      return SimulatedReplyPlan(
        reasoning: isZH
          ? "检测到架构图需求，生成可交互切换「图表 / 代码」并支持全屏双指缩放的 Mermaid 流程图。"
          : "Detected a diagram request; generating an interactive Mermaid flowchart supporting Diagram/Code toggle and fullscreen zoom.",
        toolTitle: "读取文件",
        toolDetail: "docs/ARCHITECTURE.md",
        toolOutput: "Loaded 38 lines · Mermaid renderer ready",
        toolDurationMs: 19,
        reply: isZH
          ? """
          这是离线 Mermaid 链路架构图（轻点右上角可在**图表 / 代码**间切换，点击全屏支持双指缩放）：

          ```mermaid
          flowchart LR
              A[iOS / Android Modex] -->|LAN TLS 1.3 Pin| B[Desktop Modex Gateway]
              A -.->|Off-LAN P-256 E2EE| C[Zero-Knowledge Relay]
              C -.-> B
              B --> D[Local Codex Runtime]
          ```

          > 当前处于本地离线演示模式，所有流式响应均由设备本地模拟生成。
          """
          : """
          Here is an offline Mermaid architecture diagram (switch between **Diagram / Code** or tap fullscreen to pinch-zoom):

          ```mermaid
          flowchart LR
              A[iOS / Android Modex] -->|LAN TLS 1.3 Pin| B[Desktop Modex Gateway]
              A -.->|Off-LAN P-256 E2EE| C[Zero-Knowledge Relay]
              C -.-> B
              B --> D[Local Codex Runtime]
          ```

          > Running in offline demo mode — all streamed replies are simulated locally on-device.
          """
      )
    }

    let snippet = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    let shortRef = snippet.isEmpty ? (isZH ? "你的请求" : "your request") : String(snippet.prefix(36))
    let prefixZH = isSteering ? "已收到你的实时插话指令，立即调整方向：" : "已离线分析你的指令"
    let prefixEN = isSteering ? "Steered in-flight as requested:" : "Analyzed your prompt locally"

    return SimulatedReplyPlan(
      reasoning: isZH
        ? "解析用户指令「\(shortRef)」，检索演示工作区上下文并生成结构化代码建议与验证命令。"
        : "Parsing prompt \"\(shortRef)\", scanning the demo workspace context, and preparing an actionable code summary.",
      toolTitle: "运行命令",
      toolDetail: "git status --short && rg --files -g '*.swift' | head -n 4",
      toolOutput: """
        M  host/internal/relay/session.go
        M  engine/cache/tiered_slab.py
        ios/CodexMobile/App.swift
        ios/CodexMobile/Connection.swift
        """,
      toolDurationMs: 64,
      reply: isZH
        ? """
        \(prefixZH)「\(shortRef)」：

        1. **上下文核对**：已在演示工作区确认核心入口与状态边界，确保变更可回滚、零副作用。
        2. **推荐实现模板**：

        ```swift
        struct RetryBudget {
          let maxAttempts = 5
          func delay(for attempt: Int) -> Duration {
            .milliseconds(min(30_000, 500 * (1 << min(attempt, 6))))
          }
        }
        ```

        3. **下一步建议**：可继续在下方追问公式/架构图，或打开顶部概览查看**工作区改动**、**对话导航**与**上下文用量**。
        """
        : """
        \(prefixEN) for "\(shortRef)":

        1. **Workspace Check**: Verified the entrypoints and state invariants in the demo repository with zero side effects.
        2. **Suggested Implementation**:

        ```swift
        struct RetryBudget {
          let maxAttempts = 5
          func delay(for attempt: Int) -> Duration {
            .milliseconds(min(30_000, 500 * (1 << min(attempt, 6))))
          }
        }
        ```

        3. **Next Steps**: Ask for a KaTeX formula or Mermaid diagram below, or tap the title bar to inspect **Workspace Diffs**, **Turn Outline**, and **Context Usage**.
        """
    )
  }

  // MARK: - Queue Operations

  private func handleEnqueue(threadID: String, turnID: String, text: String) throws -> Data {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    lock.lock()
    guard var thread = threads[threadID] else {
      lock.unlock()
      throw LinkFailure.rejected
    }
    let item = DemoQueuedMessage(id: nextID("q"), text: trimmed, version: nextID("qv"))
    thread.queue.append(item)
    thread.chat = copyChat(thread.chat, queuedCount: thread.queue.count)
    threads[threadID] = thread
    if let ev = decodeEvent(["kind": "queue"]) { broadcastLocked(threadID, event: ev) }
    lock.unlock()
    return try receiptData(thread: threadID, turn: turnID)
  }

  private func handleEditQueued(threadID: String, entryID: String, text: String) throws -> Data {
    lock.lock()
    guard var thread = threads[threadID],
      let idx = thread.queue.firstIndex(where: { $0.id == entryID })
    else {
      lock.unlock()
      throw LinkFailure.changed
    }
    thread.queue[idx].text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    thread.queue[idx].version = nextID("qv")
    threads[threadID] = thread
    if let ev = decodeEvent(["kind": "queue"]) { broadcastLocked(threadID, event: ev) }
    lock.unlock()
    return try receiptData(thread: threadID, turn: "")
  }

  private func handleDeleteQueued(threadID: String, entryID: String) throws -> Data {
    lock.lock()
    guard var thread = threads[threadID] else {
      lock.unlock()
      throw LinkFailure.rejected
    }
    thread.queue.removeAll { $0.id == entryID }
    thread.chat = copyChat(thread.chat, queuedCount: thread.queue.count)
    threads[threadID] = thread
    if let ev = decodeEvent(["kind": "queue"]) { broadcastLocked(threadID, event: ev) }
    lock.unlock()
    return try receiptData(thread: threadID, turn: "")
  }

  private func handleReorderQueued(
    threadID: String, entryID: String, directionOrOrder: String
  ) throws -> Data {
    lock.lock()
    guard var thread = threads[threadID],
      let idx = thread.queue.firstIndex(where: { $0.id == entryID })
    else {
      lock.unlock()
      throw LinkFailure.changed
    }
    if directionOrOrder == "up" && idx > 0 {
      thread.queue.swapAt(idx, idx - 1)
    } else if directionOrOrder == "down" && idx + 1 < thread.queue.count {
      thread.queue.swapAt(idx, idx + 1)
    } else if directionOrOrder == "top" && idx > 0 {
      let moved = thread.queue.remove(at: idx)
      thread.queue.insert(moved, at: 0)
    }
    threads[threadID] = thread
    if let ev = decodeEvent(["kind": "queue"]) { broadcastLocked(threadID, event: ev) }
    lock.unlock()
    return try receiptData(thread: threadID, turn: "")
  }

  private func handleStartQueued(threadID: String, entryID: String) throws -> Data {
    lock.lock()
    guard var thread = threads[threadID],
      let idx = thread.queue.firstIndex(where: { $0.id == entryID || entryID.isEmpty })
    else {
      lock.unlock()
      throw LinkFailure.changed
    }
    let nextMsg = thread.queue.remove(at: idx)
    thread.chat = copyChat(thread.chat, queuedCount: thread.queue.count)
    threads[threadID] = thread
    if let ev = decodeEvent(["kind": "queue"]) { broadcastLocked(threadID, event: ev) }
    lock.unlock()
    return try handleStartTurn(threadID: threadID, text: nextMsg.text, model: "", effort: "", mode: nil)
  }

  private func drainNextQueuedIfAny(threadID: String) {
    lock.lock()
    guard let thread = threads[threadID], let first = thread.queue.first else {
      lock.unlock()
      return
    }
    let entryID = first.id
    lock.unlock()
    _ = try? handleStartQueued(threadID: threadID, entryID: entryID)
  }

  // MARK: - Pinning, Sections, Projects, Rename, Archive, Delete, Fork, Revert, Compact

  private func handlePin(threadID: String, pinned: Bool) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    guard var thread = threads[threadID] else { throw LinkFailure.rejected }
    thread.chat.pinned = pinned
    thread.chat.sectionId = pinned ? Self.pinnedSectionID : nil
    thread.chat.sectionPosition = pinned ? 0 : nil
    threads[threadID] = thread
    return try receiptData(thread: threadID, turn: "")
  }

  private func handleMoveSection(threadID: String, sectionID: String) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    guard var thread = threads[threadID] else { throw LinkFailure.rejected }
    if sectionID == Self.pinnedSectionID {
      thread.chat.pinned = true
      thread.chat.sectionId = Self.pinnedSectionID
    } else if sectionID.isEmpty {
      thread.chat.pinned = false
      thread.chat.sectionId = nil
    } else {
      thread.chat.pinned = false
      thread.chat.sectionId = sectionID
    }
    threads[threadID] = thread
    return try receiptData(thread: threadID, turn: "")
  }

  private func handleCreateSection(name: String) throws -> Data {
    let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { throw LinkFailure.rejected }
    lock.lock()
    defer { lock.unlock() }
    let palette = ["indigo", "teal", "blue", "orange", "green"]
    let id = nextID("sec")
    let color = palette[sections.count % palette.count]
    sections.append(Snapshot.ThreadSection(id: id, name: clean, color: color))
    return try receiptData(thread: "", turn: "", outcome: id)
  }

  private func handleUpdateSection(sectionID: String, name: String) throws -> Data {
    let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
    lock.lock()
    defer { lock.unlock() }
    guard let idx = sections.firstIndex(where: { $0.id == sectionID }), !clean.isEmpty else {
      throw LinkFailure.rejected
    }
    let old = sections[idx]
    sections[idx] = Snapshot.ThreadSection(id: old.id, name: clean, color: old.color, icon: old.icon)
    return try receiptData(thread: "", turn: "")
  }

  private func handleDeleteSection(sectionID: String) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    sections.removeAll { $0.id == sectionID }
    for key in threads.keys {
      if threads[key]?.chat.sectionId == sectionID {
        threads[key]?.chat.sectionId = nil
      }
    }
    return try receiptData(thread: "", turn: "")
  }

  private func handleReorderProject(projectID: String, beforeProjectID: String) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    guard let from = projects.firstIndex(where: { $0.id == projectID }) else {
      throw LinkFailure.rejected
    }
    let item = projects.remove(at: from)
    if let to = projects.firstIndex(where: { $0.id == beforeProjectID }) {
      projects.insert(item, at: to)
    } else {
      projects.append(item)
    }
    return try receiptData(thread: "", turn: "")
  }

  private func handleRenameProject(projectID: String, name: String) throws -> Data {
    let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
    lock.lock()
    defer { lock.unlock() }
    guard let idx = projects.firstIndex(where: { $0.id == projectID }), !clean.isEmpty else {
      throw LinkFailure.rejected
    }
    projects[idx] = Snapshot.Project(id: projectID, name: clean, unavailable: projects[idx].unavailable)
    return try receiptData(thread: "", turn: "")
  }

  private func handleMoveProject(threadID: String, projectID: String) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    guard var thread = threads[threadID] else { throw LinkFailure.rejected }
    thread.chat = copyChat(thread.chat, project: projectID)
    threads[threadID] = thread
    return try receiptData(thread: threadID, turn: "")
  }

  private func handleRenameThread(threadID: String, title: String) throws -> Data {
    let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
    lock.lock()
    defer { lock.unlock() }
    guard var thread = threads[threadID], !clean.isEmpty else { throw LinkFailure.rejected }
    thread.chat.title = clean
    threads[threadID] = thread
    if let ev = decodeEvent(["kind": "changed", "title": clean]) {
      broadcastLocked(threadID, event: ev)
    }
    return try receiptData(thread: threadID, turn: "")
  }

  private func handleArchiveThread(threadID: String, archived: Bool) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    guard var thread = threads[threadID] else { throw LinkFailure.rejected }
    thread.chat.isArchived = archived
    if archived {
      thread.chat.pinned = false
      if thread.chat.sectionId == Self.pinnedSectionID {
        thread.chat.sectionId = nil
      }
    }
    threads[threadID] = thread
    return try receiptData(thread: threadID, turn: "")
  }

  private func handleDeleteThread(threadID: String) throws -> Data {
    lock.lock()
    activeStreamTasks[threadID]?.cancel()
    activeStreamTasks.removeValue(forKey: threadID)
    threads.removeValue(forKey: threadID)
    threadOrder.removeAll { $0 == threadID }
    terminals.removeAll { $0.threadID == threadID }
    lock.unlock()
    return try receiptData(thread: threadID, turn: "")
  }

  private func handleMarkRead(threadID: String, unread: Bool) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    guard var thread = threads[threadID] else { throw LinkFailure.rejected }
    thread.chat.unread = unread
    threads[threadID] = thread
    return try receiptData(thread: threadID, turn: "")
  }

  private func handleForkThread(threadID: String, turnID: String) throws -> Data {
    let now = Int(Date().timeIntervalSince1970)
    lock.lock()
    defer { lock.unlock() }
    guard let source = threads[threadID] else { throw LinkFailure.rejected }
    let cutTurns: [ChatTurn]
    if let idx = source.turns.firstIndex(where: { $0.id == turnID }) {
      cutTurns = Array(source.turns.prefix(through: idx))
    } else {
      cutTurns = source.turns
    }
    let forkedID = nextID("demo-fork")
    let forkedChat = Snapshot.Chat(
      id: forkedID,
      title: source.chat.title + Self.t(" (分支)", " (Fork)", " (分支)", " (フォーク)"),
      project: source.chat.project,
      active: false,
      updated: now,
      created: now,
      model: source.chat.model,
      state: nil,
      branch: source.chat.branch,
      unread: false,
      fork: true,
      queuedCount: 0,
      runningCommand: false,
      isArchived: false,
      pinned: false,
      sectionId: nil,
      sectionPosition: nil
    )
    var forked = source
    forked.chat = forkedChat
    forked.turns = cutTurns
    forked.pendingReview = nil
    forked.queue = []
    forked.forkParentID = threadID
    threads[forkedID] = forked
    threadOrder.insert(forkedID, at: 0)
    return try receiptData(thread: forkedID, turn: cutTurns.last?.id ?? "")
  }

  private func handleRevertTurn(threadID: String, turnID: String) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    guard var thread = threads[threadID],
      let idx = thread.turns.firstIndex(where: { $0.id == turnID })
    else { throw LinkFailure.changed }
    thread.turns = Array(thread.turns.prefix(idx))
    thread.pendingReview = nil
    threads[threadID] = thread
    for ev in buildInitialStreamEventsLocked(for: thread) {
      broadcastLocked(threadID, event: ev)
    }
    return try receiptData(thread: threadID, turn: turnID)
  }

  private func handleCompactContext(threadID: String, turnID: String) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    guard var thread = threads[threadID], !thread.turns.isEmpty else {
      throw LinkFailure.changed
    }
    let lastIdx = thread.turns.count - 1
    let cmpItem = ChatItem(
      id: nextID("item-cmp"),
      role: "compaction",
      text: Self.t("上下文已压缩", "Context compacted"),
      status: "completed"
    )
    thread.turns[lastIdx].items.append(cmpItem)
    thread.usageTokens = max(6_400, Int(Double(thread.usageTokens) * 0.42))
    threads[threadID] = thread

    let tid = thread.turns[lastIdx].id
    if let itemEv = decodeEvent(["kind": "item", "turnId": tid, "item": encodeItem(cmpItem)]) {
      broadcastLocked(threadID, event: itemEv)
    }
    if let usageEv = decodeEvent([
      "kind": "usage",
      "turnId": tid,
      "tokens": thread.usageTokens,
      "window": thread.usageWindow,
      "total": thread.usageTotal,
    ]) {
      broadcastLocked(threadID, event: usageEv)
    }
    return try receiptData(thread: threadID, turn: tid)
  }

  private func handleGoalMutation(threadID: String, goal: [String: Any]?) throws -> Data {
    guard let op = goal?["operation"] as? String else { throw LinkFailure.rejected }
    lock.lock()
    defer { lock.unlock() }
    guard var thread = threads[threadID] else { throw LinkFailure.rejected }
    switch op {
    case "save":
      let obj = (goal?["objective"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let budget = goal?["budget"] as? Int
      thread.goal = DemoGoalState(
        status: thread.goal?.status ?? "paused",
        objective: obj,
        tokensUsed: thread.goal?.tokensUsed ?? thread.usageTokens,
        timeUsedSeconds: thread.goal?.timeUsedSeconds ?? 0,
        tokenBudget: budget,
        version: nextID("goal-v")
      )
    case "activate":
      thread.goal?.status = "active"
      thread.goal?.version = nextID("goal-v")
    case "pause":
      thread.goal?.status = "paused"
      thread.goal?.version = nextID("goal-v")
    case "clear":
      thread.goal = nil
    default:
      break
    }
    threads[threadID] = thread
    if let ev = decodeEvent(["kind": "goal"]) { broadcastLocked(threadID, event: ev) }
    return try receiptData(thread: threadID, turn: "")
  }

  // MARK: - Capability Boards, Quotas & Account Switch Mutations

  private func handleToggleMCP(serverID: String, enable: Bool) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    guard let idx = mcpServers.firstIndex(where: { $0.id == serverID }) else {
      throw LinkFailure.rejected
    }
    mcpServers[idx].configured = enable
    mcpServers[idx].state = enable ? "connected" : "disabled"
    mcpServers[idx].version = nextID("mcp-v")
    return try receiptData(thread: "", turn: "")
  }

  private func handleToggleSkill(threadID: String, skillID: String, enable: Bool) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    guard let idx = skills.firstIndex(where: { $0.id == skillID }) else {
      throw LinkFailure.rejected
    }
    skills[idx].enabled = enable
    skills[idx].version = nextID("sk-v")
    return try receiptData(thread: threadID, turn: "")
  }

  private func handlePluginMutation(kind: String, pluginID: String) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    guard let idx = plugins.firstIndex(where: { $0.id == pluginID }) else {
      throw LinkFailure.rejected
    }
    switch kind {
    case "enablePlugin": plugins[idx].enabled = true
    case "disablePlugin": plugins[idx].enabled = false
    case "installPlugin":
      plugins[idx].installed = true
      plugins[idx].enabled = true
    case "uninstallPlugin":
      plugins[idx].installed = false
      plugins[idx].enabled = false
    default: break
    }
    plugins[idx].version = nextID("plg-v")
    return try receiptData(thread: "", turn: "", needsLogin: false)
  }

  private func handleScheduleMutation(
    kind: String,
    threadID: String,
    entryID: String,
    text: String,
    scheduleDict: [String: Any]?
  ) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    switch kind {
    case "pauseSchedule", "resumeSchedule":
      if let idx = schedules.firstIndex(where: { $0.id == entryID }) {
        schedules[idx].active = (kind == "resumeSchedule")
        schedules[idx].version = nextID("sch-v")
      }
    case "muteSchedule", "unmuteSchedule":
      if let idx = schedules.firstIndex(where: { $0.id == entryID }) {
        schedules[idx].muted = (kind == "muteSchedule")
        schedules[idx].version = nextID("sch-v")
      }
    case "editSchedule":
      if let idx = schedules.firstIndex(where: { $0.id == entryID }) {
        if !text.isEmpty { schedules[idx].prompt = text }
        if let draft = decodeScheduleDraft(scheduleDict) {
          schedules[idx].name = draft.name
          schedules[idx].timing = draft
        }
        schedules[idx].version = nextID("sch-v")
      }
    case "createSchedule", "schedule":
      let draft = decodeScheduleDraft(scheduleDict) ?? ScheduleDraft(
        name: Self.t("新建定时任务", "New Scheduled Task"),
        frequency: "daily", hour: 9, minute: 0, weekday: 1, interval: 1)
      let targetThread = threads[threadID] != nil ? threadID : (threadOrder.first ?? "")
      schedules.append(
        DemoScheduleItem(
          id: nextID("sched"),
          name: draft.name.isEmpty ? Self.t("新建定时任务", "New Scheduled Task") : draft.name,
          prompt: text,
          threadID: targetThread,
          active: false,
          muted: false,
          timing: draft,
          version: nextID("sch-v")
        )
      )
    default: break
    }
    return try receiptData(thread: threadID, turn: "")
  }

  private func decodeScheduleDraft(_ dict: [String: Any]?) -> ScheduleDraft? {
    guard let dict, let data = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
    return try? JSONDecoder().decode(ScheduleDraft.self, from: data)
  }

  private func handleStopTerminal(threadID: String, terminalID: String) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    terminals.removeAll { $0.id == terminalID }
    return try receiptData(thread: threadID, turn: "")
  }

  private func handleMemoryMutation(kind: String, entry: String) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    let value: Bool? = kind == "enableMemory" ? true : (kind == "disableMemory" ? false : nil)
    switch entry {
    case "feature": memoryState.feature = value
    case "use": memoryState.use = value
    case "generate": memoryState.generate = value
    default: break
    }
    memoryState.version = nextID("mem-v")
    return try receiptData(thread: "", turn: "")
  }

  private func handleConsumeResetCredit() throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    guard quotaAccounts.indices.contains(activeAccountIndex) else {
      return try receiptData(thread: "", turn: "", outcome: "noCredit")
    }
    if quotaAccounts[activeAccountIndex].resetCreditsCount <= 0 {
      return try receiptData(thread: "", turn: "", outcome: "noCredit")
    }
    if quotaAccounts[activeAccountIndex].primaryUsedPercent == 0 {
      return try receiptData(thread: "", turn: "", outcome: "nothingToReset")
    }
    quotaAccounts[activeAccountIndex].resetCreditsCount -= 1
    quotaAccounts[activeAccountIndex].primaryUsedPercent = 0
    quotaAccounts[activeAccountIndex].primaryResetOffsetSec = 5 * 3600
    return try receiptData(thread: "", turn: "", outcome: "reset")
  }

  private func handleSwitchAccount(handle: String) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    guard let idx = quotaAccounts.firstIndex(where: { $0.switchHandle == handle }) else {
      throw LinkFailure.changed
    }
    activeAccountIndex = idx
    // Return nil grantVersion so QuotaSheet stays open and immediately syncs the newly active account!
    return try receiptData(thread: "", turn: "", grantVersion: nil, outcome: "switched")
  }

  // MARK: - Helper

  func copyChat(
    _ chat: Snapshot.Chat,
    project: String? = nil,
    active: Bool? = nil,
    state: String?? = nil,
    updated: Int? = nil,
    queuedCount: Int? = nil,
    runningCommand: Bool? = nil
  ) -> Snapshot.Chat {
    Snapshot.Chat(
      id: chat.id,
      title: chat.title,
      project: project ?? chat.project,
      active: active ?? chat.active,
      updated: updated ?? chat.updated,
      created: chat.created,
      model: chat.model,
      localDraft: chat.localDraft,
      state: state ?? chat.state,
      branch: chat.branch,
      unread: chat.unread,
      fork: chat.fork,
      queuedCount: queuedCount ?? chat.queuedCount,
      runningCommand: runningCommand ?? chat.runningCommand,
      isArchived: chat.isArchived,
      pinned: chat.pinned,
      sectionId: chat.sectionId,
      sectionPosition: chat.sectionPosition
    )
  }
}
