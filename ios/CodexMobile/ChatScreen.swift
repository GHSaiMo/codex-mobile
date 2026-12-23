import PhotosUI
import SwiftUI

struct ChatScreen: View {
  @StateObject private var chat: Conversation
  let full: Bool
  let openBranch: (Snapshot.Chat) -> Void
  @State private var forkTurn: String?
  @State private var showPhotos = false
  @State private var selected: [PhotosPickerItem] = []
  @State private var opened: ChatImageRef?
  @State private var patch: ChangeReference?
  @State private var showTasks = false
  @State private var jump = false
  @State private var chooseModel = false
  @State private var showSkills = false
  @State private var search = ""
  @State private var follow = true
  @State private var target: String?
  @FocusState private var writing: Bool
  @Environment(\.scenePhase) private var phase
  init(
    _ device: Device, _ item: Snapshot.Chat, full: Bool,
    openBranch: @escaping (Snapshot.Chat) -> Void
  ) {
    self.openBranch = openBranch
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
              preview: { opened = $0 },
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
      .onChange(of: chat.revision) { _, _ in
        if follow && !chat.paging { scroll.scrollTo("bottom", anchor: .bottom) }
      }
      .task(id: chat.turns.last?.id) {
        try? await Task.sleep(for: .milliseconds(140))
        if !Task.isCancelled && follow { scroll.scrollTo("bottom", anchor: .bottom) }
      }
      .onChange(of: target) { _, item in
        if let item {
          follow = item == "bottom"
          scroll.scrollTo(item, anchor: follow ? .bottom : .top)
          target = nil
        }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) { composer }
      .sheet(isPresented: $jump) { navigator }
    }
  }
  private var titledTranscript: some View {
    transcript.navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .principal) {
          Button {
            jump = true
          } label: {
            VStack(spacing: 2) {
              Text(chat.chat.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                .foregroundStyle(
                  .primary)
              HStack(spacing: 4) {
                Image(systemName: chat.streaming ? "circle.fill" : "circle.dashed").font(
                  .system(size: 7))
                Text(
                  chat.denied
                    ? "未授权"
                    : !chat.streaming
                      ? "连接中" : !chat.reviews.isEmpty ? "等待确认" : chat.live ? "运行中" : "已连接")
                if let percent = chat.usage { Text("· 上下文 \(percent)%") }
              }.font(.caption2.weight(.medium)).padding(.horizontal, 7).padding(.vertical, 1)
                .background(.green.opacity(0.1), in: Capsule()).foregroundStyle(
                  chat.streaming ? Color.green : .secondary)
            }
          }.buttonStyle(.plain)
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
    titledTranscript.confirmationDialog(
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
        showTasks = false
        showPhotos = false
        opened = nil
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
    .sheet(item: $patch) { ref in ChangesScreen(chat: chat, ref: ref) }
    .onChange(of: chat.canReadChanges) { _, enabled in if !enabled { patch = nil } }
    .sheet(isPresented: $showTasks) { ThreadTasks(chat: chat) }
    .sheet(isPresented: $chooseModel) {
      ModelSelector(device: chat.device, model: $chat.model, effort: $chat.effort)
    }
    .sheet(isPresented: $showSkills) {
      NavigationStack {
        LibraryScreen(device: chat.device, kind: "skills", thread: chat.chat) { r in
          if !chat.selectedSkills.contains(where: { $0.id == r.id })
            && chat.selectedSkills.count < 8
          {
            chat.selectedSkills.append(r)
          }
          showSkills = false
        }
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
  private var composer: some View {
    VStack(alignment: .leading, spacing: 9) {
      Divider()
      if let q = chat.queue, !q.items.isEmpty { QueueCard(chat: chat, queue: q) }
      if !chat.photos.isEmpty || chat.importing { PhotoStrip(chat: chat) }
      if let error = chat.error {
        Text(error).font(.footnote).foregroundStyle(.orange).padding(.horizontal)
      }
      if let mode = chat.proposedMode, !chat.live {
        HStack {
          Text(mode == "plan" ? "发送后，电脑和手机都将使用计划模式。" : "发送后，电脑和手机都将使用默认模式。")
          Spacer()
          Button("撤销") { chat.proposedMode = nil }.disabled(chat.busy)
        }.font(.footnote).foregroundStyle(Color.indigo).padding(.horizontal, 16)
      }
      if chat.live && !chat.draft.isEmpty && chat.queue != nil && chat.photos.isEmpty {
        HStack(spacing: 14) {
          Label("排队至下一轮", systemImage: "text.badge.plus")
          Label("追加到本轮", systemImage: "arrow.turn.up.right")
        }.font(.caption2).foregroundStyle(.secondary).frame(
          maxWidth: .infinity, alignment: .trailing
        ).padding(.horizontal, 18)
      }
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 9) {
          Menu {
            Button("从相册选择", systemImage: "photo.on.rectangle") { showPhotos = true }.disabled(
              chat.importing || chat.busy || chat.photos.count >= 3)
            Button("任务与记忆", systemImage: "list.bullet.clipboard") { showTasks = true }
            Button("对话导航", systemImage: "list.bullet") { jump = true }
            if full { Button("技能", systemImage: "wand.and.stars") { showSkills = true } }
            Button("粘贴", systemImage: "doc.on.clipboard") {
              chat.draft += UIPasteboard.general.string ?? ""
            }
          } label: {
            Image(systemName: "plus").frame(width: 34, height: 34).background(
              Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
          }
          .accessibilityLabel("更多操作")
          Button {
            chooseModel = true
          } label: {
            Text(chat.modelLabel)
              .font(.subheadline.weight(.medium)).foregroundStyle(Color.blue)
              .padding(.horizontal, 12).frame(height: 34).background(
                .blue.opacity(0.09), in: RoundedRectangle(cornerRadius: 10)
              )
              .overlay(RoundedRectangle(cornerRadius: 10).stroke(.blue.opacity(0.25)))
          }.disabled(!full || chat.live || chat.busy).accessibilityLabel("选择模型")
          if chat.canSwitchMode, ["plan", "default"].contains(chat.settings?.mode ?? "") {
            let plan = chat.effectiveMode == "plan"
            Button {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              chat.changeMode()
            } label: {
              Label(plan ? "计划" : "默认", systemImage: plan ? "checklist" : "bolt")
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 11).frame(height: 34)
                .foregroundStyle(plan ? Color.indigo : Color.primary)
                .background(
                  plan ? Color.indigo.opacity(0.11) : Color(uiColor: .secondarySystemBackground),
                  in: RoundedRectangle(cornerRadius: 10)
                )
                .overlay(
                  RoundedRectangle(cornerRadius: 10).stroke(
                    plan ? Color.indigo.opacity(0.25) : Color.clear))
            }.buttonStyle(.plain).disabled(chat.live || chat.busy || !chat.streaming)
              .accessibilityIdentifier("chat.mode").accessibilityHint("轻点切换。发送下一条消息时，同步更改电脑上的会话模式。")
          }
          if full {
            ForEach(chat.selectedSkills) { skill in
              Button {
                chat.selectedSkills.removeAll { $0.id == skill.id }
              } label: {
                Label(skill.name, systemImage: "xmark.circle.fill").font(.footnote.weight(.medium))
                  .padding(.horizontal, 10).frame(height: 34).background(
                    Color.indigo.opacity(0.1), in: Capsule())
              }.disabled(chat.busy).accessibilityLabel("移除技能 " + skill.name)
            }
            Button("技能") { showSkills = true }.font(.subheadline.weight(.medium)).foregroundStyle(
              .primary
            ).padding(.horizontal, 12).frame(height: 34).background(
              Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
          }
        }.padding(.horizontal, 16)
      }
      HStack(alignment: .bottom, spacing: 9) {
        TextField(chat.live ? "向本轮追加指令…" : "发送给 Agent 的指令…", text: $chat.draft, axis: .vertical)
          .lineLimit(1...7).focused($writing).autocorrectionDisabled().textInputAutocapitalization(
            .never
          )
          .padding(.horizontal, 17).padding(.vertical, 12).frame(minHeight: 46)
          .background(
            Color(uiColor: .secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 23, style: .continuous)
          )
          .accessibilityIdentifier("chat.composer")
        let expected = chat.current
        if chat.live && chat.queue != nil && chat.photos.isEmpty && !chat.importing
          && !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
          let draft = chat.draft
          Button {
            writing = false
            Task { await chat.changeQueue("enqueue", expected: expected, text: draft) }
          } label: {
            Image(systemName: "text.badge.plus").font(.title3).foregroundStyle(Color.indigo)
              .frame(width: 42, height: 46).background(
                Color(uiColor: .secondarySystemBackground), in: Capsule())
          }.disabled(!chat.streaming || chat.busy).accessibilityLabel("加入队列")
            .accessibilityHint("当前轮结束后自动发送").accessibilityIdentifier("chat.enqueue")
        }
        if !chat.live || !chat.draft.isEmpty || !chat.photos.isEmpty {
          let kind = chat.live ? "steer" : "start"
          let ready =
            chat.streaming && !chat.busy && !chat.importing
            && (!chat.photos.isEmpty
              || !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          Button {
            writing = false
            follow = true
            Task { await chat.submit(kind, expected: expected) }
          } label: {
            Image(systemName: chat.live ? "arrow.turn.up.right" : "arrow.up").font(.title3.bold())
              .foregroundStyle(ready ? Color.white : Color.secondary.opacity(0.45))
              .frame(width: 46, height: 46).background(
                ready ? Color.indigo : Color(uiColor: .secondarySystemBackground), in: Circle())
          }.disabled(!ready).accessibilityLabel(chat.live ? "追加到本轮" : "发送").accessibilityIdentifier(
            chat.live ? "chat.steer" : "chat.send")
        }
        if chat.live {
          Button {
            Task { await chat.submit("interrupt", expected: expected) }
          } label: {
            Image(systemName: "stop.fill").foregroundStyle(.red).frame(width: 46, height: 46)
              .background(Color(uiColor: .secondarySystemBackground), in: Circle())
          }.accessibilityLabel("停止").accessibilityIdentifier("chat.stop").disabled(
            !chat.streaming || chat.busy)
        }
      }.padding(.horizontal, 16)
    }.padding(.bottom, 6).background(.background)
  }
}
struct TurnBlock: View, Equatable {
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
              item: item, fork: canFork && item.role == "assistant" ? fork : nil,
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
      }.font(isUser ? .system(size: 15.5) : .body).textSelection(.enabled).lineSpacing(3)
        .foregroundStyle(
          isUser ? .white : item.role == "error" ? Color.orange : Color.primary
        )
        .padding(.horizontal, 14).padding(.vertical, isUser ? 10 : 12)
        .background(
          isUser ? Color.indigo : Color(uiColor: .secondarySystemBackground),
          in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .contextMenu {
          Button("复制", systemImage: "doc.on.doc") { UIPasteboard.general.string = item.text }
          if let fork { Button("分叉会话", systemImage: "arrow.triangle.branch", action: fork) }
        }
      if !isUser { Spacer(minLength: 28) }
    }
  }
}
