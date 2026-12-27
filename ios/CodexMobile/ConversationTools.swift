import SwiftUI

struct QueueItem: Decodable, Identifiable {
  let id, text, version: String
  let editable: Bool
}
struct PendingQueue: Decodable {
  let order: String?
  let items: [QueueItem]
  let more: Bool
}
struct ChatDetails: Decodable {
  struct Goal: Decodable {
    let status, objective: String
    let tokensUsed, timeUsedSeconds: Int
    let tokenBudget: Int?
    var label: String {
      switch status {
      case "active": return String(localized: "进行中")
      case "paused": return String(localized: "已暂停")
      case "blocked": return String(localized: "受阻")
      case "usageLimited": return String(localized: "达到用量限制")
      case "budgetLimited": return String(localized: "达到预算限制")
      case "complete": return String(localized: "已完成")
      default: return status
      }
    }
  }
  let moreTerminals: Bool?
  let tasks: [BackgroundTask]?
  let goal: Goal?
  let goalsEnabled: Bool?
  let goalVersion: String?
  let memory: String?
}

extension Conversation {
  func refreshQueue() async {
    guard streaming, !denied else { return }
    do {
      let next = try await API.fetch(
        PendingQueue.self, device, API.path("queue", ["thread": chat.id]))
      guard !Task.isCancelled, !denied else { return }
      queue = next
    } catch {
      if !Task.isCancelled { queue = nil }
    }
  }

  func changeQueue(
    _ kind: String, expected: String, entry: QueueItem? = nil, text: String = "",
    order: String? = nil
  )
    async
  {
    guard !busy, streaming, queue != nil else { return }
    guard current == expected, kind != "enqueue" || (live && permissionDraft == .inherit) else {
      error = LinkFailure.changed.localizedDescription
      return
    }
    if kind == "enqueue" {
      if hasUploadingFiles {
        error = String(localized: "附件正在上传，请稍候再发送。")
        return
      }
      if hasFailedFiles {
        error = String(localized: "有附件上传失败，请点按重试或移除后再发送。")
        return
      }
    }
    busy = true
    error = nil
    defer {
      busy = false
      queueRevision += 1
    }
    do {
      let sentQuotes = quotes
      let sentPhotoIDs = Set(photos.map(\.id))
      let sentFileIDs = kind == "enqueue" ? Set(files.map(\.id)) : []
      let attachmentIDs = kind == "enqueue" ? uploadedAttachmentIDs : []
      let composed = kind == "enqueue" ? composing(text) : text
      guard composed.utf8.count <= 64000 else {
        error = String(localized: "内容过长，请缩短消息或移除部分引用。")
        return
      }
      let request = Mutation(
        kind: kind, thread: chat.id, turn: expected, text: composed, entry: entry?.id ?? "",
        version: order ?? entry?.version ?? "",
        skills: kind == "enqueue" ? selectedSkills.map(\.id) : [],
        images: kind == "enqueue" ? photos.map(\.data) : [],
        attachments: attachmentIDs)
      let receipt = try await API.mutate(device, request)
      guard receipt.thread == chat.id else { throw LinkFailure.unknown }
      if kind == "enqueue" {
        quotes.removeAll { sentQuotes.contains($0) }
        photos.removeAll { sentPhotoIDs.contains($0.id) }
        files.removeAll { sentFileIDs.contains($0.id) }
        if !sentFileIDs.isEmpty {
          attachmentNotice = nil
          persistDraftFiles()
        }
      }
      if kind == "enqueue", draft == text {
        draft = ""
        ModexDraftStore.clear(deviceID: device.id, threadID: chat.id)
        selectedSkills.removeAll { request.skills.contains($0.id) }
      }
    } catch { self.error = error.localizedDescription }
  }
}

// Queue rows adapted from Multigravity (stationary bottom header + main-composer edit).
// See ../Multigravity-LICENSE.txt.
struct QueueCard: View {
  @State private var contentHeight: CGFloat = 0
  @State private var preview: QueueItem?
  @ObservedObject var chat: Conversation
  let queue: PendingQueue
  @State private var expanded = true
  @State private var removing: QueueItem?
  @State private var keyboardVisible = false

  private var listHeightLimit: CGFloat { keyboardVisible ? 96 : 180 }

  private func queueItemRow(index: Int, item: QueueItem, expected: String) -> some View {
    let isBeingEdited = chat.editingQueueItem?.id == item.id
    let indexColor: Color = index == 0 ? .indigo : .secondary
    let indexBg: Color = index == 0 ? Color.indigo.opacity(0.14) : Color(uiColor: .tertiarySystemFill)
    let rowBg: Color = isBeingEdited ? Color.indigo.opacity(0.10) : Color(uiColor: .tertiarySystemFill)
    let strokeColor: Color = isBeingEdited ? Color.indigo.opacity(0.35) : .clear
    let summaryText = item.text.split(whereSeparator: \.isNewline).joined(separator: " ")

    return HStack(alignment: .center, spacing: 9) {
      Text("\(index + 1)")
        .font(.system(size: 10.5, weight: .bold).monospacedDigit())
        .foregroundColor(indexColor)
        .frame(width: 18, height: 18)
        .background(Circle().fill(indexBg))
      Button {
        preview = item
      } label: {
        VStack(alignment: .leading, spacing: 3) {
          Text(summaryText)
            .font(.system(size: 13.5))
            .lineSpacing(2)
            .foregroundColor(.primary)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
          HStack(spacing: 6) {
            if index == 0 {
              Text("下一条")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.indigo)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Color.indigo.opacity(0.12), in: Capsule())
            }
            if isBeingEdited {
              Text("编辑中")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.orange)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Color.orange.opacity(0.14), in: Capsule())
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .accessibilityHint("轻点预览消息并调整顺序")
      .accessibilityIdentifier("queue.preview.\(index)")
      if !chat.live && index != 0 {
        Button {
          Task { await chat.changeQueue("startQueued", expected: expected, entry: item) }
        } label: {
          Image(systemName: "arrow.right.circle.fill").foregroundStyle(Color.indigo)
        }
        .accessibilityLabel("立即发送第 \(index + 1) 条")
      }
      if item.editable {
        Button("编辑", systemImage: "pencil.circle.fill") {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          chat.beginEditingQueueItem(item, expectedTurn: expected)
        }
        .foregroundStyle(isBeingEdited ? Color.indigo : Color.secondary)
      }
      Button("移除", systemImage: "trash.circle.fill", role: .destructive) {
        removing = item
      }
      .foregroundStyle(Color.red.opacity(0.85))
    }
    .font(.system(size: 20))
    .labelStyle(.iconOnly)
    .buttonStyle(.plain)
    .padding(9)
    .background(rowBg, in: RoundedRectangle(cornerRadius: 10))
    .overlay(RoundedRectangle(cornerRadius: 10).stroke(strokeColor, lineWidth: 0.8))
  }

  private func queueFooterHeader(expected: String) -> some View {
    let countLabel = String(queue.items.count) + (queue.more ? "+" : "")
    return HStack {
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.snappy(duration: 0.22, extraBounce: 0)) { expanded.toggle() }
      } label: {
        HStack(spacing: 5) {
          Image(systemName: "list.bullet.rectangle")
            .foregroundStyle(.indigo)
          Text("待发队列").fontWeight(.semibold)
          Text(countLabel).monospacedDigit()
            .font(.caption.weight(.bold))
            .foregroundStyle(.indigo)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Color.indigo.opacity(0.12), in: Capsule())
          Image(systemName: expanded ? "chevron.down" : "chevron.up")
            .font(.caption2.bold())
            .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .foregroundStyle(.primary)
      Spacer()
      if !chat.live, let first = queue.items.first {
        Button {
          Task { await chat.changeQueue("startQueued", expected: expected, entry: first) }
        } label: {
          Text("立即发送")
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.indigo, in: Capsule())
            .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("queue.start")
      }
    }
    .font(.subheadline)
  }

  var body: some View {
    let expected = chat.current
    let estimatedHeight = contentHeight > 0 ? contentHeight : CGFloat(max(1, queue.items.count)) * 58
    let scrollHeight = min(listHeightLimit, estimatedHeight)
    VStack(alignment: .leading, spacing: 8) {
      if expanded {
        ScrollView {
          VStack(spacing: 8) {
            ForEach(Array(queue.items.enumerated()), id: \.element.id) { index, item in
              queueItemRow(index: index, item: item, expected: expected)
            }
          }
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height.rounded(.up)
          } action: { h in
            if h > 1 && abs(h - contentHeight) > 1 { contentHeight = h }
          }
        }
        .frame(height: scrollHeight)
        .layoutPriority(1)
        .scrollBounceBehavior(.basedOnSize)

        if !chat.live && queue.items.count > 1 {
          Text("发送后，其余消息可能按顺序自动运行。").font(.caption).foregroundStyle(.secondary)
        }
        Divider().opacity(0.35)
      }

      // Stationary bottom header so expand/collapse grows upward without moving the tap target
      queueFooterHeader(expected: expected)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .background(
      Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 16).stroke(Color.primary.opacity(0.06), lineWidth: 0.6)
    )
    .padding(.horizontal, 12)
    .disabled(chat.busy || !chat.streaming)
    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) {
      _ in
      keyboardVisible = true
    }
    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) {
      _ in
      keyboardVisible = false
    }
    .sheet(item: $preview) { item in
      QueuePreview(chat: chat, queue: queue, item: item, expected: expected)
    }
    .confirmationDialog(
      "从电脑和手机的队列中移除这条消息？",
      isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
      titleVisibility: .visible, presenting: removing
    ) { item in
      Button("移除消息", role: .destructive) {
        Task { await chat.changeQueue("deleteQueued", expected: expected, entry: item) }
      }
      Button("取消", role: .cancel) {}
    }
  }
}

struct ThreadTasks: View {
  @ObservedObject var chat: Conversation
  @Environment(\.dismiss) private var dismiss
  @State private var details: ChatDetails?
  @State private var loadNumber = 0
  @State private var draft: GoalDraft?
  @State private var decision: GoalMutation?
  @State private var actionError: String?
  @State private var saving = false
  @State private var error: String?
  var body: some View {
    NavigationStack {
      List {
        if let actionError { Text(actionError).foregroundStyle(.orange) }
        if let error { Text(error).foregroundStyle(.orange) }
        if let details {
          if details.goalsEnabled == true {
            Section("会话目标") {
              if let goal = details.goal {
                LabeledContent("状态", value: goal.label)
                Text(goal.objective).textSelection(.enabled)
                LabeledContent("已用 Token", value: goal.tokensUsed.formatted())
                if let budget = goal.tokenBudget { LabeledContent("预算", value: budget.formatted()) }
                LabeledContent(
                  "运行时间",
                  value: Duration.seconds(goal.timeUsedSeconds).formatted(
                    .time(pattern: .hourMinuteSecond)))
              } else {
                Label("当前对话未设置目标", systemImage: "target").foregroundStyle(.secondary)
              }
              if let version = details.goalVersion {
                GoalControls(
                  goal: details.goal, version: version, draft: $draft, decision: $decision
                )
                .disabled(saving || chat.busy || !chat.streaming)
              }
            }
          }
          if let tasks = details.tasks {
            Section("后台任务 · \(tasks.count)") {
              if tasks.isEmpty {
                Label("没有正在运行的后台终端", systemImage: "terminal").foregroundStyle(.secondary)
              }
              ForEach(Array(tasks.enumerated()), id: \.offset) { index, t in
                TerminalRow(
                  device: chat.device, chat: chat.chat, task: t, index: index, refresh: refresh
                )
                .id(t.id ?? String(index))
              }
              if details.moreTerminals == true {
                Text("未列出全部任务，请在桌面查看。").font(.footnote).foregroundStyle(.secondary)
              }
            }
          }
          if let memory = details.memory {
            Section("此会话使用的记忆摘要") {
              if memory.isEmpty {
                Text("当前没有可读摘要").foregroundStyle(.secondary)
              } else {
                Text(memory).font(.subheadline).textSelection(.enabled)
              }
            }
          }
        } else if error == nil {
          ProgressView()
        }
      }
      .navigationTitle("任务与记忆").navigationBarTitleDisplayMode(.inline)
      .refreshable { await refresh() }
      .confirmationDialog(
        decision?.question ?? String(localized: "确认更改？"),
        isPresented: Binding(get: { decision != nil }, set: { if !$0 { decision = nil } }),
        titleVisibility: .visible, presenting: decision
      ) { request in
        if request.operation == "clear" {
          Button("确认移除", role: .destructive) { Task { await perform(request) } }
        } else {
          Button("确认更改") { Task { await perform(request) } }
        }
        Button("取消", role: .cancel) {}
      }
      .sheet(item: $draft) { d in
        GoalEditor(draft: d) { request in try await changeGoal(request) }
      }
      .task(id: chat.detailsRevision) {
        await refresh()
        while !Task.isCancelled && !chat.denied {
          do { try await Task.sleep(for: .seconds(6)) } catch { return }
          if !saving && !chat.denied && !Task.isCancelled { await refresh() }
        }
      }
      .onChange(of: chat.denied) { _, value in
        if value {
          details = nil
          dismiss()
        }
      }
    }.modexPage()
  }
  func perform(_ request: GoalMutation) async {
    do { try await changeGoal(request) } catch { actionError = error.localizedDescription }
  }
  func changeGoal(_ request: GoalMutation) async throws {
    guard chat.streaming, !chat.busy, !saving, !chat.denied, request.version == details?.goalVersion
    else { throw LinkFailure.changed }
    chat.busy = true
    saving = true
    actionError = nil
    defer {
      chat.busy = false
      saving = false
      chat.detailsRevision += 1
    }
    let receipt = try await API.mutate(
      chat.device, Mutation(kind: "goal", thread: chat.chat.id, goal: request))
    guard receipt.thread == chat.chat.id else { throw LinkFailure.unknown }
  }
  @MainActor func refresh() async {
    loadNumber += 1
    let ticket = loadNumber
    do {
      let value = try await API.fetch(
        ChatDetails.self, chat.device, API.path("details", ["thread": chat.chat.id]))
      if !Task.isCancelled && !chat.denied && loadNumber == ticket {
        details = value
        error = nil
      }
    } catch {
      if !Task.isCancelled && loadNumber == ticket {
        details = nil
        self.error = error.localizedDescription
      }
    }
  }
}
