import PhotosUI
import SwiftUI

// MARK: - Flat Transcript Row Model (Row-Level Virtualization & Equatable Isolation)

enum TranscriptRowKind: Equatable {
  case timestamp(startedAt: Int)
  case loadOlderItems(turnId: String, loading: Bool)
  case reasoning(item: ChatItem, streaming: Bool)
  case imageStrip(items: [ChatItem])
  case toolGroup(items: [ChatItem])
  case changes(item: ChatItem)
  case compaction(item: ChatItem, isActive: Bool, isFailed: Bool)
  case activity(item: ChatItem)
  case userPhotos(itemId: String, refs: [ChatImageRef], alignTrailing: Bool)
  case message(item: ChatItem, streaming: Bool, canFork: Bool, canRevert: Bool)
  case planSteps(steps: [PlanStep], running: Bool)
  case activeStatus(turn: ChatTurn)
  case errorRescue(errorKind: String)
  case interrupted
  case optimisticSending(preview: SendingPreview)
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
    canForkBase: Bool,
    canRevertBase: Bool,
    sendingPreview: SendingPreview?,
    loadingTurnItems: Set<String> = []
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
    rows.reserveCapacity(turns.count * 4 + 2)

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

      var pendingOlderItemsBanner = (turn.hasMoreItems == true)
      if pendingOlderItemsBanner && items.first?.role != "user" {
        rows.append(
          TranscriptRow(
            id: "more|\(turn.id)", turnId: turn.id, isTurnJumpTarget: false,
            kind: .loadOlderItems(turnId: turn.id, loading: loadingTurnItems.contains(turn.id))))
        pendingOlderItemsBanner = false
      }

      var idx = 0
      while idx < items.count {
        let item = items[idx]
        let isLeadingUser = (idx == 0 && item.role == "user")

        if item.role == "reasoning" {
          if !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let isStreaming = turn.status == "inProgress" && items.last?.id == item.id
            rows.append(
              TranscriptRow(
                id: "reason|\(turn.id)|\(item.id)", turnId: turn.id, isTurnJumpTarget: false,
                kind: .reasoning(item: item, streaming: isStreaming)))
          }
          idx += 1
          continue
        }

        let isSummarizableActivity =
          item.role == "activity"
          && !(canReadChanges && item.changes == true)
          && !item.activityFailed
          && (item.status != "inProgress" || tools != .hidden)

        if isSummarizableActivity && tools == .summary {
          let runAnchorID = item.id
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
          if !viewedImages.isEmpty {
            rows.append(
              TranscriptRow(
                id: "imgstrip|\(turn.id)|\(runAnchorID)", turnId: turn.id,
                isTurnJumpTarget: false,
                kind: .imageStrip(items: viewedImages)))
          }
          if !generatedImages.isEmpty {
            rows.append(
              TranscriptRow(
                id: "genstrip|\(turn.id)|\(runAnchorID)", turnId: turn.id, isTurnJumpTarget: false,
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
            let isAssistantLike = item.role == "assistant" || item.role == "plan"
            let canForkHere = canForkBase && turn.status == "completed" && isAssistantLike
            let canRevertHere = canRevertBase && turn.status == "completed"
            // An item update can arrive before the turn's terminal event.
            var message = item
            if turn.status == "inProgress" { message.unansweredQuestion = nil }
            rows.append(
              TranscriptRow(
                id: "msg|\(turn.id)|\(item.id)", turnId: turn.id, isTurnJumpTarget: false,
                kind: .message(
                  item: message, streaming: isStreaming, canFork: canForkHere, canRevert: canRevertHere
                )))
          }
          if isLeadingUser && pendingOlderItemsBanner {
            rows.append(
              TranscriptRow(
                id: "more|\(turn.id)", turnId: turn.id, isTurnJumpTarget: false,
                kind: .loadOlderItems(turnId: turn.id, loading: loadingTurnItems.contains(turn.id))))
            pendingOlderItemsBanner = false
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
      } else if let ek = turn.errorKind, !ek.isEmpty {
        rows.append(
          TranscriptRow(
            id: "err|\(turn.id)|\(ek)", turnId: turn.id, isTurnJumpTarget: false,
            kind: .errorRescue(errorKind: ek)))
      }

      // Pin the turn jump anchor directly on the turn's user prompt bubble (matching Multigravity),
      // falling back to trailing user photos, first non-timestamp row, or first row.
      if startIndex < rows.count {
        let slice = startIndex..<rows.count
        let targetIdx =
          slice.first(where: { idx in
            if case .message(let item, _, _, _) = rows[idx].kind { return item.role == "user" }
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

    if let preview = sendingPreview {
      rows.append(
        TranscriptRow(
          id: "optimistic|\(preview.id)",
          turnId: preview.turnId ?? "optimistic",
          isTurnJumpTarget: false,
          kind: .optimisticSending(preview: preview)
        )
      )
    }

    return rows
  }
}

// MARK: - Clamped Nav Bar Principal Layout & Centered Title Alignment (MGY Parity)

private struct ClampedPrincipalLayout: Layout {
  let maxWidth: CGFloat

  private func clampedCap(for proposal: ProposedViewSize) -> CGFloat {
    let hardMax = (maxWidth.isFinite && maxWidth > 0) ? maxWidth : 230
    if let proposed = proposal.width, proposed.isFinite {
      return max(0, min(proposed, hardMax))
    }
    return hardMax
  }

  func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) -> CGSize {
    let cap = clampedCap(for: proposal)
    guard let child = subviews.first else {
      return CGSize(width: cap, height: proposal.height ?? 0)
    }
    let childSize = child.sizeThatFits(ProposedViewSize(width: cap, height: proposal.height))
    return CGSize(width: cap, height: childSize.height)
  }

  func placeSubviews(
    in bounds: CGRect,
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) {
    guard let child = subviews.first else { return }
    let hardMax = (maxWidth.isFinite && maxWidth > 0) ? maxWidth : 230
    let cap = max(0, min(bounds.width, hardMax))
    child.place(
      at: CGPoint(x: bounds.midX, y: bounds.midY),
      anchor: .center,
      proposal: ProposedViewSize(width: cap, height: bounds.height)
    )
  }
}

private struct CenterToolbarTitleIfAvailable: ViewModifier {
  func body(content: Content) -> some View {
    #if compiler(>=6.4.4)
      if #available(iOS 27.2, *) {
        content.toolbarTitleAlignment(.center)
      } else {
        content
      }
    #else
      content
    #endif
  }
}

// MARK: - ChatScreen

struct ChatScreen: View {
  @StateObject private var chat: Conversation
  @EnvironmentObject private var deck: ModelDeck
  @State private var scrollHUD = ModexScrollHUD()
  @State private var realtimeVoice = ModexRealtimeVoiceManager()
  let full: Bool
  let isArchived: Bool
  let isCurrent: () -> Bool
  let showSettings: () -> Void
  let openTask: (Snapshot.Chat) -> Void
  let openBranch: (Snapshot.Chat) -> Void
  let onMarkRead: () -> Void
  @State private var forkTurn: String?
  @State private var revertTurnID: String?
  @State private var showPhotos = false
  @State private var selected: [PhotosPickerItem] = []
  @State private var gallery: GalleryPresentation?
  @State private var selecting: ChatItem?
  @State private var pendingQuote: String?
  @State private var reading: ReadingTarget?
  @State private var previewAttachment: AttachmentPreviewTarget?
  @State private var overview = false
  @State private var patch: ChangeReference?
  @State private var showWorkspace = false
  @State private var showContext = false
  @State private var showTasks = false
  @State private var jump = false
  @State private var chooseModel = false
  @State private var showSkills = false
  @State private var containerWidth: CGFloat = 390
  @AppStorage("chat.showContext") private var showMeter = true
  @AppStorage("chat.tools") private var tools = ToolDisplay.summary
  @AppStorage("chat.timestamps") private var timestamps = true
  @AppStorage("ui.fontSizeScale") private var fontSizeScaleKey = "standard"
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
    let conversation = Conversation(device, item, isArchived: isArchived)
    conversation.onMarkRead = onMarkRead
    _chat = StateObject(wrappedValue: conversation)
    self.full = full
    self.isArchived = isArchived
  }

  private func openNewWorkspaceChat() {
    guard full, !isArchived else { return }
    let draftTitle =
      chat.chat.project.isEmpty ? String(localized: "独立会话") : String(localized: "新建会话")
    openTask(
      Snapshot.Chat(
        id: UUID().uuidString,
        title: draftTitle,
        project: chat.chat.project,
        active: false,
        localDraft: true
      )
    )
  }

  private func openDocumentOrImage(_ target: ReadingTarget) {
    if case .link(let ref) = target, ref.isImage {
      for turn in chat.turns.reversed() {
        for item in turn.items.reversed()
        where (item.role == "assistant" || item.role == "plan") && item.text.contains("](")
        {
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

  private var principalMaxWidth: CGFloat {
    let base = containerWidth > 0 ? containerWidth : 390
    let hasBadge = !isArchived && !overview && chat.activeTaskCount > 0
    let reserved: CGFloat = hasBadge ? 168 : 140
    return max(160, min(base - reserved, 440))
  }

  private var titledTranscript: some View {
    ChatTranscriptScrollView(
      chat: chat,
      transcript: chat.transcript,
      scrollHUD: scrollHUD,
      cursor: chat.cursor,
      paging: chat.paging,
      loadingTurnItems: chat.loadingTurnItems,
      hasError: chat.error != nil,
      isArchived: isArchived,
      archivedLoaded: chat.archivedLoaded,
      reviews: chat.reviews,
      sendingPreview: chat.sendingPreview,
      canReadWorkspace: chat.canReadWorkspace,
      canReadDocuments: chat.canReadDocuments,
      canReadChanges: chat.canReadChanges,
      canFork: chat.canFork,
      canCompact: chat.canCompact,
      streaming: chat.streaming,
      busy: chat.busy,
      full: full,
      tools: tools,
      timestamps: timestamps,
      fontSizeScaleKey: fontSizeScaleKey,
      expanded: expanded,
      target: target,
      jump: jump,
      setTarget: { target = $0 },
      setJump: { jump = $0 },
      selectText: { selecting = $0 },
      openGallery: { gallery = $0 },
      read: { openDocumentOrImage($0) },
      openAttachment: { previewAttachment = $0 },
      fork: { forkTurn = $0 },
      revert: { revertTurnID = $0 },
      viewChanges: { patch = $0 },
      openContext: { showContext = true },
      openNewSession: { openNewWorkspaceChat() }
    )
    .equatable()
    .environment(\.modexImageReloadEpoch, chat.imageReloadEpoch)
    .navigationBarTitleDisplayMode(.inline)
    .modifier(CenterToolbarTitleIfAvailable())
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          Button("对话导航", systemImage: "list.bullet") {
            overview = false
            jump = true
          }
          if full && !isArchived {
            Button("在此工作区新开会话", systemImage: "plus.bubble") {
              overview = false
              openNewWorkspaceChat()
            }
          }
          Button("设置", systemImage: "gearshape") {
            overview = false
            showSettings()
          }.accessibilityIdentifier("chat.settings")
          Button("复制会话 ID", systemImage: "doc.on.doc") {
            UIPasteboard.general.string = chat.chat.id
            CopiedHUD.show(String(localized: "已复制会话 ID"))
          }
          if full && !isArchived {
            Button("打开插件与任务中心", systemImage: "puzzlepiece.extension") {
              overview = false
              showSkills = true
            }
          }
        } label: {
          ChatTrailingOverviewLabel(
            isExpanded: overview,
            isLive: chat.live,
            activeTaskCount: isArchived ? 0 : chat.activeTaskCount
          )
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
        ClampedPrincipalLayout(maxWidth: principalMaxWidth) {
          ChatToolbarPrincipal(
            chat: chat,
            transcript: chat.transcript,
            scrollHUD: scrollHUD,
            isArchived: isArchived,
            showMeter: showMeter,
            onOpenJump: { jump = true },
            onOpenContext: { showContext = true }
          )
        }
      }
    }
  }

  private var archivedReadOnlyBar: some View {
    HStack(spacing: 8) {
      Image(systemName: "archivebox.fill")
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(.secondary)
      Text("已归档会话 · 只读预览")
        .font(.system(size: 13.5, weight: .medium))
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 12)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .stroke(Color.primary.opacity(0.08), lineWidth: 0.7)
    )
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
    .frame(maxWidth: 820)
    .frame(maxWidth: .infinity)
    .accessibilityIdentifier("chat.archivedBar")
  }

  @ViewBuilder
  private var forkOriginBanner: some View {
    if !expanded, let parentId = chat.forkParentId, !parentId.isEmpty {
      HStack(spacing: 6) {
        Image(systemName: "arrow.triangle.branch")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(.indigo)
        Text("分叉自原会话")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(.secondary)
        Spacer()
        Text(String(parentId.prefix(8)))
          .font(.system(size: 11, design: .monospaced))
          .foregroundStyle(.tertiary)
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 6)
      .background(Color.indigo.opacity(0.07))
      .overlay(alignment: .bottom) { Divider().opacity(0.35) }
    }
  }

  var body: some View {
    let dockedApprovals = isArchived ? [] : chat.reviews.filter { $0.kind != "questions" }
    VStack(spacing: 0) {
      forkOriginBanner
      titledTranscript
        .frame(height: expanded ? 0 : nil)
        .clipped()
        .accessibilityHidden(expanded)

      if isArchived {
        archivedReadOnlyBar
      } else {
        if !expanded && !dockedApprovals.isEmpty {
          VStack(spacing: 6) {
            ForEach(dockedApprovals) { prompt in
              ReviewCard(chat: chat, prompt: prompt, docked: true)
                .id(prompt.id + prompt.version)
            }
          }
          .padding(.horizontal, 12)
          .padding(.vertical, 5)
          .frame(maxWidth: 820)
          .frame(maxWidth: .infinity)
        }
        if !expanded, chat.reviews.contains(where: { $0.kind == "questions" }) {
          QuestionPanel(chat: chat)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        if !expanded {
          ModexRealtimeVoiceCard(
            voice: realtimeVoice,
            isAgentRunning: chat.live,
            onStopAgentTask: {
              let expected = chat.current
              Task { await chat.submit("interrupt", expected: expected) }
            }
          )
          .frame(maxWidth: 820)
          .frame(maxWidth: .infinity)
          .animation(.spring(response: 0.28, dampingFraction: 0.86), value: realtimeVoice.isInCall)
          .animation(.easeOut(duration: 0.2), value: realtimeVoice.callState)
        }
        ChatComposer(
          chat: chat, full: full, expanded: $expanded, follow: followBinding,
          realtimeVoice: realtimeVoice
        ) { action in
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
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
        .layoutPriority(1)
      }
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
      if w > 0 && abs(containerWidth - w) > 1 { containerWidth = w }
    }
    .modexComposerPopoverHost()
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
            },
            onNewSession: (full && !isArchived) ? { openNewWorkspaceChat() } : nil
          )
          .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .topTrailing)))
        }
      }
    }
    .modifier(ModelMenu(chat: chat))
    .task(id: chat.streaming) {
      if !isArchived && chat.streaming {
        await chat.indexEarlierTurns()
      }
    }
    .task(id: chat.detailsRevision) {
      if !isArchived && chat.streaming {
        await chat.refreshHubSummary()
      }
    }
    .toolbar(expanded ? .hidden : .visible, for: .navigationBar)
    .onChange(of: chat.requestedForkTurnID) { _, requested in
      guard let requested else { return }
      chat.requestedForkTurnID = nil
      forkTurn = requested
    }
    .confirmationDialog(
      "分叉新会话", isPresented: Binding(get: { forkTurn != nil }, set: { if !$0 { forkTurn = nil } }),
      titleVisibility: .visible, presenting: forkTurn
    ) { id in
      Button("在当前文件夹中分叉") { Task { await forkConversation(id) } }
      Button("取消", role: .cancel) {}
    } message: { _ in
      Text("将复制到选中轮次结束为止的对话，保留原会话。两个会话共用工作目录，文件不会回退。")
    }
    .confirmationDialog(
      "撤销到此轮？",
      isPresented: Binding(get: { revertTurnID != nil }, set: { if !$0 { revertTurnID = nil } }),
      titleVisibility: .visible, presenting: revertTurnID
    ) { turnId in
      Button("确认撤销到此轮", role: .destructive) {
        Task { await chat.revertTurn(turnId) }
      }
      Button("取消", role: .cancel) {}
    } message: { _ in
      Text("将回退该轮及之后的对话状态，此操作同步影响电脑端会话且无法恢复。")
    }
    .onDisappear {
      realtimeVoice.endCall()
      scrollHUD.gestureFreeze.setActive(false)
      scrollHUD.pinner?.stopChaseAnimation()
      chat.flushDraftNow()
      ModexSessionCache.shared.flushPendingWrites()
    }
    .onChange(of: chat.denied) { _, denied in
      if denied {
        realtimeVoice.endCall()
        jump = false
        chooseModel = false
        showContext = false
        showTasks = false
        showPhotos = false
        gallery = nil
        reading = nil
        previewAttachment = nil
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
      if isArchived {
        if phase == .active && !chat.archivedLoaded {
          await chat.loadArchivedHistory()
        }
      } else if phase == .active {
        await chat.subscribe(while: isCurrent)
      }
    }
    .task(id: chat.queueRevision) {
      if !isArchived { await chat.refreshQueue() }
    }
    .photosPicker(
      isPresented: $showPhotos, selection: $selected,
      maxSelectionCount: max(1, PhotoDraft.maxPhotos - chat.photos.count), matching: .images
    )
    .onChange(of: selected) { _, items in
      if !items.isEmpty {
        selected = []
        Task { await chat.addPhotos(items) }
      }
    }
    .fullScreenCover(item: $gallery) {
      FullScreenImageGallerySheet(presentation: $0, reloadEpoch: chat.imageReloadEpoch)
    }
    .sheet(item: $reading) { target in
      switch target {
      case .link(let ref): LinkedDocumentSheet(chat: chat, ref: ref)
      case .reply(let reply): WorkspaceFilePreviewSheet(chat: chat, reply: reply)
      case .image(let item, let turnId): MessageShareCard(chat: chat, item: item, turnId: turnId)
      }
    }
    .fullScreenCover(
      item: $selecting,
      onDismiss: {
        if let pendingQuote, !chat.denied, !isArchived { chat.addQuote(pendingQuote) }
        pendingQuote = nil
      }
    ) { item in
      let rich = (item.role == "assistant" || item.role == "plan") && item.text.utf8.count <= 64000
      let plain = rich ? MarkdownPlainText.convert(item.text) : item.text
      TextSelectionSheet(
        content: plain.isEmpty ? item.text : plain, markdownContent: rich ? item.text : nil,
        onQuote: (isArchived || chat.denied || chat.busy) ? nil : { pendingQuote = $0 })
    }
    .sheet(item: $patch) { ref in ChangesScreen(chat: chat, ref: ref) }
    .onChange(of: chat.canReadChanges) { _, enabled in if !enabled { patch = nil } }
    .sheet(isPresented: $showWorkspace) { WorkspaceSheet(chat: chat) }
    .sheet(isPresented: $showContext) {
      ContextSheet(
        chat: chat,
        onNewSession: (full && !isArchived) ? { openNewWorkspaceChat() } : nil
      )
    }
    .sheet(isPresented: $showTasks) { ThreadTasks(chat: chat) }
    .sheet(isPresented: $chooseModel) {
      ModelSelector(device: chat.device, model: $chat.model, effort: $chat.effort)
    }
    .modifier(
      ChatShareAndSkillsModifier(
        chat: chat,
        previewAttachment: $previewAttachment,
        showSkills: $showSkills,
        openTask: openTask,
        onConsumeShare: consumeSharedFiles
      ))
  }

  private func consumeSharedFiles() {
    guard !isArchived, !chat.denied else { return }
    let targetID = chat.chat.id
    if let sharedText = ShareInbox.shared.takeTextDelivery(for: targetID) {
      let existing = chat.draft.trimmingCharacters(in: .whitespacesAndNewlines)
      chat.draft = existing.isEmpty ? sharedText : (chat.draft + "\n\n" + sharedText)
    }
    let delivered = ShareInbox.shared.takeDelivery(for: targetID)
    guard !delivered.isEmpty else { return }
    let imageFiles = delivered.filter(\.isImage)
    var otherFiles = delivered.filter { !$0.isImage }
    let activeModel = deck.active(chat).model
    let allowsImgs = !full || deck.rows.first(where: { $0.id == activeModel })?.images != false
    if !imageFiles.isEmpty {
      let remaining = allowsImgs ? max(0, PhotoDraft.maxPhotos - chat.photos.count) : 0
      let asPhotos = Array(imageFiles.prefix(remaining))
      let overflow = Array(imageFiles.dropFirst(remaining))
      otherFiles.append(contentsOf: overflow)
      if !asPhotos.isEmpty {
        Task {
          let loaded: [UIImage] = await Task.detached(priority: .userInitiated) {
            asPhotos.compactMap { file -> UIImage? in
              defer {
                try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
              }
              guard let data = try? Data(contentsOf: file.url) else { return nil }
              return UIImage(data: data)
            }
          }.value
          if !loaded.isEmpty {
            await chat.addImages(loaded)
          }
        }
      }
    }
    if !otherFiles.isEmpty {
      let dirsToClean = otherFiles.map { $0.url.deletingLastPathComponent() }
      chat.addFiles(from: otherFiles.map(\.url)) { _ in
        Task.detached(priority: .utility) {
          for dir in dirsToClean {
            try? FileManager.default.removeItem(at: dir)
          }
        }
      }
    }
  }

  private func forkConversation(_ id: String) async {
    guard full, !isArchived, chat.canFork, chat.streaming, !chat.busy, !chat.denied,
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
          id: receipt.thread, title: String(localized: "分叉自「\(chat.liveTitle)」"),
          project: chat.chat.project,
          active: false, updated: nil, model: nil))
    } catch { chat.error = error.localizedDescription }
  }
}

private struct ChatShareAndSkillsModifier: ViewModifier {
  @ObservedObject var chat: Conversation
  @Binding var previewAttachment: AttachmentPreviewTarget?
  @Binding var showSkills: Bool
  let openTask: (Snapshot.Chat) -> Void
  let onConsumeShare: () -> Void

  func body(content: Content) -> some View {
    content
      .sheet(item: $previewAttachment) { target in
        AttachmentPreviewSheet(device: chat.device, target: target)
      }
      .onAppear {
        onConsumeShare()
      }
      .onChange(of: ShareInbox.shared.deliveryTick) { _, _ in
        onConsumeShare()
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
              let prefix = String(localized: "请先拟定本对话的定时任务，等我确认后再创建或启用。")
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
}

// MARK: - Isolated Toolbar & Vertical Jump Stepper Subviews

private struct ChatTrailingOverviewLabel: View {
  let isExpanded: Bool
  let isLive: Bool
  let activeTaskCount: Int
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    if !isExpanded && activeTaskCount > 0 {
      HStack(spacing: 4) {
        Circle()
          .fill(Color.green)
          .frame(width: 6.5, height: 6.5)
        Image(systemName: "terminal")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(.primary)
        Text("\(activeTaskCount)")
          .font(.system(size: 11.5, weight: .bold).monospacedDigit())
          .foregroundStyle(.primary)
          .lineLimit(1)
      }
      .padding(.horizontal, 8)
      .frame(height: 28)
      .background(
        Capsule().fill(Color.green.opacity(scheme == .light ? 0.14 : 0.16))
      )
      .overlay(
        Capsule().strokeBorder(Color.green.opacity(scheme == .light ? 0.40 : 0.36), lineWidth: 0.8)
      )
      .fixedSize()
    } else {
      HStack(spacing: 4) {
        if isLive && !isExpanded {
          Circle()
            .fill(Color.green)
            .frame(width: 6.5, height: 6.5)
        }
        Image(systemName: "sidebar.trailing")
          .font(.system(size: 16, weight: .medium))
          .foregroundStyle(.indigo)
      }
    }
  }
}

private struct ChatToolbarPrincipal: View {
  @ObservedObject var chat: Conversation
  let transcript: TranscriptState
  let scrollHUD: ModexScrollHUD
  let isArchived: Bool
  let showMeter: Bool
  let onOpenJump: () -> Void
  let onOpenContext: () -> Void

  var body: some View {
    let turnIDs = transcript.turnIDs
    let position = scrollHUD.positionTurnID(latestTurnID: turnIDs.last)
    VStack(spacing: 2) {
      Button(action: onOpenJump) {
        Text(chat.liveTitle).font(.system(size: 14.5, weight: .semibold)).lineLimit(1)
          .truncationMode(.tail)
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
        if isArchived {
          HStack(spacing: 3.5) {
            Image(systemName: "archivebox.fill").font(.system(size: 8.5))
            Text("已归档")
          }
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 7)
          .padding(.vertical, 1.5)
          .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        } else {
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
                    ? "不可用"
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
}

private struct ChatJumpStepperOverlay: View {
  let scrollHUD: ModexScrollHUD
  let orderedTurnIDs: [String]
  let compactBottomOnly: Bool
  let onJumpToTurn: (String, String) -> Void
  let onJumpToBottom: () -> Void

  var body: some View {
    if !scrollHUD.isNearBottom && !orderedTurnIDs.isEmpty {
      let currentID = scrollHUD.positionTurnID(latestTurnID: orderedTurnIDs.last)
      let currentIdx = currentID.flatMap { orderedTurnIDs.firstIndex(of: $0) } ?? (orderedTurnIDs.count - 1)
      let isAtTop = currentIdx <= 0
      let isAtLast = currentIdx >= orderedTurnIDs.count - 1
      let buttonSize: CGFloat = compactBottomOnly ? 38 : 40

      VStack(spacing: 7) {
        if !compactBottomOnly && !isAtTop, let firstID = orderedTurnIDs.first {
          stepperCircle(
            icon: "chevron.up.2", size: buttonSize, tint: .indigo,
            borderColor: Color.indigo.opacity(0.36), label: "回到顶部"
          ) {
            onJumpToTurn(firstID, String(localized: "第 1 轮"))
          }
        }

        if !compactBottomOnly && orderedTurnIDs.count >= 2 {
          stepperCircle(
            icon: "chevron.up", size: buttonSize,
            tint: isAtTop ? Color.secondary.opacity(0.45) : Color.primary.opacity(0.9),
            borderColor: Color.primary.opacity(0.15), label: "上一轮"
          ) {
            let prevIdx = max(0, currentIdx - 1)
            onJumpToTurn(orderedTurnIDs[prevIdx], String(localized: "第 \(prevIdx + 1) 轮"))
          }
          .disabled(isAtTop)

          if !isAtLast {
            stepperCircle(
              icon: "chevron.down", size: buttonSize,
              tint: Color.primary.opacity(0.9),
              borderColor: Color.primary.opacity(0.15), label: "下一轮"
            ) {
              let nextIdx = min(orderedTurnIDs.count - 1, currentIdx + 1)
              onJumpToTurn(orderedTurnIDs[nextIdx], String(localized: "第 \(nextIdx + 1) 轮"))
            }
          }
        }

        stepperCircle(
          icon: "chevron.down.2", size: buttonSize, tint: .indigo,
          borderColor: Color.indigo.opacity(0.36), label: "直达最新"
        ) {
          onJumpToBottom()
        }
      }
      .padding(14)
      .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottomTrailing)))
    }
  }

  private func stepperCircle(
    icon: String,
    size: CGFloat,
    tint: Color,
    borderColor: Color,
    label: LocalizedStringKey,
    action: @escaping () -> Void
  ) -> some View {
    Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      action()
    } label: {
      Image(systemName: icon)
        .font(.system(size: 13.5, weight: .bold))
        .foregroundStyle(tint)
        .frame(width: size, height: size)
        .background(.regularMaterial, in: Circle())
        .overlay(Circle().stroke(borderColor, lineWidth: 0.8))
        .shadow(color: .black.opacity(0.16), radius: 6, x: 0, y: 2.5)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
  }
}

// MARK: - Isolated Transcript Scroll Container (Zero PreferenceKeys, Flat LazyVStack Rows)

private struct ChatTranscriptScrollView: View, Equatable {
  let chat: Conversation
  let transcript: TranscriptState
  let scrollHUD: ModexScrollHUD
  let cursor: String
  let paging: Bool
  let loadingTurnItems: Set<String>
  let hasError: Bool
  let isArchived: Bool
  let archivedLoaded: Bool
  let reviews: [ReviewPrompt]
  let sendingPreview: SendingPreview?
  let canReadWorkspace: Bool
  let canReadDocuments: Bool
  let canReadChanges: Bool
  let canFork: Bool
  let canCompact: Bool
  let streaming: Bool
  let busy: Bool
  let full: Bool
  let tools: ToolDisplay
  let timestamps: Bool
  let fontSizeScaleKey: String
  let expanded: Bool
  let target: String?
  let jump: Bool
  let setTarget: (String?) -> Void
  let setJump: (Bool) -> Void
  let selectText: (ChatItem) -> Void
  let openGallery: (GalleryPresentation) -> Void
  let read: (ReadingTarget) -> Void
  let openAttachment: (AttachmentPreviewTarget) -> Void
  let fork: (String) -> Void
  let revert: (String) -> Void
  let viewChanges: (ChangeReference) -> Void
  let openContext: () -> Void
  let openNewSession: () -> Void

  @State private var highlightedRowID: String? = nil
  @State private var highlightClearTask: Task<Void, Never>? = nil
  @State private var keyboardVisible = false
  @State private var jumpHUDLabel: String? = nil
  @State private var jumpHUDTask: Task<Void, Never>? = nil

  private func jumpTargetRowID(for turnId: String, in rows: [TranscriptRow]) -> String? {
    rows.first(where: { $0.turnId == turnId && $0.isTurnJumpTarget })?.id
      ?? rows.first(where: { $0.turnId == turnId })?.id
  }

  private func flashJumpHUD(_ label: String) {
    jumpHUDTask?.cancel()
    withAnimation(.easeOut(duration: 0.16)) { jumpHUDLabel = label }
    jumpHUDTask = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(1150))
      guard !Task.isCancelled else { return }
      withAnimation(.easeOut(duration: 0.25)) { jumpHUDLabel = nil }
    }
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.chat === rhs.chat
      && lhs.cursor == rhs.cursor
      && lhs.paging == rhs.paging
      && lhs.loadingTurnItems == rhs.loadingTurnItems
      && lhs.hasError == rhs.hasError
      && lhs.isArchived == rhs.isArchived
      && lhs.archivedLoaded == rhs.archivedLoaded
      && lhs.reviews == rhs.reviews
      && lhs.sendingPreview == rhs.sendingPreview
      && lhs.canReadWorkspace == rhs.canReadWorkspace
      && lhs.canReadDocuments == rhs.canReadDocuments
      && lhs.canReadChanges == rhs.canReadChanges
      && lhs.canFork == rhs.canFork
      && lhs.canCompact == rhs.canCompact
      && lhs.streaming == rhs.streaming
      && lhs.busy == rhs.busy
      && lhs.full == rhs.full
      && lhs.tools == rhs.tools
      && lhs.timestamps == rhs.timestamps
      && lhs.fontSizeScaleKey == rhs.fontSizeScaleKey
      && lhs.expanded == rhs.expanded
      && lhs.target == rhs.target
      && lhs.jump == rhs.jump
  }

  @ViewBuilder
  private func historyHeader(firstRowID: String?, scroll: ScrollViewProxy) -> some View {
    if !cursor.isEmpty {
      Button {
        scrollHUD.enterUserBrowsing()
        Task {
          await chat.loadOlder()
          if let firstRowID { scroll.scrollTo(firstRowID, anchor: .top) }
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

    if transcript.turns.isEmpty && sendingPreview == nil && !hasError {
      if isArchived && archivedLoaded {
        ContentUnavailableView(
          "暂无消息记录",
          systemImage: "archivebox",
          description: Text("这个已归档会话中没有可展示的历史消息。")
        )
        .padding(.top, 40)
      } else {
        ProgressView().padding()
      }
    }
  }

  private func transcriptRows(_ rows: ArraySlice<TranscriptRow>) -> some View {
    ForEach(rows) { row in
      EquatableTranscriptRow(
        row: row,
        isHighlighted: highlightedRowID == row.id,
        device: chat.device,
        threadId: chat.chat.id,
        canReadWorkspace: canReadWorkspace,
        canReadDocuments: canReadDocuments,
        canCompact: canCompact,
        canStartNewSession: full && !isArchived,
        fontSizeScaleKey: fontSizeScaleKey,
        selectText: selectText,
        openGallery: openGallery,
        read: read,
        openAttachment: openAttachment,
        loadImages: { await chat.inlineImages($0) },
        loadOlderTurnItems: { tid in
          scrollHUD.enterUserBrowsing()
          Task { await chat.loadOlderItems(in: tid) }
        },
        loadItemOutput: { tid, iid in
          await chat.loadItemOutput(turnID: tid, itemID: iid)
        },
        fork: { fork(row.turnId) },
        revert: { revert(row.turnId) },
        viewChanges: viewChanges,
        openContext: openContext,
        openNewSession: openNewSession
      )
      .equatable()
      .background(ModexRowProbe(rowId: row.id, turnId: row.turnId, hud: scrollHUD))
      .id(row.id)
    }
  }

  var body: some View {
    let turns = transcript.turns
    let canForkBase = full && !isArchived && canFork && streaming && !busy
    let canRevertBase = full && !isArchived && streaming && !busy && !transcript.isLive
    let rows = TranscriptRowBuilder.build(
      turns: turns,
      reviews: reviews,
      steps: transcript.steps,
      tools: tools,
      timestamps: timestamps,
      canReadChanges: canReadChanges,
      canForkBase: canForkBase,
      canRevertBase: canRevertBase,
      sendingPreview: sendingPreview,
      loadingTurnItems: loadingTurnItems
    )
    let orderedTurnIDs = turns.map(\.id)
    let eagerStart = ModexTranscriptLayout.eagerStart(in: rows, turnID: \.turnId)

    GeometryReader { geo in
      let bubbleWidth = max(min(geo.size.width, 820) - 88, 200)
      ScrollViewReader { scroll in
        ScrollView {
          // Center readable 820pt column on iPad / wide screens
          VStack(spacing: 12) {
            historyHeader(firstRowID: rows.first?.id, scroll: scroll)
            if eagerStart > 0 {
              LazyVStack(spacing: 12) { transcriptRows(rows[..<eagerStart]) }
            }
            transcriptRows(rows[eagerStart...])
            Color.clear.frame(height: 2).id("bottom")
          }
          .padding(.horizontal, 16)
          .padding(.bottom, 12)
          .frame(maxWidth: 820)
          .frame(maxWidth: .infinity)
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
        .defaultScrollAnchor(eagerStart == 0 ? .bottom : nil)
        .scrollDismissesKeyboard(.interactively)
        .overlay(alignment: .top) {
          if let jumpHUDLabel {
            Text(jumpHUDLabel)
              .font(.system(size: 12, weight: .semibold).monospacedDigit())
              .foregroundStyle(.indigo)
              .padding(.horizontal, 12)
              .padding(.vertical, 5)
              .background(.regularMaterial, in: Capsule())
              .overlay(Capsule().stroke(Color.indigo.opacity(0.28), lineWidth: 0.8))
              .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
              .padding(.top, 10)
              .allowsHitTesting(false)
              .transition(.opacity.combined(with: .move(edge: .top)))
          }
        }
        .overlay(alignment: .bottomTrailing) {
          ChatJumpStepperOverlay(
            scrollHUD: scrollHUD,
            orderedTurnIDs: orderedTurnIDs,
            compactBottomOnly: keyboardVisible,
            onJumpToTurn: { turnId, label in
              flashJumpHUD(label)
              setTarget(turnId)
            },
            onJumpToBottom: {
              setTarget(nil)
              scrollHUD.enterFollowingBottom(rearmSettle: true)
              if scrollHUD.pinner != nil {
                scrollHUD.pinner?.snapToBottom(animated: true)
              } else {
                withAnimation { scroll.scrollTo("bottom", anchor: .bottom) }
              }
            }
          )
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) {
          _ in
          keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) {
          _ in
          keyboardVisible = false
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
          if let turnIdx = transcript.turns.firstIndex(where: { $0.id == id }) {
            let offset = chat.earlier?.count ?? 0
            flashJumpHUD(String(localized: "第 \(turnIdx + 1 + offset) 轮"))
          }
          await Task.yield()
          guard !Task.isCancelled else { return }

          let latestRows = TranscriptRowBuilder.build(
            turns: transcript.turns,
            reviews: reviews,
            steps: transcript.steps,
            tools: tools,
            timestamps: timestamps,
            canReadChanges: canReadChanges,
            canForkBase: full && !isArchived && canFork && streaming && !busy,
            canRevertBase: full && !isArchived && streaming && !busy && !transcript.isLive,
            sendingPreview: sendingPreview,
            loadingTurnItems: loadingTurnItems
          )
          guard let targetRowID = jumpTargetRowID(for: id, in: latestRows) else { return }

          scroll.scrollTo(targetRowID, anchor: .top)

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
          jumpHUDTask?.cancel()
          jumpHUDTask = nil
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
  let canCompact: Bool
  let canStartNewSession: Bool
  let fontSizeScaleKey: String
  let selectText: (ChatItem) -> Void
  let openGallery: (GalleryPresentation) -> Void
  let read: (ReadingTarget) -> Void
  let openAttachment: (AttachmentPreviewTarget) -> Void
  let loadImages: (ChatItem) async -> [String: UIImage]
  let loadOlderTurnItems: (String) -> Void
  let loadItemOutput: (String, String) async -> String?
  let fork: () -> Void
  let revert: () -> Void
  let viewChanges: (ChangeReference) -> Void
  let openContext: () -> Void
  let openNewSession: () -> Void

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.row == rhs.row
      && lhs.isHighlighted == rhs.isHighlighted
      && lhs.device.id == rhs.device.id
      && lhs.threadId == rhs.threadId
      && lhs.canReadWorkspace == rhs.canReadWorkspace
      && lhs.canReadDocuments == rhs.canReadDocuments
      && lhs.canCompact == rhs.canCompact
      && lhs.canStartNewSession == rhs.canStartNewSession
      && lhs.fontSizeScaleKey == rhs.fontSizeScaleKey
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

    case .loadOlderItems(let turnId, let loading):
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        loadOlderTurnItems(turnId)
      } label: {
        HStack(spacing: 6) {
          if loading {
            ProgressView().controlSize(.mini).tint(.indigo)
            Text("正在加载更早记录…")
          } else {
            Image(systemName: "clock.arrow.circlepath")
              .font(.system(size: 11, weight: .semibold))
            Text("展开更早的过程记录")
          }
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.indigo)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
        .overlay(Capsule().stroke(Color.indigo.opacity(0.22), lineWidth: 0.7))
      }
      .buttonStyle(.plain)
      .disabled(loading)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, 2)
      .accessibilityIdentifier("turn.loadOlderItems." + turnId)

    case .reasoning(let item, let streaming):
      ReasoningAccordionRow(item: item, streaming: streaming).equatable()

    case .imageStrip(let items):
      ImageViewStripView(
        items: items, device: device, threadId: threadId, openGallery: openGallery
      ).equatable()

    case .toolGroup(let items):
      ToolSummary(items: items, onLoadOutput: { itemID in
        await loadItemOutput(row.turnId, itemID)
      }).equatable()

    case .changes(let item):
      Button {
        viewChanges(ChangeReference(turn: row.turnId, item: item.id))
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "doc.text.fill").foregroundStyle(Color.indigo)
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
      ActivityRow(item: item, onLoadOutput: {
        await loadItemOutput(row.turnId, item.id)
      }).equatable()

    case .userPhotos(_, let refs, let alignTrailing):
      UserPhotoStripView(
        refs: refs, device: device, threadId: threadId, alignTrailing: alignTrailing,
        openGallery: openGallery
      ).equatable()

    case .message(let item, let streaming, let canFork, let canRevert):
      MessageBubble(
        device: device, threadId: threadId, turnId: row.turnId,
        item: item, read: read, openGallery: openGallery, openAttachment: openAttachment,
        loadImages: loadImages,
        canReadWorkspace: canReadWorkspace,
        canReadDocuments: canReadDocuments,
        fontSizeScaleKey: fontSizeScaleKey,
        selectText: { selectText(item) },
        fork: canFork ? fork : nil,
        hasFork: canFork,
        revert: canRevert ? revert : nil,
        hasRevert: canRevert,
        streaming: streaming
      ).equatable()

    case .planSteps(let steps, let running):
      StepPlanCardView(steps: steps, running: running)

    case .activeStatus(let turn):
      ActiveTurnStatusPill(turn: turn)

    case .errorRescue(let errorKind):
      TurnErrorRescueCard(
        errorKind: errorKind,
        canCompact: canCompact,
        canStartNewSession: canStartNewSession,
        onCompact: openContext,
        onNewSession: openNewSession
      )

    case .interrupted:
      Label("已中断", systemImage: "stop.circle").font(.caption).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)

    case .optimisticSending(let preview):
      OptimisticUserBubbleRow(preview: preview, fontSizeScaleKey: fontSizeScaleKey)
    }
  }
}

// MARK: - Thinking / Reasoning Accordion Row

private struct ReasoningAccordionRow: View, Equatable {
  let item: ChatItem
  let streaming: Bool
  @State private var expanded = false

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.item == rhs.item && lhs.streaming == rhs.streaming
  }

  private var cleanedText: String {
    item.text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var previewLine: String {
    cleanedText
      .components(separatedBy: .newlines)
      .reversed()
      .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })?
      .trimmingCharacters(in: .whitespaces) ?? ""
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.snappy(duration: 0.24, extraBounce: 0)) { expanded.toggle() }
      } label: {
        HStack(spacing: 6) {
          if streaming {
            ProgressView().controlSize(.mini).tint(.indigo)
          } else {
            Image(systemName: "brain.head.profile")
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(.indigo)
          }
          Text(streaming ? "正在思考…" : "已思考 · \(cleanedText.count) 字")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(streaming ? Color.indigo : Color.secondary)
          Image(systemName: "chevron.down")
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(.secondary.opacity(0.75))
            .rotationEffect(.degrees(expanded ? 180 : 0))
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5.5)
        .background(Color.indigo.opacity(streaming ? 0.11 : 0.07), in: Capsule())
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("reasoning.toggle")

      if streaming && !expanded && !previewLine.isEmpty {
        Text(verbatim: previewLine)
          .font(.system(size: 12.5))
          .foregroundStyle(.secondary)
          .lineLimit(2)
          .padding(.horizontal, 10)
          .padding(.vertical, 6)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(
            Color(uiColor: .secondarySystemBackground).opacity(0.65),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      }

      if expanded {
        ChatMarkdown(source: cleanedText, streaming: streaming)
          .foregroundStyle(.secondary)
          .padding(11)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(
            Color(uiColor: .secondarySystemBackground).opacity(0.72),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
          )
          .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
              .stroke(Color.indigo.opacity(0.16), lineWidth: 0.7)
          )
          .transition(.opacity.combined(with: .move(edge: .top)))
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

// MARK: - Context Overflow & Guided Turn Error Rescue Card

private struct TurnErrorRescueCard: View {
  let errorKind: String
  let canCompact: Bool
  let canStartNewSession: Bool
  let onCompact: () -> Void
  let onNewSession: () -> Void

  var body: some View {
    if errorKind == "context_overflow" {
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 8) {
          Image(systemName: "exclamationmark.triangle.fill")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.orange)
          Text("上下文窗口已满")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.primary)
          Spacer()
        }
        Text("本轮消息超出模型上下文上限。可先压缩历史上下文继续当前会话，或在同工作区开启全新会话。")
          .font(.system(size: 12.5))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)

        HStack(spacing: 8) {
          if canCompact {
            Button {
              UIImpactFeedbackGenerator(style: .medium).impactOccurred()
              onCompact()
            } label: {
              Label("一键压缩上下文", systemImage: "arrow.down.right.and.arrow.up.left")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(Color.orange, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
          }

          if canStartNewSession {
            Button {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              onNewSession()
            } label: {
              Label("开启新会话", systemImage: "plus.bubble")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.indigo)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(Color.indigo.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                  RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.indigo.opacity(0.28), lineWidth: 0.8)
                )
            }
            .buttonStyle(.plain)
          }
        }
      }
      .padding(13)
      .background(
        Color.orange.opacity(0.08),
        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .stroke(Color.orange.opacity(0.32), lineWidth: 0.9)
      )
      .accessibilityIdentifier("turn.overflowRescue")
    } else if ["rate_limit", "auth_required", "network"].contains(errorKind) {
      let info: (icon: String, title: String, detail: String, color: Color) = {
        switch errorKind {
        case "rate_limit":
          return (
            "speedometer", String(localized: "已触发请求速率限制"),
            String(localized: "请稍候片刻再重试，或切换其他可用模型。"), .orange
          )
        case "auth_required":
          return (
            "person.crop.circle.badge.exclamationmark", String(localized: "电脑端需要重新登录"),
            String(localized: "请在电脑端 Codex 客户端完成账号授权后再继续。"), .red
          )
        default:
          return (
            "wifi.exclamationmark", String(localized: "网络请求中断"),
            String(localized: "请检查电脑端网络连接与代理状态后重试。"), .orange
          )
        }
      }()
      HStack(alignment: .top, spacing: 9) {
        Image(systemName: info.icon)
          .font(.system(size: 14.5, weight: .semibold))
          .foregroundStyle(info.color)
          .padding(.top, 1)
        VStack(alignment: .leading, spacing: 3) {
          Text(info.title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(info.color)
          Text(info.detail)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 0)
      }
      .padding(12)
      .background(info.color.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .stroke(info.color.opacity(0.26), lineWidth: 0.8)
      )
    }
  }
}

// MARK: - Optimistic Sending User Bubble

private struct OptimisticUserBubbleRow: View {
  let preview: SendingPreview
  let fontSizeScaleKey: String
  @Environment(\.colorScheme) private var scheme
  @AppStorage("chat.bubbleStyle") private var bubbleStyle = UserBubbleStyle.indigo

  var body: some View {
    let palette = bubbleStyle.palette(for: scheme)
    let scale = ModexFontScale.multiplier(for: fontSizeScaleKey)
    let parsed = QuotedText.extractLeadingQuotes(from: preview.text)
    VStack(alignment: .trailing, spacing: 6) {
      if !preview.thumbnails.isEmpty {
        HStack {
          Spacer(minLength: 32)
          HStack(spacing: 6) {
            ForEach(Array(preview.thumbnails.enumerated()), id: \.offset) { _, img in
              Image(uiImage: img)
                .resizable()
                .scaledToFill()
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .opacity(0.85)
            }
          }
        }
      }

      if !preview.files.isEmpty {
        HStack {
          Spacer(minLength: 32)
          VStack(alignment: .trailing, spacing: 6) {
            ForEach(preview.files) { file in
              MessageFileCardView(file: file, onTap: nil)
                .opacity(0.88)
            }
          }
        }
      }

      if !preview.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        HStack {
          Spacer(minLength: 32)
          VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(parsed.quotes.enumerated()), id: \.offset) { _, q in
              UserBubbleQuotedTextCard(text: q, scale: scale, palette: palette)
            }
            if !parsed.body.isEmpty {
              Text(verbatim: parsed.body)
                .font(.system(size: 15.5 * scale))
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          .foregroundStyle(palette.foreground)
          .padding(.horizontal, 14)
          .padding(.vertical, 10)
          .background(palette.background.opacity(0.88), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
          .overlay {
            if let border = palette.borderColor {
              RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(border, lineWidth: 0.6)
            }
          }
        }
      }

      HStack(spacing: 5) {
        ProgressView().controlSize(.mini).tint(.indigo)
        Text(preview.confirming ? "同步确认中…" : "发送中…")
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(.secondary)
      }
      .padding(.trailing, 6)
    }
    .frame(maxWidth: .infinity, alignment: .trailing)
  }
}

// MARK: - MessageBubble (Plan Badge, Long-Prompt Collapse, Quote Cards, Font Scaling, Cached Images)

struct MessageBubble: View, Equatable {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.modexGestureFreeze) private var gestureFreeze
  @Environment(\.modexImageReloadEpoch) private var imageReloadEpoch
  @AppStorage("chat.bubbleStyle") private var bubbleStyle = UserBubbleStyle.indigo
  let device: Device
  let threadId: String
  let turnId: String
  let item: ChatItem
  let read: (ReadingTarget) -> Void
  let openGallery: (GalleryPresentation) -> Void
  let openAttachment: (AttachmentPreviewTarget) -> Void
  let loadImages: (ChatItem) async -> [String: UIImage]
  let canReadWorkspace: Bool
  let canReadDocuments: Bool
  let fontSizeScaleKey: String
  let selectText: () -> Void
  let fork: (() -> Void)?
  let hasFork: Bool
  let revert: (() -> Void)?
  let hasRevert: Bool
  let streaming: Bool

  @State private var images: [String: UIImage]
  @State private var loadingImages = false
  @State private var imageRetry = 0
  @State private var freezeToken = ModexGestureFreezeToken()
  @State private var isLongPromptExpanded = false

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.device.id == rhs.device.id
      && lhs.threadId == rhs.threadId
      && lhs.turnId == rhs.turnId
      && lhs.item == rhs.item
      && lhs.canReadWorkspace == rhs.canReadWorkspace
      && lhs.canReadDocuments == rhs.canReadDocuments
      && lhs.fontSizeScaleKey == rhs.fontSizeScaleKey
      && lhs.hasFork == rhs.hasFork
      && lhs.hasRevert == rhs.hasRevert
      && lhs.streaming == rhs.streaming
  }

  init(
    device: Device,
    threadId: String,
    turnId: String,
    item: ChatItem,
    read: @escaping (ReadingTarget) -> Void,
    openGallery: @escaping (GalleryPresentation) -> Void,
    openAttachment: @escaping (AttachmentPreviewTarget) -> Void,
    loadImages: @escaping (ChatItem) async -> [String: UIImage],
    canReadWorkspace: Bool,
    canReadDocuments: Bool,
    fontSizeScaleKey: String,
    selectText: @escaping () -> Void,
    fork: (() -> Void)?,
    hasFork: Bool,
    revert: (() -> Void)?,
    hasRevert: Bool,
    streaming: Bool
  ) {
    self.device = device
    self.threadId = threadId
    self.turnId = turnId
    self.item = item
    self.read = read
    self.openGallery = openGallery
    self.openAttachment = openAttachment
    self.loadImages = loadImages
    self.canReadWorkspace = canReadWorkspace
    self.canReadDocuments = canReadDocuments
    self.fontSizeScaleKey = fontSizeScaleKey
    self.selectText = selectText
    self.fork = fork
    self.hasFork = hasFork
    self.revert = revert
    self.hasRevert = hasRevert
    self.streaming = streaming

    var initial: [String: UIImage] = [:]
    let assistantLike = item.role == "assistant" || item.role == "plan"
    if canReadDocuments && !streaming && assistantLike && item.text.contains("](") {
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
  var isPlan: Bool { item.role == "plan" }
  var isAssistantLike: Bool { item.role == "assistant" || item.role == "plan" }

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

  private static func estimatedVisualLines(in text: String) -> Int {
    guard !text.isEmpty else { return 0 }
    return text.components(separatedBy: "\n").reduce(0) { acc, line in
      acc + max(1, Int(ceil(Double(line.count) / 22.0)))
    }
  }

  var body: some View {
    let palette = bubbleStyle.palette(for: scheme)
    let scale = ModexFontScale.multiplier(for: fontSizeScaleKey)
    let analysis: AnalyzedMessageLinks =
      (isAssistantLike && !streaming)
      ? DocumentLinkCache.shared.analyze(item.text)
      : .empty
    let showsImages = canReadDocuments && !streaming && !analysis.allImageRefs.isEmpty

    HStack(alignment: .bottom, spacing: 0) {
      if isUser { Spacer(minLength: 32) }
      Group {
        if isUser {
          userBubbleContent(palette: palette, scale: scale)
        } else {
          VStack(alignment: .leading, spacing: 10) {
            if isPlan {
              HStack(spacing: 5) {
                Image(systemName: "checklist")
                  .font(.system(size: 11, weight: .bold))
                Text("执行计划")
                  .font(.system(size: 11.5, weight: .semibold))
              }
              .foregroundStyle(.indigo)
              .padding(.horizontal, 9)
              .padding(.vertical, 3.5)
              .background(Color.indigo.opacity(0.12), in: Capsule())
              .accessibilityIdentifier("plan.badge")
            } else if item.role == "assistant", item.unansweredQuestion == true {
              HStack(spacing: 6) {
                Image(systemName: "questionmark.square").accessibilityHidden(true)
                Text("未回答 · 已结束")
              }
              .font(.system(size: 12, weight: .medium))
              .foregroundStyle(.secondary)
              .accessibilityElement(children: .combine)
              .accessibilityIdentifier("question.unanswered")
              Divider()
            }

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
            .task(id: showsImages ? "\(item.id)#\(item.text.utf8.count)#\(imageRetry)#\(imageReloadEpoch)" : "none") {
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
          .font(.system(size: 15.5 * scale))
          .lineSpacing(3 * scale)
          .foregroundStyle(item.role == "error" ? Color.orange : Color.primary)
          .padding(.horizontal, 14).padding(.vertical, 12)
          .background(
            Color(uiColor: .secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
          )
          .overlay {
            if isPlan {
              RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.indigo.opacity(0.28), lineWidth: 1.0)
            }
          }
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
            CopiedHUD.show(String(localized: "已复制 Markdown"))
          }
        }
        if isUser {
          Button("分享长图", systemImage: "photo.badge.plus") { read(.image(item, turnId: turnId)) }
          Button("导出 MD", systemImage: "doc.richtext") { read(.reply(item)) }
        }
        if !streaming && isAssistantLike {
          Button("查看与分享文档", systemImage: "doc.richtext") { read(.reply(item)) }
          Button("分享长图", systemImage: "photo.badge.plus") { read(.image(item, turnId: turnId)) }
        }
        if let fork { Button("分叉会话", systemImage: "arrow.triangle.branch", action: fork) }
        if let revert {
          Button("撤销到此轮", systemImage: "arrow.uturn.backward", role: .destructive, action: revert)
        }
      }
      if !isUser { Spacer(minLength: 28) }
    }
  }

  @ViewBuilder
  private func userBubbleContent(palette: UserBubblePalette, scale: CGFloat) -> some View {
    let block = AttachmentRules.parseBlock(item.text)
    let parsed = QuotedText.extractLeadingQuotes(from: block.body)
    let hasTextBubble = !parsed.quotes.isEmpty || !parsed.body.isEmpty
    let rawLines = parsed.body.isEmpty ? 0 : parsed.body.components(separatedBy: "\n").count
    let visualLines = Self.estimatedVisualLines(in: parsed.body)
    let isLongPrompt = visualLines > 8 && parsed.body.count > 160

    VStack(alignment: .trailing, spacing: 6) {
      if !block.files.isEmpty {
        ForEach(block.files) { file in
          MessageFileCardView(
            file: file,
            onTap: file.attachmentId.map { id in
              {
                openAttachment(
                  AttachmentPreviewTarget(
                    attachmentId: id,
                    name: file.name,
                    isZip: AttachmentRules.isZipName(file.name)
                  )
                )
              }
            }
          )
        }
      }

      if hasTextBubble {
        if isLongPrompt {
          VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
              ForEach(Array(parsed.quotes.enumerated()), id: \.offset) { _, q in
                UserBubbleQuotedTextCard(text: q, scale: scale, palette: palette)
              }
              if !parsed.body.isEmpty {
                if isLongPromptExpanded {
                  Text(verbatim: parsed.body)
                    .font(.system(size: 15.5 * scale))
                    .foregroundStyle(palette.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                  ZStack(alignment: .bottom) {
                    Text(verbatim: parsed.body)
                      .font(.system(size: 15.5 * scale))
                      .foregroundStyle(palette.foreground)
                      .frame(maxWidth: .infinity, alignment: .topLeading)
                      .frame(maxHeight: 146 * scale, alignment: .top)
                      .clipped()

                    LinearGradient(
                      stops: [
                        .init(color: palette.background.opacity(0.0), location: 0.0),
                        .init(color: palette.background.opacity(0.75), location: 0.58),
                        .init(color: palette.background, location: 1.0),
                      ],
                      startPoint: .top,
                      endPoint: .bottom
                    )
                    .frame(height: 44 * scale)
                    .allowsHitTesting(false)
                  }
                }
              }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, isLongPromptExpanded ? 10 : 4)

            Rectangle()
              .fill(palette.foreground.opacity(palette.isLightSurface ? 0.14 : 0.22))
              .frame(height: 0.5)
              .padding(.horizontal, 14)

            Button {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              withAnimation(.snappy(duration: 0.24, extraBounce: 0)) {
                isLongPromptExpanded.toggle()
              }
            } label: {
              HStack(spacing: 6) {
                Text("\(max(rawLines, visualLines)) 行 · \(parsed.body.count) 字")
                  .font(.system(size: 11.5 * min(1.15, scale), weight: .medium).monospacedDigit())
                  .foregroundStyle(palette.foreground.opacity(0.74))
                  .lineLimit(1)
                Spacer(minLength: 8)
                HStack(spacing: 3.5) {
                  Text(isLongPromptExpanded ? "收起" : "展开全文")
                    .font(.system(size: 12 * min(1.15, scale), weight: .semibold))
                  Image(systemName: isLongPromptExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9.5, weight: .bold))
                }
                .foregroundStyle(palette.foreground)
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(
                  palette.foreground.opacity(palette.isLightSurface ? 0.10 : 0.18),
                  in: Capsule()
                )
              }
              .padding(.horizontal, 14)
              .padding(.vertical, 8.5)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isLongPromptExpanded ? "收起提示词" : "展开全文")
          }
          .background(palette.background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
          .overlay {
            if let border = palette.borderColor {
              RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(border, lineWidth: 0.6)
            }
          }
        } else {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(parsed.quotes.enumerated()), id: \.offset) { _, q in
              UserBubbleQuotedTextCard(text: q, scale: scale, palette: palette)
            }
            if !parsed.body.isEmpty {
              Text(verbatim: parsed.body)
                .font(.system(size: 15.5 * scale))
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          .foregroundStyle(palette.foreground)
          .padding(.horizontal, 14)
          .padding(.vertical, 10)
          .background(palette.background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
          .overlay {
            if let border = palette.borderColor {
              RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(border, lineWidth: 0.6)
            }
          }
        }
      }
    }
  }
}

// MARK: - Activity, Rich Expandable Tool Calls, Tool Summary & Active Status Pill

private struct ActiveTurnStatusPill: View {
  let turn: ChatTurn

  private func elapsedText(at now: Date) -> String? {
    guard turn.startedAt > 0 else { return nil }
    let secs = max(0, Int(now.timeIntervalSince1970) - turn.startedAt)
    guard secs >= 2 else { return nil }
    let h = secs / 3600
    let m = (secs % 3600) / 60
    let s = secs % 60
    if h > 0 { return String(localized: "\(h)时\(m)分") }
    if m > 0 { return String(localized: "\(m)分\(s)秒") }
    return String(localized: "\(s)秒")
  }

  private var phaseLabel: String {
    guard let last = turn.items.last else { return String(localized: "处理中") }
    if last.role == "compaction" { return String(localized: "正在压缩上下文") }
    if last.role == "reasoning" { return String(localized: "正在深度思考") }
    if last.role == "activity" && last.status == "inProgress" {
      switch last.text {
      case "运行命令": return String(localized: "正在运行命令")
      case "读取文件": return String(localized: "正在读取文件")
      case "浏览目录": return String(localized: "正在浏览目录")
      case "搜索代码": return String(localized: "正在搜索代码")
      case "查看图像": return String(localized: "正在查看图像")
      case "生成图像": return String(localized: "正在生成图像")
      case "搜索网页": return String(localized: "正在搜索网页")
      case "子代理任务": return String(localized: "子代理运行中")
      default: return String(localized: "运行中")
      }
    }
    return String(localized: "处理中")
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
  var activityFailed: Bool {
    ["failed", "declined", "denied", "error"].contains(status ?? "")
      || (toolExitCode != nil && toolExitCode != 0)
  }
  fileprivate var activitySymbol: String {
    if changes == true { return "doc.text" }
    if let kind = toolKind {
      switch kind {
      case "command", "commandExecution": return "terminal"
      case "webSearch", "web": return "globe"
      case "mcp", "mcpToolCall", "dynamicTool": return "puzzlepiece.extension"
      case "subAgent", "subagent", "collabAgentToolCall", "subAgentActivity": return "person.2"
      default: break
      }
    }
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
  fileprivate var localizedActivityTitle: String {
    switch text {
    case "运行命令": return String(localized: "运行命令")
    case "读取文件": return String(localized: "读取文件")
    case "浏览目录": return String(localized: "浏览目录")
    case "搜索代码": return String(localized: "搜索代码")
    case "查看图像": return String(localized: "查看图像")
    case "生成图像": return String(localized: "生成图像")
    case "搜索网页": return String(localized: "搜索网页")
    case "等待": return String(localized: "等待")
    case "子代理任务": return String(localized: "子代理任务")
    default: return text
    }
  }
}

private struct ActivityRow: View, Equatable {
  let item: ChatItem
  var onLoadOutput: (() async -> String?)? = nil
  @State private var outputExpanded = false
  @State private var loadingOutput = false
  @State private var loadedOutput: String? = nil

  static func == (lhs: Self, rhs: Self) -> Bool { lhs.item == rhs.item }

  private var subtitleText: String? {
    if let q = item.toolQuery?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
      return q
    }
    if let d = item.toolDetail?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty {
      return d
    }
    return nil
  }

  private var trimmedOutput: String {
    let raw = item.toolOutput ?? loadedOutput ?? ""
    return raw.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var hasExpandableOutput: Bool {
    !trimmedOutput.isEmpty || (item.outputDeferred == true && onLoadOutput != nil)
  }

  private var durationText: String? {
    guard let ms = item.toolDurationMs, ms >= 0 else { return nil }
    if ms < 1000 { return "\(ms)ms" }
    let secs = Double(ms) / 1000.0
    if secs < 60 { return String(format: "%.1fs", secs) }
    return "\(Int(secs / 60))m\(Int(secs) % 60)s"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      let rowHeader = HStack(alignment: .center, spacing: 7) {
        Image(systemName: item.activitySymbol)
          .font(.system(size: 11.5, weight: .medium))
          .foregroundStyle(item.activityFailed ? Color.orange : Color.secondary)
          .frame(width: 15)

        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            Text(verbatim: item.localizedActivityTitle)
              .font(.system(size: 12.5, weight: subtitleText != nil ? .medium : .regular))
              .foregroundStyle(item.activityFailed ? Color.primary : Color.secondary)
              .lineLimit(1)

            if let exitCode = item.toolExitCode {
              Text("exit \(exitCode)")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(exitCode == 0 ? Color.green : Color.orange)
                .padding(.horizontal, 5.5)
                .padding(.vertical, 1)
                .background(
                  (exitCode == 0 ? Color.green : Color.orange).opacity(0.12), in: Capsule()
                )
                .fixedSize()
            }

            if let dur = durationText {
              Text(dur)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.tertiary)
                .fixedSize()
            }
          }

          if let subtitle = subtitleText {
            Text(verbatim: subtitle)
              .font(.system(size: 11.5, design: .monospaced))
              .foregroundStyle(.secondary.opacity(0.9))
              .lineLimit(outputExpanded ? 4 : 1)
              .truncationMode(.middle)
          }
        }

        Spacer(minLength: 4)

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

        if hasExpandableOutput {
          Image(systemName: "chevron.down")
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(.secondary.opacity(0.75))
            .rotationEffect(.degrees(outputExpanded ? 180 : 0))
        }
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 4)
      .contentShape(Rectangle())

      if hasExpandableOutput {
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          let nextExpanded = !outputExpanded
          withAnimation(.snappy(duration: 0.22, extraBounce: 0)) { outputExpanded = nextExpanded }
          if nextExpanded && trimmedOutput.isEmpty && item.outputDeferred == true && !loadingOutput,
            let loader = onLoadOutput
          {
            loadingOutput = true
            Task {
              let fetched = await loader()
              loadingOutput = false
              if let fetched { loadedOutput = fetched }
            }
          }
        } label: {
          rowHeader
        }
        .buttonStyle(.plain)
      } else {
        rowHeader
      }

      if outputExpanded && hasExpandableOutput {
        VStack(alignment: .leading, spacing: 0) {
          HStack {
            Text("输出详情")
              .font(.system(size: 10.5, weight: .semibold))
              .foregroundStyle(.secondary)
            Spacer()
            if !trimmedOutput.isEmpty {
              Button {
                UIPasteboard.general.string = trimmedOutput
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                CopiedHUD.show(String(localized: "已复制输出"))
              } label: {
                Label("复制", systemImage: "doc.on.doc")
                  .font(.system(size: 10.5, weight: .medium))
                  .foregroundStyle(.secondary)
              }
              .buttonStyle(.plain)
            }
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 5)
          .background(Color(uiColor: .tertiarySystemBackground))

          Divider().opacity(0.35)

          if loadingOutput && trimmedOutput.isEmpty {
            HStack(spacing: 8) {
              ProgressView().controlSize(.mini).tint(.indigo)
              Text("正在加载输出…")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
          } else if trimmedOutput.isEmpty {
            Text("暂无输出内容")
              .font(.system(size: 11.5))
              .foregroundStyle(.secondary)
              .padding(10)
              .frame(maxWidth: .infinity, alignment: .leading)
          } else {
            ScrollView([.horizontal, .vertical], showsIndicators: true) {
              Text(verbatim: trimmedOutput)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.primary.opacity(0.88))
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 220)
          }
        }
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .stroke(Color.primary.opacity(0.08), lineWidth: 0.7)
        )
        .padding(.horizontal, 8)
        .transition(.opacity.combined(with: .move(edge: .top)))
      }
    }
  }
}

private struct ToolSummary: View, Equatable {
  let items: [ChatItem]
  var onLoadOutput: ((String) async -> String?)? = nil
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
    if cmd > 0 { parts.append(String(localized: "运行 \(cmd) 条命令")) }
    if read > 0 { parts.append(String(localized: "探索 \(read) 处文件")) }
    if search > 0 { parts.append(String(localized: "检索 \(search) 次")) }
    if image > 0 { parts.append(String(localized: "查看 \(image) 张图像")) }
    if web > 0 { parts.append(String(localized: "搜索网页 \(web) 次")) }
    if subagent > 0 { parts.append(String(localized: "子代理 \(subagent) 次")) }
    if other > 0 { parts.append(String(localized: "\(other) 项工具")) }
    let joined = parts.joined(separator: " · ")
    let active = items.contains(where: { $0.status == "inProgress" })
    return active ? String(localized: "正在\(joined)…") : String(localized: "已\(joined)")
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
            ActivityRow(item: item, onLoadOutput: onLoadOutput.map { loader in
              { await loader(item.id) }
            }).equatable()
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
