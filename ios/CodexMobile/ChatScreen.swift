import PhotosUI
import SwiftUI

struct ChatScreen: View {
  @StateObject private var chat: Conversation
  let full: Bool
  let openTask: (Snapshot.Chat) -> Void
  let openBranch: (Snapshot.Chat) -> Void
  @State private var forkTurn: String?
  @State private var showPhotos = false
  @State private var selected: [PhotosPickerItem] = []
  @State private var opened: ChatImageRef?
  @State private var selecting: ChatItem?
  @State private var patch: ChangeReference?
  @State private var showWorkspace = false
  @State private var showContext = false
  @State private var showTasks = false
  @State private var jump = false
  @State private var chooseModel = false
  @State private var showSkills = false
  @AppStorage("chat.tools") private var tools = ToolDisplay.summary
  @State private var visible: String?
  @State private var pinned: String?
  @State private var follow = true
  @State private var target: String?
  @State private var expanded = false
  @Environment(\.scenePhase) private var phase
  init(
    _ device: Device, _ item: Snapshot.Chat, full: Bool,
    openTask: @escaping (Snapshot.Chat) -> Void,
    openBranch: @escaping (Snapshot.Chat) -> Void
  ) {
    self.openBranch = openBranch
    self.openTask = openTask
    _chat = StateObject(wrappedValue: Conversation(device, item))
    self.full = full
  }
  @ViewBuilder
  private func messages(_ scroll: ScrollViewProxy) -> some View {
    if !chat.cursor.isEmpty {
      Button {
        let first = chat.turns.first?.id
        follow = false
        Task {
          await chat.loadOlder()
          if let first { scroll.scrollTo(first, anchor: .top) }
        }
      } label: {
        if chat.paging { ProgressView() } else { Text("加载更早的消息").font(.footnote) }
      }
      .disabled(chat.paging).accessibilityIdentifier("chat.earlier")
    }
    if chat.turns.isEmpty && chat.error == nil { ProgressView().padding() }
    ForEach(chat.turns) { turn in
      TurnBlock(
        selectText: { selecting = $0 }, preview: { opened = $0 },
        canFork: full && chat.canFork && chat.streaming && !chat.busy
          && turn.status == "completed", fork: { forkTurn = turn.id },
        viewChanges: { patch = $0 },
        tools: tools, canReadChanges: chat.canReadChanges, steps: chat.steps[turn.id] ?? [],
        turn: turn
      ).equatable().background {
        GeometryReader { proxy in
          Color.clear.preference(
            key: TurnPositions.self, value: [turn.id: proxy.frame(in: .named("transcript")).minY])
        }
      }.id(turn.id)
    }
    ForEach(chat.reviews) { prompt in
      ReviewCard(chat: chat, prompt: prompt).id(prompt.id + prompt.version)
    }
    Color.clear.frame(height: 2).id("bottom").onAppear {
      if pinned == nil && target == nil { follow = true }
    }
  }
  private var transcript: some View {
    ScrollViewReader { scroll in
      ScrollView {
        // Short conversations can shrink below the viewport after interruption.
        // Keep their rows mounted while the scroll anchor is settling.
        Group {
          if chat.turns.count <= 3 && chat.cursor.isEmpty {
            VStack(spacing: 14) { messages(scroll) }
          } else {
            LazyVStack(spacing: 14) { messages(scroll) }
          }
        }.padding(.horizontal, 16).padding(.bottom, 12)
          .onGeometryChange(for: Int.self) {
            Int($0.size.height.rounded())
          } action: { height in
            // A lazy review row may finish layout after the stream event.
            if height > 0 && follow && !chat.paging && !expanded {
              scroll.scrollTo("bottom", anchor: .bottom)
            }
          }
      }
      .coordinateSpace(name: "transcript")
      .onPreferenceChange(TurnPositions.self) { locations in
        let atTop =
          locations.filter { $0.value <= 45 }.max { $0.value < $1.value }
          ?? locations.min { $0.value < $1.value }
        if let id = atTop?.key, visible != id { visible = id }
      }
      .defaultScrollAnchor(.bottom)
      .simultaneousGesture(
        DragGesture(minimumDistance: 12).onChanged { movement in
          if abs(movement.translation.height) > 12 {
            target = nil
            pinned = nil
          }
          if movement.translation.height > 12 { follow = false }
        }
      )
      .scrollDismissesKeyboard(.interactively)
      .overlay(alignment: .bottomTrailing) {
        if !follow && !chat.turns.isEmpty {
          Button {
            target = nil
            pinned = nil
            follow = true
            withAnimation { scroll.scrollTo("bottom", anchor: .bottom) }
          } label: {
            Image(systemName: "chevron.down.2").frame(width: 42, height: 42)
          }.mgyGlassCapsule().padding(15).accessibilityLabel("跳到最新")
        }
      }
      .onGeometryChange(for: Int.self) {
        Int($0.size.height.rounded())
      } action: { height in
        if height > 0 && follow && !chat.paging && !expanded {
          scroll.scrollTo("bottom", anchor: .bottom)
        }
      }
      .onChange(of: chat.revision) { _, _ in
        if follow && !chat.paging { scroll.scrollTo("bottom", anchor: .bottom) }
      }
      // After the final delta a lazy stack can resize again, especially when a
      // progress row becomes a compaction marker. Re-anchor once layout settles.
      .task(id: chat.revision) {
        guard follow, !chat.paging, !expanded else { return }
        try? await Task.sleep(for: .milliseconds(180))
        guard !Task.isCancelled, follow, !expanded, !chat.paging else { return }
        scroll.scrollTo("bottom", anchor: .bottom)
        if chat.turns.last?.status == "interrupted" {
          try? await Task.sleep(for: .milliseconds(380))
          if !Task.isCancelled && follow && !expanded && !chat.paging {
            scroll.scrollTo("bottom", anchor: .bottom)
          }
        }
      }
      .task(id: target) {
        guard let id = target else { return }
        follow = id == "bottom"
        defer { if target == id { target = nil } }
        if !follow {
          while !chat.turns.contains(where: { $0.id == id }) {
            guard !Task.isCancelled, !chat.denied, !chat.paging, !chat.cursor.isEmpty else {
              return
            }
            let previous = chat.cursor
            await chat.loadOlder()
            if previous == chat.cursor { return }
          }
          pinned = id
        } else {
          pinned = nil
        }
        await Task.yield()
        guard !Task.isCancelled else { return }
        scroll.scrollTo(id, anchor: follow ? .bottom : .top)
        try? await Task.sleep(for: .milliseconds(210))
        if !Task.isCancelled { scroll.scrollTo(id, anchor: follow ? .bottom : .top) }
      }
      .sheet(isPresented: $jump) {
        TurnNavigator(chat: chat, current: position) { id in
          jump = false
          target = id
        }
      }
    }
  }
  private var position: String? { follow ? chat.turns.last?.id : pinned ?? visible }
  private var titledTranscript: some View {
    transcript.navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .principal) {
          VStack(spacing: 2) {
            Button {
              jump = true
            } label: {
              Text(chat.chat.title).font(.system(size: 14.5, weight: .semibold)).lineLimit(1)
                .foregroundStyle(.primary)
            }.buttonStyle(.plain)
            HStack(spacing: 8) {
              if !chat.turns.isEmpty {
                Button {
                  jump = true
                } label: {
                  HStack(spacing: 3) {
                    Text(chat.turnLabel(at: position)).monospacedDigit()
                    Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .bold))
                  }.font(.system(size: 10, weight: .semibold)).padding(.horizontal, 6).padding(
                    .vertical, 1.5
                  )
                  .foregroundStyle(.indigo).background(.indigo.opacity(0.09), in: Capsule())
                  .contentShape(Rectangle().inset(by: -4))
                }.buttonStyle(.plain).accessibilityLabel(chat.turnLabel(at: position))
                  .accessibilityIdentifier("chat.timeline")
              }
              Button {
                showContext = true
              } label: {
                if let u = chat.usage {
                  ContextMeter(usage: u)
                } else {
                  HStack(spacing: 4) {
                    Image(systemName: chat.streaming ? "circle.fill" : "circle.dashed").font(
                      .system(size: 7))
                    Text(
                      chat.denied
                        ? "未授权"
                        : !chat.streaming
                          ? "连接中" : !chat.reviews.isEmpty ? "等待确认" : chat.live ? "运行中" : "已连接")
                  }.font(.caption2.weight(.medium)).padding(.horizontal, 7).padding(.vertical, 1)
                    .background(.green.opacity(0.1), in: Capsule()).foregroundStyle(
                      chat.streaming ? Color.green : .secondary)
                }
              }.buttonStyle(.plain).accessibilityIdentifier("context.meter").accessibilityHint(
                "查看上下文用量与压缩选项")
              if chat.usage != nil && (chat.live || !chat.reviews.isEmpty) {
                Text(chat.reviews.isEmpty ? "运行中" : "等待确认").font(.caption2).foregroundStyle(
                  .secondary)
              }
            }
          }
        }
      }
  }
  var body: some View {
    VStack(spacing: 0) {
      titledTranscript
        .frame(height: expanded ? 0 : nil)
        .clipped()
        .accessibilityHidden(expanded)
      ChatComposer(chat: chat, full: full, expanded: $expanded, follow: $follow) { action in
        switch action {
        case .changes: showWorkspace = true
        case .model: chooseModel = true
        case .skills: showSkills = true
        case .compact: showContext = true
        case .tasks: showTasks = true
        case .photos: showPhotos = true
        case .plan: chat.changeMode()
        case .search:
          expanded = false
          jump = true
        }
      }
    }
    .modifier(ModelMenu(chat: chat))
    .task(id: chat.streaming) { if chat.streaming { await chat.indexEarlierTurns() } }
    .toolbar(expanded ? .hidden : .visible, for: .navigationBar)
    .confirmationDialog(
      "分叉新会话", isPresented: Binding(get: { forkTurn != nil }, set: { if !$0 { forkTurn = nil } }),
      titleVisibility: .visible, presenting: forkTurn
    ) { id in
      Button("在当前文件夹中分叉") { Task { await forkConversation(id) } }
      Button("取消", role: .cancel) {}
    } message: { _ in
      Text("将复制到选中轮次结束为止的对话，保留原会话。两个会话共用工作目录，文件不会回退。")
    }
    .onDisappear {
      MarkdownBlockCache.shared.clearAll()
      CodeSyntaxHighlighter.clearCache()
    }
    .onChange(of: chat.denied) { _, denied in
      if denied {
        jump = false
        chooseModel = false
        showContext = false
        showTasks = false
        showPhotos = false
        opened = nil
        selecting = nil
        showSkills = false
        MarkdownBlockCache.shared.clearAll()
        CodeSyntaxHighlighter.clearCache()
      }
    }
    .task(id: phase) { if phase == .active { await chat.subscribe() } }
    .task(id: chat.queueRevision) { await chat.refreshQueue() }
    .photosPicker(
      isPresented: $showPhotos, selection: $selected,
      maxSelectionCount: max(1, 3 - chat.photos.count), matching: .images
    )
    .onChange(of: selected) { _, items in
      if !items.isEmpty {
        selected = []
        Task { await chat.addPhotos(items) }
      }
    }
    .fullScreenCover(item: $opened) {
      SavedPhoto(image: $0, device: chat.device, thread: chat.chat.id)
    }
    .sheet(item: $selecting) { item in
      let rich = item.role == "assistant" && item.text.utf8.count <= 64000
      let plain = rich ? MarkdownPlainText.convert(item.text) : item.text
      TextSelectionSheet(
        content: plain.isEmpty ? item.text : plain, markdownContent: rich ? item.text : nil,
        onQuote: { snippet in chat.addQuote(snippet) })
    }
    .sheet(item: $patch) { ref in ChangesScreen(chat: chat, ref: ref) }
    .onChange(of: chat.canReadChanges) { _, enabled in if !enabled { patch = nil } }
    .sheet(isPresented: $showWorkspace) { WorkspaceSheet(chat: chat) }
    .sheet(isPresented: $showContext) { ContextSheet(chat: chat) }
    .sheet(isPresented: $showTasks) { ThreadTasks(chat: chat) }
    .sheet(isPresented: $chooseModel) {
      ModelSelector(device: chat.device, model: $chat.model, effort: $chat.effort)
    }
    .sheet(isPresented: $showSkills) {
      NavigationStack {
        LibraryScreen(
          device: chat.device, kind: "skills", thread: chat.chat,
          openTask: { item in
            showSkills = false
            openTask(item)
          },
          prepareSchedule: {
            let prefix = "请先拟定本对话的定时任务，等我确认后再创建或启用。"
            if !chat.draft.hasPrefix(prefix) { chat.draft = prefix + "\n" + chat.draft }
            showSkills = false
          },
          onDisabled: { id in chat.selectedSkills.removeAll { $0.id == id } },
          pick: { r in
            if !chat.selectedSkills.contains(where: { $0.id == r.id })
              && chat.selectedSkills.count < 8
            {
              chat.selectedSkills.append(r)
            }
            showSkills = false
          }
        )
        .presentationDragIndicator(.visible)
      }
    }
  }
  private func forkConversation(_ id: String) async {
    guard full, chat.canFork, chat.streaming, !chat.busy, !chat.denied,
      chat.turns.contains(where: { $0.id == id && $0.status == "completed" })
    else { return }
    chat.busy = true
    defer { chat.busy = false }
    chat.error = nil
    do {
      let receipt = try await API.mutate(
        chat.device, Mutation(kind: "fork", thread: chat.chat.id, turn: id))
      guard receipt.turn == id, !receipt.thread.isEmpty, receipt.thread != chat.chat.id,
        !chat.denied, chat.canFork
      else { throw LinkFailure.unknown }
      openBranch(
        .init(
          id: receipt.thread, title: "分叉自「" + chat.chat.title + "」", project: chat.chat.project,
          active: false, updated: nil, model: nil))
    } catch { chat.error = error.localizedDescription }
  }

}
struct TurnBlock: View, Equatable {
  let selectText: (ChatItem) -> Void
  let preview: (ChatImageRef) -> Void
  let canFork: Bool
  let fork: () -> Void
  let viewChanges: (ChangeReference) -> Void
  let tools: ToolDisplay
  let canReadChanges: Bool
  let steps: [PlanStep]
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.canFork == rhs.canFork && lhs.turn == rhs.turn && lhs.canReadChanges == rhs.canReadChanges
      && lhs.steps == rhs.steps && lhs.tools == rhs.tools
  }
  let turn: ChatTurn
  private struct Part: Identifiable {
    let first: ChatItem
    var calls: [ChatItem] = []
    var isGroup: Bool { calls.count > 1 }
    var id: String { first.id }
  }
  private var parts: [Part] {
    var rows: [Part] = []
    for item in turn.items {
      if item.role == "activity", !(canReadChanges && item.changes == true),
        !["failed", "declined", "denied", "error"].contains(item.status ?? "")
      {
        if tools == .hidden { continue }
        if tools == .summary {
          if rows.last?.calls.isEmpty == false {
            rows[rows.count - 1].calls.append(item)
          } else {
            rows.append(Part(first: item, calls: [item]))
          }
          continue
        }
      }
      rows.append(Part(first: item))
    }
    return rows
  }
  var body: some View {
    VStack(spacing: 13) {
      if turn.startedAt > 0 {
        Text(Date(timeIntervalSince1970: Double(turn.startedAt)), style: .time).font(.caption2)
          .foregroundStyle(.secondary).padding(.vertical, 5)
      }
      ForEach(parts) { part in
        let item = part.first
        if part.isGroup {
          ToolSummary(items: part.calls)
        } else if item.changes == true && canReadChanges {
          Button {
            viewChanges(ChangeReference(turn: turn.id, item: item.id))
          } label: {
            HStack(spacing: 8) {
              Image(systemName: "doc.text.fill").foregroundStyle(Color.accentColor)
              Text(item.text).font(.subheadline.weight(.medium))
              Spacer()
              Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(
                .secondary)
            }.padding(12).background(
              Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
          }.buttonStyle(.plain).accessibilityIdentifier("review.changes")
        } else if item.role == "compaction" {
          HStack(spacing: 8) {
            Rectangle().fill(Color.secondary.opacity(0.25)).frame(height: 1)
            Label(
              turn.status == "completed"
                ? "上下文已压缩" : turn.status == "inProgress" ? "正在压缩上下文" : "上下文压缩未完成",
              systemImage: "arrow.down.right.and.arrow.up.left"
            )
            .font(.caption.weight(.medium)).foregroundStyle(.secondary).fixedSize()
            Rectangle().fill(Color.secondary.opacity(0.25)).frame(height: 1)
          }.accessibilityIdentifier("context.item")
        } else if item.role == "activity" {
          ActivityRow(item: item)
        } else {
          if let refs = item.images {
            ForEach(refs) { ref in
              Button("查看图片", systemImage: "photo") { preview(ref) }.buttonStyle(.bordered)
                .frame(maxWidth: .infinity, alignment: item.role == "user" ? .trailing : .leading)
            }
          }
          if !item.text.isEmpty {
            MessageBubble(
              item: item, selectText: { selectText(item) },
              fork: canFork && item.role == "assistant" ? fork : nil,
              streaming: turn.status == "inProgress" && turn.items.last?.id == item.id)
          }
        }
      }
      if !steps.isEmpty { StepPlanCardView(steps: steps, running: turn.status == "inProgress") }
      if turn.status == "inProgress" {
        HStack {
          ProgressView().controlSize(.mini)
          Text("运行中").font(.caption)
          Spacer()
        }.foregroundStyle(.secondary)
      } else if turn.status == "interrupted" {
        Label("已中断", systemImage: "stop.circle").font(.caption).foregroundStyle(.secondary).frame(
          maxWidth: .infinity, alignment: .leading)
      }
    }
  }
}
struct MessageBubble: View {
  let item: ChatItem
  let selectText: () -> Void
  let fork: (() -> Void)?
  let streaming: Bool
  var isUser: Bool { item.role == "user" }
  var body: some View {
    HStack(alignment: .bottom, spacing: 0) {
      if isUser { Spacer(minLength: 32) }
      Group {
        if isUser {
          Text(verbatim: item.text)
        } else {
          ChatMarkdown(source: item.text, streaming: streaming)
        }
      }.font(isUser ? .system(size: 15.5) : .body).lineSpacing(3)
        .foregroundStyle(
          isUser ? .white : item.role == "error" ? Color.orange : Color.primary
        )
        .padding(.horizontal, 14).padding(.vertical, isUser ? 10 : 12)
        .background(
          isUser ? Color.indigo : Color(uiColor: .secondarySystemBackground),
          in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .contextMenu {
          Button("选择文本", systemImage: "selection.pin.in.out", action: selectText)
          Button("复制全文", systemImage: "doc.on.doc") {
            let plain =
              isUser || item.text.utf8.count > 64000
              ? item.text : MarkdownPlainText.convert(item.text)
            UIPasteboard.general.string = plain.isEmpty ? item.text : plain
            CopiedHUD.show()
          }
          if !isUser {
            Button("复制 Markdown", systemImage: "text.badge.checkmark") {
              UIPasteboard.general.string = item.text
              CopiedHUD.show("已复制 Markdown")
            }
          }
          if let fork { Button("分叉会话", systemImage: "arrow.triangle.branch", action: fork) }
        }
      if !isUser { Spacer(minLength: 28) }
    }
  }
}

private struct ActivityRow: View {
  let item: ChatItem
  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "terminal").font(.caption2)
      Text(item.text).lineLimit(2)
      if item.status == "inProgress" {
        ProgressView().controlSize(.mini)
      } else if item.status == "failed" {
        Image(systemName: "exclamationmark.circle").foregroundStyle(.red)
      }
      Spacer()
    }.font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 6)
  }
}
private struct ToolSummary: View {
  let items: [ChatItem]
  @State private var expanded = false
  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      Button {
        withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
      } label: {
        HStack(spacing: 7) {
          Image(systemName: "terminal").font(.caption2)
          Text("\(items.count) 次工具调用")
          if items.contains(where: { $0.status == "inProgress" }) {
            ProgressView().controlSize(.mini)
          }
          Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
          Spacer()
        }.font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 6)
          .frame(minHeight: 32).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityIdentifier("tools.summary")
      if expanded { ForEach(items) { item in ActivityRow(item: item) } }
    }
  }
}
