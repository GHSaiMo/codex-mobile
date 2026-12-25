import PhotosUI
import SwiftUI

struct ChatScreen: View {
  @StateObject private var chat: Conversation
  let full: Bool
  let isCurrent: () -> Bool
  let showSettings: () -> Void
  let openTask: (Snapshot.Chat) -> Void
  let openBranch: (Snapshot.Chat) -> Void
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
  @State private var visible: String?
  @State private var pinned: String?
  @State private var follow = true
  @State private var target: String?
  @State private var expanded = false
  @Environment(\.scenePhase) private var phase
  init(
    _ device: Device, _ item: Snapshot.Chat, full: Bool,
    isCurrent: @escaping () -> Bool,
    showSettings: @escaping () -> Void,
    openTask: @escaping (Snapshot.Chat) -> Void,
    openBranch: @escaping (Snapshot.Chat) -> Void
  ) {
    self.showSettings = showSettings
    self.isCurrent = isCurrent
    self.openBranch = openBranch
    self.openTask = openTask
    _chat = StateObject(wrappedValue: Conversation(device, item))
    self.full = full
  }
  private func openDocumentOrImage(_ target: ReadingTarget) {
    if case .link(let ref) = target, ref.isImage {
      for turn in chat.turns.reversed() {
        for item in turn.items.reversed() where item.role == "assistant" && item.text.contains("](") {
          let refs = DocumentReference.links(
            in: item.text, imagesOnly: true, includeImageLinks: true)
          if let idx = refs.firstIndex(where: { $0.path == ref.path }) {
            let captions = Dictionary(
              DocumentReference.imageBlocks(in: item.text).map { ($0.ref.path, $0.alt) },
              uniquingKeysWith: { first, _ in first }
            )
            let items = refs.map { r in
              let caption = captions[r.path] ?? ""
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
  private func transcriptTurn(_ original: ChatTurn) -> ChatTurn {
    guard original.status == "inProgress", !chat.reviews.isEmpty else { return original }
    let pending = Set(
      chat.reviews.filter { $0.turn == original.id && $0.kind == "questions" }
        .compactMap(\.sourceItem))
    guard !pending.isEmpty else { return original }
    var copy = original
    copy.items.removeAll { $0.role == "assistant" && pending.contains($0.id) }
    return copy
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
        if chat.paging {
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
      .disabled(chat.paging).accessibilityIdentifier("chat.earlier")
    }
    if chat.turns.isEmpty && chat.error == nil { ProgressView().padding() }
    ForEach(chat.turns) { turn in
      TurnBlock(
        device: chat.device, threadId: chat.chat.id,
        selectText: { selecting = $0 }, openGallery: { gallery = $0 },
        read: { openDocumentOrImage($0) }, loadImages: { await chat.inlineImages($0) },
        canReadWorkspace: chat.canReadWorkspace,
        canReadDocuments: chat.canReadDocuments,
        canFork: full && chat.canFork && chat.streaming && !chat.busy
          && turn.status == "completed", fork: { forkTurn = turn.id },
        viewChanges: { patch = $0 },
        tools: tools, canReadChanges: chat.canReadChanges, steps: chat.steps[turn.id] ?? [],
        turn: transcriptTurn(turn)
      ).equatable().background {
        GeometryReader { proxy in
          Color.clear.preference(
            key: TurnPositions.self, value: [turn.id: proxy.frame(in: .named("transcript")).minY])
        }
      }.id(turn.id)
    }
    ForEach(chat.reviews.filter { $0.kind != "questions" }) { prompt in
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
            Image(systemName: "chevron.down.2")
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(.indigo)
              .frame(width: 42, height: 42)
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
                if let u = chat.usage, showMeter || u.fraction >= 0.70 {
                  ContextMeter(usage: u)
                } else {
                  HStack(spacing: 4) {
                    if chat.live && chat.streaming && chat.reviews.isEmpty {
                      ProgressView()
                        .controlSize(.mini)
                        .tint(.green)
                    } else {
                      Image(systemName: chat.streaming ? "circle.fill" : "circle.dashed").font(
                        .system(size: 6.5))
                    }
                    Text(
                      chat.denied
                        ? "未授权"
                        : !chat.streaming
                          ? "连接中" : !chat.reviews.isEmpty ? "等待确认" : chat.live ? "运行中" : "已连接")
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
                chat.live || !chat.reviews.isEmpty
              {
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
      if !expanded, chat.reviews.contains(where: { $0.kind == "questions" }) {
        QuestionPanel(chat: chat)
      }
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
        gallery = nil
        reading = nil
        overview = false
        showWorkspace = false
        selecting = nil
        pendingQuote = nil
        showSkills = false
        MarkdownBlockCache.shared.clearAll()
        CodeSyntaxHighlighter.clearCache()
        ModexImageCache.shared.clearAll()
      }
    }
    .task(id: phase) { if phase == .active { await chat.subscribe(while: isCurrent) } }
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
struct TurnBlock: View, Equatable {
  let device: Device
  let threadId: String
  let selectText: (ChatItem) -> Void
  let openGallery: (GalleryPresentation) -> Void
  let read: (ReadingTarget) -> Void
  let loadImages: (ChatItem) async -> [String: UIImage]
  let canReadWorkspace: Bool
  let canReadDocuments: Bool
  let canFork: Bool
  let fork: () -> Void
  let viewChanges: (ChangeReference) -> Void
  let tools: ToolDisplay
  let canReadChanges: Bool
  let steps: [PlanStep]
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.canReadDocuments == rhs.canReadDocuments && lhs.canReadWorkspace == rhs.canReadWorkspace
      && lhs.canFork == rhs.canFork
      && lhs.turn == rhs.turn && lhs.canReadChanges == rhs.canReadChanges
      && lhs.steps == rhs.steps && lhs.tools == rhs.tools
  }
  let turn: ChatTurn
  @AppStorage("chat.timestamps") private var timestamps = true
  private struct Part: Identifiable {
    let first: ChatItem
    var calls: [ChatItem] = []
    var imageViews: [ChatItem] = []
    var isGroup: Bool { calls.count > 1 }
    var isImageStrip: Bool { !imageViews.isEmpty }
    var id: String { first.id }
  }
  private func isImageViewActivity(_ item: ChatItem) -> Bool {
    item.role == "activity"
      && (item.text == "查看图像" || item.text == "生成图像")
      && !(item.images ?? []).isEmpty
      && !item.activityFailed
  }
  private var parts: [Part] {
    var rows: [Part] = []
    var idx = 0
    while idx < turn.items.count {
      let item = turn.items[idx]
      let isSummarizableActivity =
        item.role == "activity"
        && !(canReadChanges && item.changes == true)
        && !item.activityFailed
        && (item.status != "inProgress" || tools != .hidden)

      if isSummarizableActivity && tools == .summary {
        var otherCalls: [ChatItem] = []
        var viewedImages: [ChatItem] = []
        var generatedImages: [ChatItem] = []
        while idx < turn.items.count {
          let cur = turn.items[idx]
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
          rows.append(Part(first: firstCall, calls: otherCalls))
        }
        if let firstViewed = viewedImages.first {
          rows.append(Part(first: firstViewed, imageViews: viewedImages))
        }
        if let firstGen = generatedImages.first {
          rows.append(Part(first: firstGen, imageViews: generatedImages))
        }
        continue
      }

      if isImageViewActivity(item) {
        if tools == .hidden {
          idx += 1
          continue
        }
        if rows.last?.isImageStrip == true, rows.last?.first.text == item.text {
          rows[rows.count - 1].imageViews.append(item)
        } else {
          rows.append(Part(first: item, imageViews: [item]))
        }
        idx += 1
        continue
      }
      if isSummarizableActivity && tools == .hidden {
        idx += 1
        continue
      }
      rows.append(Part(first: item))
      idx += 1
    }
    return rows
  }
  var body: some View {
    VStack(spacing: 13) {
      if turn.startedAt > 0 && timestamps {
        Text(Date(timeIntervalSince1970: Double(turn.startedAt)), style: .time).font(.caption2)
          .foregroundStyle(.secondary).padding(.vertical, 5).accessibilityIdentifier(
            "turn." + turn.id)
      }
      ForEach(parts) { part in
        let item = part.first
        if part.isImageStrip {
          ImageViewStripView(
            items: part.imageViews, device: device, threadId: threadId, openGallery: openGallery)
        } else if part.isGroup {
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
          let isActivelyCompacting = turn.status == "inProgress" && turn.items.last?.id == item.id
          HStack(spacing: 10) {
            Rectangle()
              .fill(Color.secondary.opacity(0.24))
              .frame(maxWidth: .infinity, maxHeight: 0.6)
            HStack(spacing: 5) {
              if isActivelyCompacting {
                ProgressView()
                  .controlSize(.mini)
                  .tint(.indigo)
              } else {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                  .font(.system(size: 10, weight: .semibold))
              }
              Text(
                isActivelyCompacting
                  ? "正在压缩上下文…"
                  : (turn.status == "failed" && turn.items.last?.id == item.id)
                    ? "上下文压缩未完成" : "上下文已压缩"
              )
              .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(isActivelyCompacting ? Color.indigo : Color.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
              (isActivelyCompacting ? Color.indigo.opacity(0.08) : Color(uiColor: .secondarySystemBackground)),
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
        } else if item.role == "activity" {
          ActivityRow(item: item)
        } else {
          if let refs = item.images, !refs.isEmpty {
            UserPhotoStripView(
              refs: refs, device: device, threadId: threadId, alignTrailing: item.role == "user",
              openGallery: openGallery)
          }
          if !item.text.isEmpty {
            MessageBubble(
              device: device, threadId: threadId, turnId: turn.id,
              item: item, read: read, openGallery: openGallery, loadImages: loadImages,
              canReadWorkspace: canReadWorkspace,
              canReadDocuments: canReadDocuments,
              selectText: { selectText(item) },
              fork: canFork && item.role == "assistant" ? fork : nil,
              streaming: turn.status == "inProgress" && turn.items.last?.id == item.id)
          }
        }
      }
      if !steps.isEmpty { StepPlanCardView(steps: steps, running: turn.status == "inProgress") }
      if turn.status == "inProgress" {
        ActiveTurnStatusPill(turn: turn)
      } else if turn.status == "interrupted" {
        Label("已中断", systemImage: "stop.circle").font(.caption).foregroundStyle(.secondary).frame(
          maxWidth: .infinity, alignment: .leading)
      }
    }
  }
}
struct MessageBubble: View {
  @Environment(\.colorScheme) private var scheme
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
  let streaming: Bool
  @State private var images: [String: UIImage] = [:]
  @State private var loadingImages = false
  @State private var imageRetry = 0
  var isUser: Bool { item.role == "user" }
  private var allImageRefs: [DocumentReference] {
    guard item.role == "assistant", item.text.contains("](") else { return [] }
    return DocumentReference.links(in: item.text, imagesOnly: true, includeImageLinks: true)
  }
  private var showsImages: Bool {
    canReadDocuments && !streaming && !allImageRefs.isEmpty
  }
  private var explicitInlineImagePaths: Set<String> {
    Set(DocumentReference.imageBlocks(in: item.text).map(\.ref.path))
  }
  private func openMessageImage(_ tapped: DocumentReference) {
    let captions = Dictionary(
      DocumentReference.imageBlocks(in: item.text).map { ($0.ref.path, $0.alt) },
      uniquingKeysWith: { first, _ in first }
    )
    let refs = allImageRefs.isEmpty ? [tapped] : allImageRefs
    let galleryItems = refs.map { ref in
      let caption = captions[ref.path] ?? ""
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
  private func seedCachedImages() {
    guard showsImages else { return }
    var seeded = images
    for ref in allImageRefs.prefix(16) {
      if seeded[ref.path] == nil {
        let src = GalleryImageSource.document(ref, turnId: turnId, itemId: item.id)
        if let hit = ModexImageLoader.cachedBestImage(device: device, threadId: threadId, source: src) {
          seeded[ref.path] = hit
        }
      }
    }
    if seeded.count != images.count { images = seeded }
  }
  var body: some View {
    let palette = bubbleStyle.palette(for: scheme)
    let inlinePaths = explicitInlineImagePaths
    let allLinks = item.role == "assistant" && !streaming ? DocumentReference.links(in: item.text) : []
    let linkedImages = allLinks.filter { $0.isImage && !inlinePaths.contains($0.path) }
    let nonImageDocs = allLinks.filter { !$0.isImage }
    HStack(alignment: .bottom, spacing: 0) {
      if isUser { Spacer(minLength: 32) }
      Group {
        if isUser {
          Text(verbatim: item.text)
        } else {
          VStack(alignment: .leading, spacing: 10) {
            ChatMarkdown(
              source: item.text, streaming: streaming,
              openDocument: { ref in
                if ref.isImage { openMessageImage(ref) } else { read(.link(ref)) }
              },
              openImage: { openMessageImage($0) },
              images: canReadDocuments ? images : [:],
              loadingImages: loadingImages,
              onRetryImages: showsImages ? { imageRetry += 1 } : nil
            )
            .onAppear { seedCachedImages() }
            .task(id: showsImages ? "\(item.text.hashValue)#\(imageRetry)" : "none") {
              guard showsImages else {
                if !images.isEmpty { images = [:] }
                loadingImages = false
                return
              }
              seedCachedImages()
              let allAlreadyCached = allImageRefs.prefix(16).allSatisfy { images[$0.path] != nil }
              if allAlreadyCached && imageRetry == 0 {
                loadingImages = false
                return
              }
              loadingImages = true
              let loaded = await loadImages(item)
              if !Task.isCancelled {
                images = loaded
                loadingImages = false
              }
            }
            if !linkedImages.isEmpty && canReadDocuments {
              InlineLinkedImagesRow(
                refs: linkedImages, images: images, loading: loadingImages,
                openImage: { openMessageImage($0) })
            }
            if !nonImageDocs.isEmpty {
              ForEach(nonImageDocs) { ref in
                ArtifactPreviewCard(
                  reference: ref,
                  canRead: ref.canPreview(documents: canReadDocuments, workspace: canReadWorkspace)
                ) { read(.link(ref)) }
              }
            }
          }
        }
      }.font(isUser ? .system(size: 15.5) : .body).lineSpacing(3)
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
private struct ActivityRow: View {
  let item: ChatItem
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
private struct ToolSummary: View {
  let items: [ChatItem]
  @State private var expanded = false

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
            ActivityRow(item: item)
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
