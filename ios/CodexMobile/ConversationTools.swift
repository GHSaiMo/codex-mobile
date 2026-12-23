import SwiftUI

struct QueueItem: Decodable, Identifiable {
  let id, text, version: String
  let editable: Bool
}
struct PendingQueue: Decodable {
  let items: [QueueItem]
  let more: Bool
}
struct ChatDetails: Decodable {
  struct Goal: Decodable {
    let status, objective: String
    let tokensUsed, timeUsedSeconds: Int
    let tokenBudget: Int?
    var label: String {
      [
        "active": "进行中", "paused": "已暂停", "blocked": "受阻", "usageLimited": "达到用量限制",
        "budgetLimited": "达到预算限制", "complete": "已完成",
      ][status] ?? status
    }
  }
  struct BackgroundTask: Decodable {
    let cpu: Double?
    let rss: Int?
  }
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

  func changeQueue(_ kind: String, expected: String, entry: QueueItem? = nil, text: String = "")
    async
  {
    guard !busy, streaming, queue != nil else { return }
    guard current == expected, kind != "enqueue" || live else {
      error = LinkFailure.changed.localizedDescription
      return
    }
    busy = true
    error = nil
    defer {
      busy = false
      queueRevision += 1
    }
    do {
      let request = Mutation(
        kind: kind, thread: chat.id, turn: expected, text: text, entry: entry?.id ?? "",
        version: entry?.version ?? "", skills: kind == "enqueue" ? selectedSkills.map(\.id) : [])
      let receipt = try await API.mutate(device, request)
      guard receipt.thread == chat.id else { throw LinkFailure.unknown }
      if kind == "enqueue", draft == text {
        draft = ""
        selectedSkills.removeAll { request.skills.contains($0.id) }
      }
    } catch { self.error = error.localizedDescription }
  }
}

struct QueueCard: View {
  @ObservedObject var chat: Conversation
  let queue: PendingQueue
  @State private var expanded = true
  @State private var editing: QueueItem?
  @State private var removing: QueueItem?
  @State private var text = ""
  var body: some View {
    let expected = chat.current
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Button {
          withAnimation { expanded.toggle() }
        } label: {
          HStack(spacing: 5) {
            Image(systemName: "list.bullet.rectangle")
            Text("队列").fontWeight(.semibold)
            Text(String(queue.items.count) + (queue.more ? "+" : "")).monospacedDigit()
              .padding(.horizontal, 7).padding(.vertical, 2).background(
                Color(uiColor: .tertiarySystemFill), in: Capsule())
            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
          }
        }.foregroundStyle(.primary)
        Spacer()
        if !chat.live, let first = queue.items.first {
          Button {
            Task { await chat.changeQueue("startQueued", expected: expected, entry: first) }
          } label: {
            Text("立即发送").font(.caption.weight(.medium)).padding(.horizontal, 10).padding(
              .vertical, 5
            ).background(Color.accentColor, in: Capsule()).foregroundStyle(.white)
          }
          .accessibilityIdentifier("queue.start")
        }
      }.font(.subheadline)
      if expanded {
        ScrollView {
          VStack(spacing: 8) {
            ForEach(queue.items) { item in
              HStack(alignment: .center, spacing: 8) {
                Image(systemName: "clock").foregroundStyle(.secondary)
                Text(item.text).font(.footnote).lineLimit(2).frame(
                  maxWidth: .infinity, alignment: .leading)
                if item.editable {
                  Button("编辑", systemImage: "pencil") {
                    text = item.text
                    editing = item
                  }
                }
                Button("移除", systemImage: "xmark.circle", role: .destructive) { removing = item }
              }.labelStyle(.iconOnly).buttonStyle(.borderless)
                .padding(9).background(
                  Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
            }
          }
        }.frame(height: min(124, CGFloat(queue.items.count) * 54))
      }
    }.padding(.horizontal, 14).padding(.vertical, 10)
      .background(
        Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16)
      )
      .padding(.horizontal, 12)
      .disabled(chat.busy || !chat.streaming)
      .alert(
        "编辑队列消息", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }),
        presenting: editing
      ) { item in
        TextField("消息", text: $text)
        Button("取消", role: .cancel) {}
        Button("保存") {
          Task { await chat.changeQueue("editQueued", expected: expected, entry: item, text: text) }
        }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
                HStack {
                  Label("后台终端 \(index+1)", systemImage: "terminal")
                  Spacer()
                  if let cpu = t.cpu { Text("CPU \(cpu.formatted())%") }
                  if let rss = t.rss { Text("\(rss/1024) MB") }
                }.font(.footnote)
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
      .toolbar { Button("完成") { dismiss() } }
      .refreshable { await refresh() }
      .confirmationDialog(
        decision?.question ?? "确认更改？",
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
      .task(id: chat.detailsRevision) { await refresh() }
      .onChange(of: chat.denied) { _, value in
        if value {
          details = nil
          dismiss()
        }
      }
    }.presentationDetents(details?.goalVersion == nil ? [.medium, .large] : [.large])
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
  func refresh() async {
    do {
      let value = try await API.fetch(
        ChatDetails.self, chat.device, API.path("details", ["thread": chat.chat.id]))
      if !Task.isCancelled && !chat.denied {
        details = value
        error = nil
      }
    } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
  }
}
