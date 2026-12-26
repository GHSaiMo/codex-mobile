import PhotosUI
import SwiftUI

// MARK: - Flat Transcript Row Model (Row-Level Virtualization & Equatable Isolation)

enum TranscriptRowKind: Equatable {
  case timestamp(startedAt: Int)
  case imageStrip(items: [ChatItem])
  case toolGroup(items: [ChatItem])
  case changes(item: ChatItem)
  case compaction(item: ChatItem, isActive: Bool, isFailed: Bool)
  case activity(item: ChatItem)
  case userPhotos(itemId: String, refs: [ChatImageRef], alignTrailing: Bool)
  case message(item: ChatItem, streaming: Bool, canFork: Bool)
  case planSteps(steps: [PlanStep], running: Bool)
  case activeStatus(turn: ChatTurn)
  case interrupted
}

struct TranscriptRow: Identifiable, Equatable {
  let id: String
  let turnId: String
  let isTurnJumpTarget: Bool
  let kind: TranscriptRowKind
}

enum TranscriptRowBuilder {
  private static func isImageViewActivity(_ item: ChatItem) -> Bool {
    item.role == "activity"
      && (item.text == "查看图像" || item.text == "生成图像")
      && !(item.images ?? []).isEmpty
      && !item.activityFailed
  }

  static func build(
    turns: [ChatTurn],
    reviews: [ReviewPrompt],
    steps: [String: [PlanStep]],
    tools: ToolDisplay,
    timestamps: Bool,
    canReadChanges: Bool,
    canForkBase: Bool
  ) -> [TranscriptRow] {
    let pendingQuestionsByTurn: [String: Set<String>] = {
      guard !reviews.isEmpty else { return [:] }
      var map: [String: Set<String>] = [:]
      for r in reviews where r.kind == "questions" {
        if let src = r.sourceItem {
          map[r.turn, default: []].insert(src)
        }
      }
      return map
    }()

    var rows: [TranscriptRow] = []
    rows.reserveCapacity(turns.count * 4)

    for turn in turns {
      let startIndex = rows.count
      let pending = turn.status == "inProgress" ? pendingQuestionsByTurn[turn.id] : nil
      let items: [ChatItem]
      if let pending, !pending.isEmpty {
        items = turn.items.filter { !($0.role == "assistant" && pending.contains($0.id)) }
      } else {
        items = turn.items
      }

      if turn.startedAt > 0 && timestamps {
        rows.append(
          TranscriptRow(
            id: "ts|\(turn.id)", turnId: turn.id, isTurnJumpTarget: false,
            kind: .timestamp(startedAt: turn.startedAt)))
      }

      var idx = 0
      while idx < items.count {
        let item = items[idx]
        let isSummarizableActivity =
          item.role == "activity"
          && !(canReadChanges && item.changes == true)
          && !item.activityFailed
          && (item.status != "inProgress" || tools != .hidden)

        if isSummarizableActivity && tools == .summary {
          var otherCalls: [ChatItem] = []
          var viewedImages: [ChatItem] = []
          var generatedImages: [ChatItem] = []
          while idx < items.count {
            let cur = items[idx]
            let ok =
              cur.role == "activity"
              && !(canReadChanges && cur.changes == true)
              && !cur.activityFailed
            if !ok { break }
            if isImageViewActivity(cur) {
              if cur.text == "生成图像" {
                generatedImages.append(cur)
              } else {
                viewedImages.append(cur)
              }
            } else {
              otherCalls.append(cur)
            }
            idx += 1
          }
          if let firstCall = otherCalls.first {
            if otherCalls.count > 1 {
              rows.append(
                TranscriptRow(
                  id: "tools|\(turn.id)|\(firstCall.id)", turnId: turn.id, isTurnJumpTarget: false,
                  kind: .toolGroup(items: otherCalls)))
            } else {
              rows.append(
                TranscriptRow(
                  id: "act|\(turn.id)|\(firstCall.id)", turnId: turn.id, isTurnJumpTarget: false,
                  kind: .activity(item: firstCall)))
            }
          }
          if let firstViewed = viewedImages.first {
            rows.append(
              TranscriptRow(
                id: "imgstrip|\(turn.id)|\(firstViewed.id)", turnId: turn.id,
                isTurnJumpTarget: false,
                kind: .imageStrip(items: viewedImages)))
          }
          if let firstGen = generatedImages.first {
            rows.append(
              TranscriptRow(
                id: "genstrip|\(turn.id)|\(firstGen.id)", turnId: turn.id, isTurnJumpTarget: false,
                kind: .imageStrip(items: generatedImages)))
          }
          continue
        }

        if isImageViewActivity(item) {
          if tools == .hidden {
            idx += 1
            continue
          }
          if let last = rows.last,
            last.turnId == turn.id,
            case .imageStrip(var existing) = last.kind,
            existing.first?.text == item.text
          {
            existing.append(item)
            rows[rows.count - 1] = TranscriptRow(
              id: last.id, turnId: turn.id, isTurnJumpTarget: last.isTurnJumpTarget,
              kind: .imageStrip(items: existing))
          } else {
            rows.append(
              TranscriptRow(
                id: "imgstrip|\(turn.id)|\(item.id)", turnId: turn.id, isTurnJumpTarget: false,
                kind: .imageStrip(items: [item])))
          }
          idx += 1
          continue
        }

        if isSummarizableActivity && tools == .hidden {
          idx += 1
          continue
        }

        if item.changes == true && canReadChanges {
          rows.append(
            TranscriptRow(
              id: "chg|\(turn.id)|\(item.id)", turnId: turn.id, isTurnJumpTarget: false,
              kind: .changes(item: item)))
        } else if item.role == "compaction" {
          let isLastItem = items.last?.id == item.id
          rows.append(
            TranscriptRow(
              id: "cmp|\(turn.id)|\(item.id)", turnId: turn.id, isTurnJumpTarget: false,
              kind: .compaction(
                item: item,
                isActive: turn.status == "inProgress" && isLastItem,
                isFailed: turn.status == "failed" && isLastItem)))
        } else if item.role == "activity" {
          rows.append(
            TranscriptRow(
              id: "act|\(turn.id)|\(item.id)", turnId: turn.id, isTurnJumpTarget: false,
              kind: .activity(item: item)))
        } else {
          if let refs = item.images, !refs.isEmpty {
            rows.append(
              TranscriptRow(
                id: "photos|\(turn.id)|\(item.id)", turnId: turn.id, isTurnJumpTarget: false,
                kind: .userPhotos(itemId: item.id, refs: refs, alignTrailing: item.role == "user")))
          }
          let hasMessageBody =
            item.role == "user"
            ? !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            : !item.text.isEmpty
          if hasMessageBody {
            let isStreaming = turn.status == "inProgress" && items.last?.id == item.id
            let canForkHere = canForkBase && turn.status == "completed" && item.role == "assistant"
            rows.append(
              TranscriptRow(
                id: "msg|\(turn.id)|\(item.id)", turnId: turn.id, isTurnJumpTarget: false,
                kind: .message(item: item, streaming: isStreaming, canFork: canForkHere)))
          }
        }
        idx += 1
      }

      if let turnSteps = steps[turn.id], !turnSteps.isEmpty {
        rows.append(
          TranscriptRow(
            id: "plan|\(turn.id)", turnId: turn.id, isTurnJumpTarget: false,
            kind: .planSteps(steps: turnSteps, running: turn.status == "inProgress")))
      }

      if turn.status == "inProgress" {
        rows.append(
          TranscriptRow(
            id: "active|\(turn.id)", turnId: turn.id, isTurnJumpTarget: false,
            kind: .activeStatus(turn: turn)))
      } else if turn.status == "interrupted" {
        rows.append(
          TranscriptRow(
            id: "int|\(turn.id)", turnId: turn.id, isTurnJumpTarget: false,
            kind: .interrupted))
      }

      // Pin the turn jump anchor directly on the turn's user prompt bubble (matching Multigravity),
      // falling back to trailing user photos, first non-timestamp row, or first row.
      if startIndex < rows.count {
        let slice = startIndex..<rows.count
        let targetIdx =
          slice.first(where: { idx in
            if case .message(let item, _, _) = rows[idx].kind { return item.role == "user" }
            return false
          })
          ?? slice.first(where: { idx in
            if case .userPhotos(_, _, let alignTrailing) = rows[idx].kind { return alignTrailing }
            return false
          })
          ?? slice.first(where: { idx in
            if case .timestamp = rows[idx].kind { return false }
            return true
          })
          ?? startIndex
        let chosen = rows[targetIdx]
        rows[targetIdx] = TranscriptRow(
          id: chosen.id, turnId: chosen.turnId, isTurnJumpTarget: true, kind: chosen.kind)
      }
    }

    return rows
  }
}

// MARK: - ChatScreen

struct ChatScreen: View {
  @StateObject private var chat: Conversation
  @State private var scrollHUD = ModexScrollHUD()
  let full: Bool
  let isArchived: Bool
  let isCurrent: () -> Bool
  let showSettings: () -> Void
  let openTask: (Snapshot.Chat) -> Void
  let openBranch: (Snapshot.Chat) -> Void
  let onMarkRead: () -> Void
  @State private var forkTurn: String?
  @State private var showPhotos = false
  @State private var selected: [PhotosPickerItem] = []
  @State private var gallery: GalleryPresentation?
  @State private var selecting: ChatItem?
  @State private var pendingQuote: String?
  @State private var reading: ReadingTarget?
  @State private var overview = false
  @State private var patch: ChangeReference?
  @State private var showWorkspace = false
  @State private var showContext = false
  @State private var showTasks = false
  @State private var jump = false
  @State private var chooseModel = false
  @State private var showSkills = false
  @AppStorage("chat.showContext") private var showMeter = true
  @AppStorage("chat.tools") private var tools = ToolDisplay.summary
  @AppStorage("chat.timestamps") private var timestamps = true
  @State private var target: String?
  @State private var expanded = false
  @Environment(\.scenePhase) private var phase

  init(
    _ device: Device, _ item: Snapshot.Chat, full: Bool,
    isArchived: Bool = false,
    isCurrent: @escaping () -> Bool,
    showSettings: @escaping () -> Void,
    openTask: @escaping (Snapshot.Chat) -> Void,
    onMarkRead: @escaping () -> Void = {},
    openBranch: @escaping (Snapshot.Chat) -> Void
  ) {
    self.showSettings = showSettings
    self.isCurrent = isCurrent
    self.openBranch = openBranch
    self.openTask = openTask
    self.onMarkRead = onMarkRead
    let conversation = Conversation(device, item)
    conversation.onMarkRead = onMarkRead
    _chat = StateObject(wrappedValue: conversation)
    self.full = full
    self.isArchived = isArchived
  }

  private func openDocumentOrImage(_ target: ReadingTarget) {
    if case .link(let ref) = target, ref.isImage {
      for turn in chat.turns.reversed() {
        for item in turn.items.reversed() where item.role == "assistant" && item.text.contains("](") {
          let analysis = DocumentLinkCache.shared.analyze(item.text)
          if let idx = analysis.allImageRefs.firstIndex(where: { $0.path == ref.path }) {
            let items = analysis.allImageRefs.map { r in
              let caption = analysis.imageCaptions[r.path] ?? ""
              return GalleryImageItem(
                title: caption.isEmpty ? r.title : caption,
                source: .document(r, turnId: turn.id, itemId: item.id)
              )
            }
            gallery = GalleryPresentation(
              items: items, initialIndex: idx, device: chat.device, threadId: chat.chat.id)
            return
          }
        }
      }
    }
    reading = target
  }

  private var followBinding: Binding<Bool> {
    Binding(
      get: { scrollHUD.isAutoFollowing },
      set: { enabled in
        if enabled {
          target = nil
          scrollHUD.enterFollowingBottom(rearmSettle: true)
          scrollHUD.pinner?.snapToBottom(animated: true)
        } else {
          scrollHUD.enterUserBrowsing()
        }
      }
    )
  }

  private var titledTranscript: some View {
    ChatTranscriptScrollView(
      chat: chat,
      transcript: chat.transcript,
      scrollHUD: scrollHUD,
      cursor: chat.cursor,
      paging: chat.paging,
      hasError: chat.error != nil,
      reviews: chat.reviews,
      canReadWorkspace: chat.canReadWorkspace,
      canReadDocuments: chat.canReadDocuments,
      canReadChanges: chat.canReadChanges,
      canFork: chat.canFork,
      streaming: chat.streaming,
      busy: chat.busy,
      full: full,
      tools: tools,
      timestamps: timestamps,
      expanded: expanded,
      target: target,
      jump: jump,
      setTarget: { target = $0 },
      setJump: { jump = $0 },
      selectText: { selecting = $0 },
      openGallery: { gallery = $0 },
      read: { openDocumentOrImage($0) },
      fork: { forkTurn = $0 },
      viewChanges: { patch = $0 }
    )
    .equatable()
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          Button("对话导航", systemImage: "list.bullet") {
            overview = false
            jump = true
          }
          Button("设置", systemImage: "gearshape") {
            overview = false
            showSettings()
          }.accessibilityIdentifier("chat.settings")
          Button("复制会话 ID", systemImage: "doc.on.doc") {
            UIPasteboard.general.string = chat.chat.id
            CopiedHUD.show("已复制会话 ID")
          }
          if full {
            Button("打开插件与任务中心", systemImage: "puzzlepiece.extension") {
              overview = false
              showSkills = true
            }
          }
        } label: {
          HStack(spacing: 4) {
            if chat.live {
              Circle()
                .fill(Color.green)
                .frame(width: 6.5, height: 6.5)
            }
            Image(systemName: "sidebar.trailing")
              .font(.system(size: 16, weight: .medium))
              .foregroundStyle(.indigo)
          }
        } primaryAction: {
          UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) { overview.toggle() }
        }
        .tint(.indigo)
        .accessibilityLabel(overview ? "收起概览" : "会话概览").accessibilityIdentifier("chat.overview")
      }
      ToolbarItem(placement: .principal) {
        ChatToolbarPrincipal(
          chat: chat,
          transcript: chat.transcript,
          scrollHUD: scrollHUD,
          showMeter: showMeter,
          onOpenJump: { jump = true },
          onOpenContext: { showContext = true }
        )
      }
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      titledTranscript
        .frame(height: expanded ? 0 : nil)
        .clipped()
        .accessibilityHidden(expanded)
      if !expanded, chat.reviews.contains(where: { $0.kind == "questions" }) {
        QuestionPanel(chat: chat)
      }
      ChatComposer(chat: chat, full: full, expanded: $expanded, follow: followBinding) { action in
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
    .overlay(alignment: .topTrailing) {
      if overview && !expanded {
        ZStack(alignment: .topTrailing) {
          Color.black.opacity(0.001).onTapGesture { overview = false }
          ConversationHub(
            chat: chat, full: full, close: { overview = false }, settings: showSettings,
            open: { action in
              overview = false
              switch action {
              case .changes: showWorkspace = true
              case .compact: showContext = true
              case .skills: showSkills = true
              case .tasks: showTasks = true
              case .search: jump = true
              default: break
              }
            },
            read: {
              overview = false
              openDocumentOrImage($0)
            }
          )
          .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .topTrailing)))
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
      // Keep warm Markdown / syntax / image LRU caches and live turn probes across
      // modal presentations (e.g. full-screen image gallery); stop transient scroll
      // animations and flush pending session writes cleanly.
      scrollHUD.gestureFreeze.setActive(false)
      scrollHUD.pinner?.stopChaseAnimation()
      ModexSessionCache.shared.flushPendingWrites()
    }
    .onChange(of: chat.denied) { _, denied in
      if denied {
        jump = false
        chooseModel = false
        showContext = false
        showTasks = false
        showPhotos = false
        gallery = nil
        reading = nil
        overview = false
        showWorkspace = false
        selecting = nil
        pendingQuote = nil
        showSkills = false
        MarkdownBlockCache.shared.clearAll()
        InlineMarkdownCache.shared.clearAll()
        CodeSyntaxHighlighter.clearCache()
        ModexImageCache.shared.clearAll()
        DocumentLinkCache.shared.clearAll()
      }
    }
    .task(id: phase) {
      chat.onMarkRead = onMarkRead
      if phase == .active { await chat.subscribe(while: isCurrent) }
    }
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
    .fullScreenCover(item: $gallery) {
      FullScreenImageGallerySheet(presentation: $0)
    }
    .sheet(item: $reading) { target in
      switch target {
      case .link(let ref): LinkedDocumentSheet(chat: chat, ref: ref)
      case .reply(let reply): WorkspaceFilePreviewSheet(chat: chat, reply: reply)
      case .image(let item): MessageShareCard(chat: chat, item: item)
      }
    }
    .fullScreenCover(
      item: $selecting,
      onDismiss: {
        if let pendingQuote, !chat.denied { chat.addQuote(pendingQuote) }
        pendingQuote = nil
      }
    ) { item in
      let rich = item.role == "assistant" && item.text.utf8.count <= 64000
      let plain = rich ? MarkdownPlainText.convert(item.text) : item.text
      TextSelectionSheet(
        content: plain.isEmpty ? item.text : plain, markdownContent: rich ? item.text : nil,
        onQuote: chat.denied || chat.busy ? nil : { pendingQuote = $0 })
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
      }.modexPage()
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

// MARK: - Isolated Toolbar & Floating Button Subviews (Zero Transcript Invalidation)

private struct ChatToolbarPrincipal: View {
  @ObservedObject var chat: Conversation
  let transcript: TranscriptState
  let scrollHUD: ModexScrollHUD
  let showMeter: Bool
  let onOpenJump: () -> Void
  let onOpenContext: () -> Void

  var body: some View {
    let turnIDs = transcript.turnIDs
    let position = scrollHUD.positionTurnID(latestTurnID: turnIDs.last)
    VStack(spacing: 2) {
      Button(action: onOpenJump) {
        Text(chat.chat.title).font(.system(size: 14.5, weight: .semibold)).lineLimit(1)
          .foregroundStyle(.primary)
      }.buttonStyle(.plain)
      HStack(spacing: 8) {
        if !turnIDs.isEmpty {
          Button(action: onOpenJump) {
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
        Button(action: onOpenContext) {
          if let u = chat.usage, showMeter || u.fraction >= 0.70 {
            ContextMeter(usage: u)
          } else {
            HStack(spacing: 4) {
              if (transcript.isLive && chat.streaming && chat.reviews.isEmpty)
                || (chat.isShowingCached && !chat.streaming && !chat.denied)
              {
                ProgressView()
                  .controlSize(.mini)
                  .tint(chat.streaming ? .green : .secondary)
              } else {
                Image(systemName: chat.streaming ? "circle.fill" : "circle.dashed").font(
                  .system(size: 6.5))
              }
              Text(
                chat.denied
                  ? "未授权"
                  : !chat.streaming
                    ? (chat.isShowingCached ? "同步中" : "连接中")
                    : !chat.reviews.isEmpty ? "等待确认" : transcript.isLive ? "运行中" : "已连接")
            }.font(.system(size: 10, weight: .semibold)).padding(.horizontal, 7).padding(.vertical, 1.5)
              .background(
                (chat.reviews.isEmpty ? Color.green : Color.orange).opacity(0.12), in: Capsule()
              )
              .foregroundStyle(
                !chat.streaming
                  ? Color.secondary : !chat.reviews.isEmpty ? Color.orange : Color.green)
          }
        }.buttonStyle(.plain).accessibilityIdentifier("context.meter").accessibilityHint(
          "查看上下文用量与压缩选项")
        if let usage = chat.usage, showMeter || usage.fraction >= 0.70,
          transcript.isLive || !chat.reviews.isEmpty
        {
          Text(chat.reviews.isEmpty ? "运行中" : "等待确认").font(.caption2).foregroundStyle(
            .secondary)
        }
      }
    }
  }
}

private struct ChatJumpToBottomButton: View {
  let scrollHUD: ModexScrollHUD
  let hasTurns: Bool
  let onTap: () -> Void

  var body: some View {
    if !scrollHUD.isNearBottom && hasTurns {
      Button(action: onTap) {
        Image(systemName: "chevron.down.2")
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(.indigo)
          .frame(width: 42, height: 42)
      }
      .mgyGlassCapsule()
      .padding(15)
      .accessibilityLabel("跳到最新")
    }
  }
}

// MARK: - Isolated Transcript Scroll Container (Zero PreferenceKeys, Flat LazyVStack Rows)

private struct ChatTranscriptScrollView: View, Equatable {
  // Note: `chat` is passed as a plain reference (NOT `@ObservedObject`) and this view
  // conforms to `Equatable`, so typing into `chat.draft` NEVER invalidates the transcript list.
  // High-frequency updates come strictly from `@Observable transcript` inside `body`.
  let chat: Conversation
  let transcript: TranscriptState
  let scrollHUD: ModexScrollHUD
  let cursor: String
  let paging: Bool
  let hasError: Bool
  let reviews: [ReviewPrompt]
  let canReadWorkspace: Bool
  let canReadDocuments: Bool
  let canReadChanges: Bool
  let canFork: Bool
  let streaming: Bool
  let busy: Bool
  let full: Bool
  let tools: ToolDisplay
  let timestamps: Bool
  let expanded: Bool
  let target: String?
  let jump: Bool
  let setTarget: (String?) -> Void
  let setJump: (Bool) -> Void
  let selectText: (ChatItem) -> Void
  let openGallery: (GalleryPresentation) -> Void
  let read: (ReadingTarget) -> Void
  let fork: (String) -> Void
  let viewChanges: (ChangeReference) -> Void
  @State private var highlightedRowID: String? = nil
  @State private var highlightClearTask: Task<Void, Never>? = nil

  private func jumpTargetRowID(for turnId: String, in rows: [TranscriptRow]) -> String? {
    rows.first(where: { $0.turnId == turnId && $0.isTurnJumpTarget })?.id
      ?? rows.first(where: { $0.turnId == turnId })?.id
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.chat === rhs.chat
      && lhs.cursor == rhs.cursor
      && lhs.paging == rhs.paging
      && lhs.hasError == rhs.hasError
      && lhs.reviews == rhs.reviews
      && lhs.canReadWorkspace == rhs.canReadWorkspace
      && lhs.canReadDocuments == rhs.canReadDocuments
      && lhs.canReadChanges == rhs.canReadChanges
      && lhs.canFork == rhs.canFork
      && lhs.streaming == rhs.streaming
      && lhs.busy == rhs.busy
      && lhs.full == rhs.full
      && lhs.tools == rhs.tools
      && lhs.timestamps == rhs.timestamps
      && lhs.expanded == rhs.expanded
      && lhs.target == rhs.target
      && lhs.jump == rhs.jump
  }

  @ViewBuilder
  private func rowList(
    _ rows: [TranscriptRow],
    reviews: [ReviewPrompt],
    scroll: ScrollViewProxy
  ) -> some View {
    if !cursor.isEmpty {
      Button {
        let anchorRowID = rows.first?.id
        scrollHUD.enterUserBrowsing()
        Task {
          await chat.loadOlder()
          if let anchorRowID { scroll.scrollTo(anchorRowID, anchor: .top) }
        }
      } label: {
        if paging {
          ProgressView().controlSize(.small).padding(.vertical, 6)
        } else {
          Label("加载更早的消息", systemImage: "clock.arrow.circlepath")
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.indigo)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
            .overlay(Capsule().stroke(Color.indigo.opacity(0.22), lineWidth: 0.7))
        }
      }
      .buttonStyle(.plain)
      .padding(.top, 4)
      .disabled(paging).accessibilityIdentifier("chat.earlier")
    }

    if transcript.turns.isEmpty && !hasError {
      ProgressView().padding()
    }

    ForEach(rows) { row in
      EquatableTranscriptRow(
        row: row,
        isHighlighted: highlightedRowID == row.id,
        device: chat.device,
        threadId: chat.chat.id,
        canReadWorkspace: canReadWorkspace,
        canReadDocuments: canReadDocuments,
        selectText: selectText,
        openGallery: openGallery,
        read: read,
        loadImages: { await chat.inlineImages($0) },
        fork: { fork(row.turnId) },
        viewChanges: viewChanges
      )
      .equatable()
      .background(ModexRowProbe(rowId: row.id, turnId: row.turnId, hud: scrollHUD))
      .id(row.id)
    }

    ForEach(reviews) { prompt in
      ReviewCard(chat: chat, prompt: prompt).id(prompt.id + prompt.version)
    }

    Color.clear.frame(height: 2).id("bottom")
  }

  var body: some View {
    let turns = transcript.turns
    let nonQuestionReviews = reviews.filter { $0.kind != "questions" }
    let canForkBase = full && canFork && streaming && !busy
    let rows = TranscriptRowBuilder.build(
      turns: turns,
      reviews: reviews,
      steps: transcript.steps,
      tools: tools,
      timestamps: timestamps,
      canReadChanges: canReadChanges,
      canForkBase: canForkBase
    )
    let orderedTurnIDs = turns.map(\.id)

    GeometryReader { geo in
      let bubbleWidth = max(min(geo.size.width, 820) - 88, 200)
      ScrollViewReader { scroll in
        ScrollView {
          // Only use eager VStack for truly tiny (<= 6 rows) short conversations;
          // long single-turn or multi-turn chats ALWAYS use LazyVStack virtualization.
          Group {
            if rows.count <= 6 && cursor.isEmpty {
              VStack(spacing: 12) { rowList(rows, reviews: nonQuestionReviews, scroll: scroll) }
            } else {
              LazyVStack(spacing: 12) { rowList(rows, reviews: nonQuestionReviews, scroll: scroll) }
            }
          }
          .padding(.horizontal, 16)
          .padding(.bottom, 12)
          .environment(\.markdownAvailableWidth, bubbleWidth)
          .environment(\.modexGestureFreeze, scrollHUD.gestureFreeze)
          .background(
            ModexScrollPinner(
              hud: scrollHUD,
              orderedTurnIDs: orderedTurnIDs,
              isPaging: paging,
              isExpanded: expanded,
              onUserInterruptFollow: {
                if target != nil { setTarget(nil) }
              }
            )
          )
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .overlay(alignment: .bottomTrailing) {
          ChatJumpToBottomButton(scrollHUD: scrollHUD, hasTurns: !turns.isEmpty) {
            setTarget(nil)
            scrollHUD.enterFollowingBottom(rearmSettle: true)
            if scrollHUD.pinner != nil {
              scrollHUD.pinner?.snapToBottom(animated: true)
            } else {
              withAnimation { scroll.scrollTo("bottom", anchor: .bottom) }
            }
          }
        }
        .onChange(of: transcript.revision) { _, _ in
          guard scrollHUD.isAutoFollowing, !paging, !expanded else { return }
          if scrollHUD.pinner == nil {
            scroll.scrollTo("bottom", anchor: .bottom)
          }
        }
        .onChange(of: streaming) { wasStreaming, isStreaming in
          if !wasStreaming && isStreaming && scrollHUD.isAutoFollowing && !scrollHUD.isUserDragging {
            scrollHUD.extendInitialSettle(0.75)
            scrollHUD.pinner?.snapToBottom(animated: false)
          }
        }
        .task(id: target) {
          guard let id = target else { return }
          let wantBottom = id == "bottom"
          if wantBottom {
            scrollHUD.enterFollowingBottom(rearmSettle: true)
          } else {
            scrollHUD.enterUserBrowsing()
            scrollHUD.isNearBottom = false
          }
          defer { if target == id { setTarget(nil) } }
          if wantBottom {
            await Task.yield()
            guard !Task.isCancelled else { return }
            if let pinner = scrollHUD.pinner {
              pinner.snapToBottom(animated: false)
            } else {
              scroll.scrollTo("bottom", anchor: .bottom)
            }
            return
          }
          while !transcript.turns.contains(where: { $0.id == id }) {
            guard !Task.isCancelled, !chat.denied, !chat.paging, !chat.cursor.isEmpty else {
              return
            }
            let previous = chat.cursor
            await chat.loadOlder()
            if previous == chat.cursor { return }
          }
          scrollHUD.pinnedTurnId = id
          scrollHUD.visibleTurnId = id
          await Task.yield()
          guard !Task.isCancelled else { return }

          let latestRows = TranscriptRowBuilder.build(
            turns: transcript.turns,
            reviews: reviews,
            steps: transcript.steps,
            tools: tools,
            timestamps: timestamps,
            canReadChanges: canReadChanges,
            canForkBase: full && canFork && streaming && !busy
          )
          guard let targetRowID = jumpTargetRowID(for: id, in: latestRows) else { return }

          // Pass 1: bring target user bubble into the LazyVStack viewport
          scroll.scrollTo(targetRowID, anchor: .top)

          // Match Multigravity's indigo outer highlight ring for 1.8s after jumping to a turn
          highlightClearTask?.cancel()
          withAnimation(.easeIn(duration: 0.15)) {
            highlightedRowID = targetRowID
          }
          highlightClearTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1800))
            guard !Task.isCancelled, highlightedRowID == targetRowID else { return }
            withAnimation(.easeOut(duration: 0.3)) {
              highlightedRowID = nil
            }
          }

          // Pass 2 & 3: settle exact UIKit frame alignment once LazyVStack finishes layout measurement
          for delayMs in [60, 220] {
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, !scrollHUD.isUserDragging else { return }
            if scrollHUD.pinner?.alignRowToTop(rowId: targetRowID, topPadding: 12) != true {
              scroll.scrollTo(targetRowID, anchor: .top)
            }
          }
        }
        .onDisappear {
          highlightClearTask?.cancel()
          highlightClearTask = nil
        }
        .sheet(isPresented: Binding(get: { jump }, set: { setJump($0) })) {
          TurnNavigator(
            chat: chat,
            current: scrollHUD.positionTurnID(latestTurnID: turns.last?.id)
          ) { id in
            setJump(false)
            setTarget(id)
          }
        }
      }
    }
  }
}

// MARK: - Equatable Row Renderer

private struct EquatableTranscriptRow: View, Equatable {
  let row: TranscriptRow
  let isHighlighted: Bool
  let device: Device
  let threadId: String
  let canReadWorkspace: Bool
  let canReadDocuments: Bool
  let selectText: (ChatItem) -> Void
  let openGallery: (GalleryPresentation) -> Void
  let read: (ReadingTarget) -> Void
  let loadImages: (ChatItem) async -> [String: UIImage]
  let fork: () -> Void
  let viewChanges: (ChangeReference) -> Void

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.row == rhs.row
      && lhs.isHighlighted == rhs.isHighlighted
      && lhs.device.id == rhs.device.id
      && lhs.threadId == rhs.threadId
      && lhs.canReadWorkspace == rhs.canReadWorkspace
      && lhs.canReadDocuments == rhs.canReadDocuments
  }

  var body: some View {
    rowContent
      .overlay {
        if isHighlighted {
          RoundedRectangle(cornerRadius: 18, style: .continuous)
            .stroke(Color.indigo, lineWidth: 2)
            .shadow(color: Color.indigo.opacity(0.35), radius: 6)
            .padding(.horizontal, -6)
            .padding(.vertical, -4)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
      }
      .animation(.easeOut(duration: 0.3), value: isHighlighted)
  }

  @ViewBuilder
  private var rowContent: some View {
    switch row.kind {
    case .timestamp(let startedAt):
      Text(Date(timeIntervalSince1970: Double(startedAt)), style: .time)
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.vertical, 4)
        .accessibilityIdentifier("turn." + row.turnId)

    case .imageStrip(let items):
      ImageViewStripView(
        items: items, device: device, threadId: threadId, openGallery: openGallery
      ).equatable()

    case .toolGroup(let items):
      ToolSummary(items: items).equatable()

    case .changes(let item):
      Button {
        viewChanges(ChangeReference(turn: row.turnId, item: item.id))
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

    case .compaction(_, let isActive, let isFailed):
      HStack(spacing: 10) {
        Rectangle()
          .fill(Color.secondary.opacity(0.24))
          .frame(maxWidth: .infinity, maxHeight: 0.6)
        HStack(spacing: 5) {
          if isActive {
            ProgressView()
              .controlSize(.mini)
              .tint(.indigo)
          } else {
            Image(systemName: "arrow.down.right.and.arrow.up.left")
              .font(.system(size: 10, weight: .semibold))
          }
          Text(
            isActive
              ? "正在压缩上下文…"
              : isFailed ? "上下文压缩未完成" : "上下文已压缩"
          )
          .font(.system(size: 11.5, weight: .medium))
        }
        .foregroundStyle(isActive ? Color.indigo : Color.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
          (isActive ? Color.indigo.opacity(0.08) : Color(uiColor: .secondarySystemBackground)),
          in: Capsule()
        )
        .fixedSize()
        Rectangle()
          .fill(Color.secondary.opacity(0.24))
          .frame(maxWidth: .infinity, maxHeight: 0.6)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 4)
      .accessibilityIdentifier("context.item")

    case .activity(let item):
      ActivityRow(item: item).equatable()

    case .userPhotos(_, let refs, let alignTrailing):
      UserPhotoStripView(
        refs: refs, device: device, threadId: threadId, alignTrailing: alignTrailing,
        openGallery: openGallery
      ).equatable()

    case .message(let item, let streaming, let canFork):
      MessageBubble(
        device: device, threadId: threadId, turnId: row.turnId,
        item: item, read: read, openGallery: openGallery, loadImages: loadImages,
        canReadWorkspace: canReadWorkspace,
        canReadDocuments: canReadDocuments,
        selectText: { selectText(item) },
        fork: canFork ? fork : nil,
        hasFork: canFork,
        streaming: streaming
      ).equatable()

    case .planSteps(let steps, let running):
      StepPlanCardView(steps: steps, running: running)

    case .activeStatus(let turn):
      ActiveTurnStatusPill(turn: turn)

    case .interrupted:
      Label("已中断", systemImage: "stop.circle").font(.caption).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

// MARK: - MessageBubble (Cached Link Analysis + Frame-0 Cached Images + Gesture Freeze)

struct MessageBubble: View, Equatable {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.modexGestureFreeze) private var gestureFreeze
  @AppStorage("chat.bubbleStyle") private var bubbleStyle = UserBubbleStyle.indigo
  let device: Device
  let threadId: String
  let turnId: String
  let item: ChatItem
  let read: (ReadingTarget) -> Void
  let openGallery: (GalleryPresentation) -> Void
  let loadImages: (ChatItem) async -> [String: UIImage]
  let canReadWorkspace: Bool
  let canReadDocuments: Bool
  let selectText: () -> Void
  let fork: (() -> Void)?
  let hasFork: Bool
  let streaming: Bool

  @State private var images: [String: UIImage]
  @State private var loadingImages = false
  @State private var imageRetry = 0
  @State private var freezeToken = ModexGestureFreezeToken()

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.device.id == rhs.device.id
      && lhs.threadId == rhs.threadId
      && lhs.turnId == rhs.turnId
      && lhs.item == rhs.item
      && lhs.canReadWorkspace == rhs.canReadWorkspace
      && lhs.canReadDocuments == rhs.canReadDocuments
      && lhs.hasFork == rhs.hasFork
      && lhs.streaming == rhs.streaming
  }

  init(
    device: Device,
    threadId: String,
    turnId: String,
    item: ChatItem,
    read: @escaping (ReadingTarget) -> Void,
    openGallery: @escaping (GalleryPresentation) -> Void,
    loadImages: @escaping (ChatItem) async -> [String: UIImage],
    canReadWorkspace: Bool,
    canReadDocuments: Bool,
    selectText: @escaping () -> Void,
    fork: (() -> Void)?,
    hasFork: Bool,
    streaming: Bool
  ) {
    self.device = device
    self.threadId = threadId
    self.turnId = turnId
    self.item = item
    self.read = read
    self.openGallery = openGallery
    self.loadImages = loadImages
    self.canReadWorkspace = canReadWorkspace
    self.canReadDocuments = canReadDocuments
    self.selectText = selectText
    self.fork = fork
    self.hasFork = hasFork
    self.streaming = streaming

    // Seed L1 cached images synchronously in init so warm scroll-back renders frame 0 without flashes.
    var initial: [String: UIImage] = [:]
    if canReadDocuments && !streaming && item.role == "assistant" && item.text.contains("](") {
      let analysis = DocumentLinkCache.shared.analyze(item.text)
      for ref in analysis.allImageRefs.prefix(16) {
        let src = GalleryImageSource.document(ref, turnId: turnId, itemId: item.id)
        if let hit = ModexImageLoader.cachedBestImage(device: device, threadId: threadId, source: src) {
          initial[ref.path] = hit
        }
      }
    }
    _images = State(initialValue: initial)
  }

  var isUser: Bool { item.role == "user" }

  private func openMessageImage(_ tapped: DocumentReference, analysis: AnalyzedMessageLinks) {
    let refs = analysis.allImageRefs.isEmpty ? [tapped] : analysis.allImageRefs
    let galleryItems = refs.map { ref in
      let caption = analysis.imageCaptions[ref.path] ?? ""
      return GalleryImageItem(
        title: caption.isEmpty ? ref.title : caption,
        source: .document(ref, turnId: turnId, itemId: item.id)
      )
    }
    let idx = refs.firstIndex(where: { $0.path == tapped.path }) ?? 0
    openGallery(
      GalleryPresentation(
        items: galleryItems, initialIndex: idx, device: device, threadId: threadId))
  }

  private func seedCachedImages(from refs: [DocumentReference]) -> [String: UIImage] {
    var seeded = images
    for ref in refs.prefix(16) {
      if seeded[ref.path] == nil {
        let src = GalleryImageSource.document(ref, turnId: turnId, itemId: item.id)
        if let hit = ModexImageLoader.cachedBestImage(device: device, threadId: threadId, source: src) {
          seeded[ref.path] = hit
        }
      }
    }
    return seeded
  }

  var body: some View {
    let palette = bubbleStyle.palette(for: scheme)
    // Single O(1) LRU cache hit replacing 3 redundant full-text AttributedString(markdown:) scans.
    let analysis: AnalyzedMessageLinks =
      (item.role == "assistant" && !streaming)
      ? DocumentLinkCache.shared.analyze(item.text)
      : .empty
    let showsImages = canReadDocuments && !streaming && !analysis.allImageRefs.isEmpty

    HStack(alignment: .bottom, spacing: 0) {
      if isUser { Spacer(minLength: 32) }
      Group {
        if isUser {
          let userText = item.text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
          Text(verbatim: userText)
            .font(.system(size: 15.5))
            .fixedSize(horizontal: false, vertical: true)
        } else {
          VStack(alignment: .leading, spacing: 10) {
            ChatMarkdown(
              source: item.text, streaming: streaming,
              openDocument: { ref in
                if ref.isImage {
                  openMessageImage(ref, analysis: analysis)
                } else {
                  read(.link(ref))
                }
              },
              openImage: { openMessageImage($0, analysis: analysis) },
              images: canReadDocuments ? images : [:],
              loadingImages: loadingImages,
              onRetryImages: showsImages ? { imageRetry += 1 } : nil
            )
            .onDisappear { freezeToken.cancel() }
            .task(id: showsImages ? "\(item.id)#\(item.text.utf8.count)#\(imageRetry)" : "none") {
              guard showsImages else {
                if !images.isEmpty { images = [:] }
                loadingImages = false
                return
              }
              let seeded = seedCachedImages(from: analysis.allImageRefs)
              if seeded.count != images.count {
                images = seeded
              }
              let allAlreadyCached = analysis.allImageRefs.prefix(16).allSatisfy {
                seeded[$0.path] != nil
              }
              if allAlreadyCached && imageRetry == 0 {
                loadingImages = false
                return
              }
              loadingImages = true
              let loaded = await loadImages(item)
              guard !Task.isCancelled else { return }
              freezeToken.waitForIdle(on: gestureFreeze) {
                images = loaded
                loadingImages = false
              }
            }
            if !analysis.linkedImages.isEmpty && canReadDocuments {
              InlineLinkedImagesRow(
                refs: analysis.linkedImages, images: images, loading: loadingImages,
                openImage: { openMessageImage($0, analysis: analysis) })
            }
            if !analysis.nonImageDocs.isEmpty {
              ForEach(analysis.nonImageDocs) { ref in
                ArtifactPreviewCard(
                  reference: ref,
                  canRead: ref.canPreview(documents: canReadDocuments, workspace: canReadWorkspace)
                ) { read(.link(ref)) }
              }
            }
          }
          .font(.body)
          .lineSpacing(3)
        }
      }
        .foregroundStyle(
          isUser ? palette.foreground : item.role == "error" ? Color.orange : Color.primary
        )
        .padding(.horizontal, 14).padding(.vertical, isUser ? 10 : 12)
        .background(
          isUser ? palette.background : Color(uiColor: .secondarySystemBackground),
          in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .overlay {
          if isUser, let border = palette.borderColor {
            RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(
              border, lineWidth: 0.6)
          }
        }
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 18, style: .continuous))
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
          if !streaming && item.role == "assistant" {
            Button("查看与分享文档", systemImage: "doc.richtext") { read(.reply(item)) }
            Button("分享长图", systemImage: "photo.badge.plus") { read(.image(item)) }
          }
          if let fork { Button("分叉会话", systemImage: "arrow.triangle.branch", action: fork) }
        }
      if !isUser { Spacer(minLength: 28) }
    }
  }
}

// MARK: - Activity, Tool Summary, Active Status Pill

private struct ActiveTurnStatusPill: View {
  let turn: ChatTurn

  private func elapsedText(at now: Date) -> String? {
    guard turn.startedAt > 0 else { return nil }
    let secs = max(0, Int(now.timeIntervalSince1970) - turn.startedAt)
    guard secs >= 2 else { return nil }
    let h = secs / 3600
    let m = (secs % 3600) / 60
    let s = secs % 60
    if h > 0 { return "\(h)时\(m)分" }
    if m > 0 { return "\(m)分\(s)秒" }
    return "\(s)秒"
  }

  private var phaseLabel: String {
    guard let last = turn.items.last else { return "处理中" }
    if last.role == "compaction" { return "正在压缩上下文" }
    if last.role == "activity" && last.status == "inProgress" {
      switch last.text {
      case "运行命令": return "正在运行命令"
      case "读取文件": return "正在读取文件"
      case "浏览目录": return "正在浏览目录"
      case "搜索代码": return "正在搜索代码"
      case "查看图像": return "正在查看图像"
      case "生成图像": return "正在生成图像"
      case "搜索网页": return "正在搜索网页"
      case "子代理任务": return "子代理运行中"
      default: return "运行中"
      }
    }
    return "处理中"
  }

  var body: some View {
    TimelineView(.periodic(from: .now, by: 1)) { context in
      HStack(spacing: 7) {
        ProgressView()
          .controlSize(.mini)
          .tint(.indigo)
        Text(phaseLabel)
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(.primary.opacity(0.85))
          .accessibilityIdentifier("active." + turn.id)
        if let elapsed = elapsedText(at: context.date) {
          Text("·")
            .foregroundStyle(.tertiary)
          Text(elapsed)
            .font(.system(size: 11.5, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
      }
      .padding(.horizontal, 11)
      .padding(.vertical, 6)
      .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
      .overlay(Capsule().stroke(Color.primary.opacity(0.06), lineWidth: 0.6))
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

extension ChatItem {
  fileprivate var activityFailed: Bool {
    ["failed", "declined", "denied", "error"].contains(status ?? "")
  }
  fileprivate var activitySymbol: String {
    if changes == true { return "doc.text" }
    switch text {
    case "运行命令": return "terminal"
    case "读取文件": return "doc.text.magnifyingglass"
    case "浏览目录": return "folder"
    case "搜索代码": return "magnifyingglass"
    case "查看图像", "生成图像": return "photo"
    case "搜索网页": return "globe"
    case "等待": return "clock"
    case "子代理任务": return "person.2"
    default: return "puzzlepiece.extension"
    }
  }
}

private struct ActivityRow: View, Equatable {
  let item: ChatItem
  static func == (lhs: Self, rhs: Self) -> Bool { lhs.item == rhs.item }

  var body: some View {
    HStack(spacing: 7) {
      Image(systemName: item.activitySymbol)
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(item.activityFailed ? Color.orange : Color.secondary)
        .frame(width: 15)
      Text(verbatim: item.text)
        .font(.system(size: 12.5))
        .foregroundStyle(item.activityFailed ? Color.primary : Color.secondary)
        .lineLimit(2)
      if item.status == "inProgress" {
        ProgressView().controlSize(.mini).tint(.indigo)
      } else if item.activityFailed {
        HStack(spacing: 3) {
          Image(systemName: "exclamationmark.circle.fill").font(.system(size: 10.5))
          Text(["declined", "denied"].contains(item.status ?? "") ? "已拒绝" : "失败")
            .font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(.orange)
        .padding(.horizontal, 6.5)
        .padding(.vertical, 2)
        .background(Color.orange.opacity(0.12), in: Capsule())
        .fixedSize()
      } else if item.status == "completed" {
        Image(systemName: "checkmark")
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(.green.opacity(0.8))
          .accessibilityLabel("已完成")
      }
      Spacer()
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 3)
  }
}

private struct ToolSummary: View, Equatable {
  let items: [ChatItem]
  @State private var expanded = false

  static func == (lhs: Self, rhs: Self) -> Bool { lhs.items == rhs.items }

  private var summaryTitle: String {
    var cmd = 0
    var read = 0
    var search = 0
    var image = 0
    var web = 0
    var subagent = 0
    var other = 0
    for it in items {
      switch it.text {
      case "运行命令": cmd += 1
      case "读取文件", "浏览目录": read += 1
      case "搜索代码": search += 1
      case "查看图像", "生成图像": image += 1
      case "搜索网页": web += 1
      case "子代理任务": subagent += 1
      default: other += 1
      }
    }
    var parts: [String] = []
    if cmd > 0 { parts.append("运行 \(cmd) 条命令") }
    if read > 0 { parts.append("探索 \(read) 处文件") }
    if search > 0 { parts.append("检索 \(search) 次") }
    if image > 0 { parts.append("查看 \(image) 张图像") }
    if web > 0 { parts.append("搜索网页 \(web) 次") }
    if subagent > 0 { parts.append("子代理 \(subagent) 次") }
    if other > 0 { parts.append("\(other) 项工具") }
    let joined = parts.joined(separator: " · ")
    let active = items.contains(where: { $0.status == "inProgress" })
    return active ? "正在\(joined)…" : "已\(joined)"
  }

  private var leadIcon: String {
    let unique = Set(items.map(\.activitySymbol))
    return unique.count == 1 ? (unique.first ?? "wrench.and.screwdriver") : "sparkles"
  }

  var body: some View {
    let isRunning = items.contains(where: { $0.status == "inProgress" })
    VStack(alignment: .leading, spacing: 6) {
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.snappy(duration: 0.22, extraBounce: 0)) { expanded.toggle() }
      } label: {
        HStack(spacing: 6) {
          if isRunning {
            ProgressView().controlSize(.mini).tint(.indigo)
          } else {
            Image(systemName: leadIcon)
              .font(.system(size: 11, weight: .medium))
              .foregroundStyle(.secondary)
          }
          Text(summaryTitle)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
          Image(systemName: "chevron.right")
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(.secondary.opacity(0.7))
            .rotationEffect(.degrees(expanded ? 90 : 0))
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 30)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("tools.summary")

      if expanded {
        VStack(alignment: .leading, spacing: 2) {
          ForEach(items) { item in
            ActivityRow(item: item).equatable()
          }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .background(
          Color(uiColor: .secondarySystemBackground).opacity(0.65),
          in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(Color.primary.opacity(0.05), lineWidth: 0.5)
        )
        .padding(.leading, 8)
        .transition(.opacity.combined(with: .move(edge: .top)))
      }
    }
  }
}
