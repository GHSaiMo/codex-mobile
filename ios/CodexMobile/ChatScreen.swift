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
  @State private var search = ""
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
  private var transcript: some View {
    ScrollViewReader { scroll in
      ScrollView {
        LazyVStack(spacing: 14) {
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
              canReadChanges: chat.canReadChanges, steps: chat.steps[turn.id] ?? [], turn: turn
            ).equatable().id(turn.id)
          }
          ForEach(chat.reviews) { prompt in
            ReviewCard(chat: chat, prompt: prompt).id(prompt.id + prompt.version)
          }
          Color.clear.frame(height: 2).id("bottom").onAppear { follow = true }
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
      .defaultScrollAnchor(.bottom)
      .simultaneousGesture(
        DragGesture(minimumDistance: 12).onChanged { movement in
          if movement.translation.height > 12 { follow = false }
        }
      )
      .scrollDismissesKeyboard(.interactively)
      .overlay(alignment: .bottomTrailing) {
        if !follow && !chat.turns.isEmpty {
          Button {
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
        if !Task.isCancelled && follow && !expanded && !chat.paging {
          scroll.scrollTo("bottom", anchor: .bottom)
        }
      }
      .onChange(of: target) { _, item in
        if let item {
          follow = item == "bottom"
          scroll.scrollTo(item, anchor: follow ? .bottom : .top)
          target = nil
        }
      }
      .sheet(isPresented: $jump) { navigator }
    }
  }
  private var titledTranscript: some View {
    transcript.navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .principal) {
          VStack(spacing: 2) {
            Button {
              jump = true
            } label: {
              Text(chat.chat.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                .foregroundStyle(.primary)
            }.buttonStyle(.plain)
            HStack(spacing: 4) {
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
        ToolbarItem(placement: .topBarTrailing) {
          Button {
            jump = true
          } label: {
            Image(systemName: "sidebar.right").foregroundStyle(.primary)
          }.accessibilityLabel("对话导航")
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
        .toolbar { Button("完成") { showSkills = false } }
      }
    }
  }
  private var navigator: some View {
    NavigationStack {
      List {
        Section {
          if !chat.cursor.isEmpty {
            Button("加载更早的消息") { Task { await chat.loadOlder() } }.disabled(chat.paging)
          }
          let matches = chat.turns.enumerated().filter { _, turn in
            search.isEmpty
              || turn.items.contains { $0.text.localizedCaseInsensitiveContains(search) }
          }
          ForEach(matches, id: \.element.id) { index, turn in
            let prompt =
              turn.items.first { item in
                search.isEmpty
                  ? item.role == "user" : item.text.localizedCaseInsensitiveContains(search)
              } ?? turn.items.first
            Button {
              jump = false
              target = turn.id
            } label: {
              VStack(alignment: .leading, spacing: 7) {
                HStack {
                  Text("第 \(index+1) 轮").font(.caption.bold()).foregroundStyle(Color.indigo)
                  if turn.startedAt > 0 {
                    Text(Date(timeIntervalSince1970: Double(turn.startedAt)), style: .time).font(
                      .caption2
                    ).foregroundStyle(.secondary)
                  }
                  Spacer()
                  if turn.status == "inProgress" {
                    Label("处理中", systemImage: "circle.dotted").foregroundStyle(.green).font(
                      .caption)
                  } else if turn.status == "interrupted" {
                    Text("已中断").foregroundStyle(.secondary).font(.caption)
                  }
                  Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                }
                Text(prompt?.text ?? "任务").font(.subheadline).lineLimit(3)
                let count = turn.items.filter { $0.role == "activity" }.count
                if count > 0 {
                  Label("\(count) 次工具调用", systemImage: "wrench.and.screwdriver").font(.caption2)
                    .foregroundStyle(.secondary)
                }
              }.padding(.vertical, 4)
            }.buttonStyle(.plain)
          }
        } header: {
          Text(search.isEmpty ? "已加载 \(chat.turns.count) 轮问答步骤" : "搜索已加载的轮次")
        }
      }.navigationTitle("对话大纲与步骤导轨").navigationBarTitleDisplayMode(.inline)
        .searchable(
          text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索本对话"
        )
        .toolbar {
          ToolbarItemGroup(placement: .topBarLeading) {
            Button("跳到开头", systemImage: "arrow.up.to.line") {
              jump = false
              target = chat.turns.first?.id
            }
            Button("跳到最新", systemImage: "arrow.down.to.line") {
              jump = false
              target = "bottom"
            }
          }
          ToolbarItem(placement: .confirmationAction) { Button("完成") { jump = false } }
        }
    }.presentationDetents([.medium, .large])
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
  let canReadChanges: Bool
  let steps: [PlanStep]
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.canFork == rhs.canFork && lhs.turn == rhs.turn && lhs.canReadChanges == rhs.canReadChanges
      && lhs.steps == rhs.steps
  }
  let turn: ChatTurn
  var body: some View {
    VStack(spacing: 13) {
      if turn.startedAt > 0 {
        Text(Date(timeIntervalSince1970: Double(turn.startedAt)), style: .time).font(.caption2)
          .foregroundStyle(.secondary).padding(.vertical, 5)
      }
      ForEach(turn.items) { item in
        if item.changes == true && canReadChanges {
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
