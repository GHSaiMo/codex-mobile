import SwiftUI

// Multigravity's single-column conversation cards, floating search and quota strip.
struct HomeView: View {
  @Environment(\.scenePhase) private var scenePhase
  let device: Device
  let snapshot: Snapshot?
  let error: String?
  let open: (Snapshot.Chat) -> Void
  let onBeginRename: (String, String) -> Void
  let onCommitRename: (String) -> Void
  let onRevertRename: (String, String) -> Void
  let refresh: () async -> Void
  @StateObject private var browser = ChatBrowser()
  @State private var chatToRename: Snapshot.Chat?
  @State private var renameText = ""
  @State private var showRenameAlert = false
  @State private var pendingRenamePresentTask: Task<Void, Never>?
  @State private var search = ""
  @State private var branches: Set<String> = []
  @State private var projectOrder = ProjectOrder()
  @State private var project: String?
  @State private var newMenu = false
  @State private var pendingProject: Snapshot.Project?
  private func start(_ target: Snapshot.Project) {
    guard snapshot?.full == true else {
      accessHint = true
      return
    }
    guard target.unavailable != true else {
      newMenu = true
      return
    }
    focused = false
    open(
      Snapshot.Chat(
        id: UUID().uuidString, title: target.name, project: target.id, active: false, updated: nil,
        model: nil, localDraft: true))
  }
  private func newConversation() {
    guard snapshot?.full == true else {
      accessHint = true
      return
    }
    focused = false
    if project == "" && snapshot?.projectsPartial != true {
      start(.independent)
    } else if let project,
      let p = snapshot?.projects.first(where: { $0.id == project })
    {
      start(p)
    } else {
      newMenu = true
    }
  }
  @AppStorage("home.groupBy") private var grouping = ConversationGrouping.none
  @AppStorage("home.statusBar") private var statusBar = false
  @AppStorage("home.projectTap") private var projectTap = false
  @AppStorage("home.branch") private var branchLabels = true
  @State private var filter = ConversationFilter.all
  @State private var collapsed = Set<String>()
  @State private var showArchive = false
  @State private var showRunning = false
  @State private var pendingTask: Snapshot.Chat?
  @State private var accessHint = false
  @StateObject private var quotas = QuotaStore()
  @State private var limits = false
  @FocusState private var focused: Bool
  private var nextPage: String? {
    guard snapshot?.full == true,
      let cursor = browser.cursor ?? (query.term.isEmpty ? snapshot?.cursor : nil), !cursor.isEmpty
    else { return nil }
    return cursor
  }
  private var loaded: [Snapshot.Chat] {
    let term = query.term
    var seen = Set<String>()
    var items = (snapshot?.chats ?? []).filter { chat in
      term.isEmpty || chat.title.localizedCaseInsensitiveContains(term)
        || projectName(chat).localizedCaseInsensitiveContains(term)
    }
    if snapshot?.full == true { items += browser.pages }
    return items.filter { seen.insert($0.id).inserted }
  }
  private var query: ChatQuery {
    .init(
      term: search.trimmingCharacters(in: .whitespacesAndNewlines), archived: false,
      full: snapshot?.full == true, partialProjects: snapshot?.projectsPartial == true)
  }
  private func reload() async {
    await refresh()
    await browser.begin(query, device)
  }
  private var ungroupedName: String {
    snapshot?.projectsPartial == true ? "未确认项目" : "独立会话"
  }
  private func projectName(_ c: Snapshot.Chat) -> String {
    c.project.isEmpty
      ? ungroupedName : snapshot?.projects.first { $0.id == c.project }?.name ?? "未归属项目"
  }
  private var newLabel: String {
    guard let project,
      let name = snapshot?.projects.first(where: { $0.id == project && $0.unavailable != true })?
        .name
    else { return "新建会话" }
    return "在 \(name) 新建会话"
  }
  var body: some View {
    let loaded = self.loaded
    let matches = loaded.filter { project == nil || project == $0.project }
    let filtered = statusBar && filter != .all ? matches.filter(filter.includes) : matches
    let items = filtered.filter { browser.isPinned($0) } + filtered.filter { !browser.isPinned($0) }
    let partial = nextPage != nil
    let mode =
      !query.term.isEmpty || (project != nil && grouping == .project)
      ? ConversationGrouping.none : grouping
    let sections = ConversationGroup.sections(items, by: mode, name: projectName)
    let groups = mode == .project ? projectOrder.sorted(sections, by: \.project) : sections
    let projects = projectOrder.sorted(snapshot?.projects ?? [], by: \.id)
    let rows = ConversationRow.display(items, groups: groups, collapsed: collapsed)
    let visibleCount = rows.count - groups.count
    let visibleProjects = groups.map(\.project)
    return ScrollViewReader { reader in
      List {
        listHeader(matches, groups, partial, reader)
          .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 6, trailing: 16))
          .listRowSeparator(.hidden).listRowBackground(Color.clear)
        if let snapshot, snapshot.accountChanged != true {
          ForEach(rows) { row in
            switch row {
            case .group(let group):
              ConversationGroupHeader(
                group: group, grouping: mode, collapsed: $collapsed, order: $projectOrder,
                visible: visibleProjects, currentFilter: $project,
                add: createInGroup(group, snapshot)
              )
              .listRowInsets(
                EdgeInsets(
                  top: group.id == groups.first?.id ? 4 : 10, leading: 16, bottom: 2, trailing: 16)
              )
              .listRowSeparator(.hidden).listRowBackground(Color.clear)
            case .chat(let chat):
              card(chat, snapshot)
                .listRowInsets(
                  EdgeInsets(
                    top: mode == .none ? 6 : 4, leading: 16, bottom: mode == .none ? 6 : 4,
                    trailing: 16)
                )
                .listRowSeparator(.hidden).listRowBackground(Color.clear)
            }
          }
          listFooter(snapshot, items.isEmpty, partial)
            .id("end")
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 10, trailing: 16))
            .listRowSeparator(.hidden).listRowBackground(Color.clear)
        }
      }
      .listStyle(.plain)
      .listRowSpacing(0)
      .listSectionSpacing(0)
      .environment(\.defaultMinListRowHeight, 0)
      .scrollContentBackground(.hidden)
      .scrollDismissesKeyboard(.immediately)
      .onAppear {
        _ = ModexSwipeActionAdjuster.activateOnce
      }
      .onChange(of: grouping) { _, _ in collapsed = [] }
      .onChange(of: statusBar) { _, _ in filter = .all }
      .onChange(of: filter) { _, _ in collapsed = [] }
      .onAppear {
        branches = BranchHints.list(device)
        projectOrder = .load(device)
        if let chats = snapshot?.chats, !chats.isEmpty {
          ModexSessionCache.shared.prewarmSessions(
            deviceID: device.id, threadIDs: Array(chats.prefix(6).map(\.id)))
        }
      }
      .onChange(of: snapshot?.chats.prefix(6).map(\.id) ?? []) { _, topIDs in
        if !topIDs.isEmpty {
          ModexSessionCache.shared.prewarmSessions(deviceID: device.id, threadIDs: topIDs)
        }
      }
      .onChange(of: projectOrder) { _, order in order.save(device) }
      .onReceive(NotificationCenter.default.publisher(for: .modexThreadMarkedRead)) { note in
        guard let threadId = note.object as? String else { return }
        for idx in browser.pages.indices where browser.pages[idx].id == threadId {
          browser.pages[idx].unread = false
        }
      }
      .onDisappear {
        pendingRenamePresentTask?.cancel()
        pendingRenamePresentTask = nil
      }
      .refreshable { await reload() }
      .safeAreaInset(edge: .bottom) {
        if snapshot?.accountChanged != true {
          let hasActiveFilter = project != nil || grouping != .none || (statusBar && filter != .all)
          GlassEffectContainerCompat(spacing: 10) {
            HStack(spacing: 10) {
              Menu {
                Picker("列表分组", selection: $grouping) {
                  ForEach(ConversationGrouping.allCases) { option in
                    Text(option.rawValue).tag(option)
                  }
                }.pickerStyle(.menu)
                Toggle("状态筛选", systemImage: "line.3.horizontal.decrease", isOn: $statusBar)
                if snapshot?.workspace == true {
                  Toggle("分支标签", systemImage: "arrow.triangle.branch", isOn: $branchLabels)
                }
                Divider()
                Button("全部对话", systemImage: project == nil ? "checkmark" : "tray.full") {
                  project = nil
                  filter = .all
                }
                if snapshot?.full == true {
                  Button(
                    ungroupedName,
                    systemImage: project == "" ? "checkmark" : "bubble.left.and.bubble.right"
                  ) { project = "" }
                  Button("已归档", systemImage: "archivebox") {
                    focused = false
                    showArchive = true
                  }.accessibilityIdentifier("home.archive")
                }
                ForEach(projects) { p in
                  let number = loaded.lazy.filter { $0.project == p.id }.count
                  let suffix = !partial ? "  \(number)" : (number == 0 ? "" : "  \(number)+")
                  Button(p.name + suffix, systemImage: project == p.id ? "checkmark" : "folder") {
                    project = p.id
                  }
                }
                Divider()
                Button("刷新", systemImage: "arrow.clockwise") { Task { await reload() } }
              } label: {
                ZStack(alignment: .topTrailing) {
                  Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(hasActiveFilter ? Color.indigo : Color.primary)
                  if hasActiveFilter {
                    Circle()
                      .fill(Color.indigo)
                      .frame(width: 7, height: 7)
                      .offset(x: 4, y: -3)
                  }
                }
                .frame(width: 48, height: 48)
                .mgyGlassCapsule(interactive: true)
              }
              .accessibilityLabel("项目筛选").accessibilityIdentifier("home.filter")

              HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                  .font(.system(size: 15, weight: .medium))
                  .foregroundStyle(.secondary)
                TextField("搜索会话或工作区…", text: $search)
                  .focused($focused)
                  .submitLabel(.search)
                  .autocorrectionDisabled()
                if !search.isEmpty {
                  Button {
                    search = ""
                  } label: {
                    Image(systemName: "xmark.circle.fill")
                      .foregroundStyle(.secondary)
                  }
                }
              }
              .padding(.horizontal, 15)
              .frame(height: 48)
              .frame(maxWidth: .infinity)
              .mgyGlassCapsule(interactive: false)
            }
          }
          .padding(.horizontal, 16)
          .padding(.vertical, 6)
        }
      }
      .overlay(alignment: .bottomTrailing) {
        if visibleCount > 6 && !focused {
          Button {
            withAnimation { reader.scrollTo("end") }
          } label: {
            Image(systemName: "chevron.down.2")
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(.indigo)
              .frame(width: 42, height: 42)
          }.mgyGlassCapsule().padding(.bottom, 68).padding(.trailing, 16).accessibilityLabel("跳到末尾")
        }
      }
    }
    .toolbar {
      if snapshot?.accountChanged != true {
        ToolbarItem(placement: .topBarTrailing) {
          Image(systemName: "plus").foregroundStyle(Color.indigo).frame(width: 36, height: 36)
            .overlay {
              ChipLongPressSlideGestureOverlay(
                minimumPressDuration: 0.44, anchorRectProvider: { .zero },
                onTap: newConversation,
                onLongPressBegan: { _ in
                  UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                  start(.independent)
                },
                onLongPressChanged: { _ in }, onLongPressEnded: {}, onLongPressCancelled: {})
            }
            .accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton)
            .accessibilityLabel(newLabel).accessibilityHint("长按直接发起独立会话")
            .accessibilityIdentifier("home.new").accessibilityAction { newConversation() }
            .accessibilityAction(named: "独立会话") { start(.independent) }
        }
      }
    }
    .sheet(
      isPresented: $newMenu,
      onDismiss: {
        if let pendingProject {
          self.pendingProject = nil
          start(pendingProject)
        }
      }
    ) {
      if let snapshot {
        NewConversationSheet(
          snapshot: snapshot, projects: projects,
          counts: Dictionary(grouping: query.term.isEmpty ? loaded : snapshot.chats, by: \.project)
            .mapValues(\.count),
          partial: query.term.isEmpty ? partial : !(snapshot.cursor ?? "").isEmpty
        ) { p in
          pendingProject = p
          newMenu = false
        }
        .modexPage()
      }
    }
    .task(id: query) { await browser.resume(query, device) }
    .sheet(item: $browser.movingProject) { target in
      MoveChatToProjectSheet(
        chat: target,
        projects: projects
      ) { targetProjectId in
        browser.movingProject = nil
        Task {
          await browser.organize(
            "moveProject", chat: target, project: targetProjectId, full: snapshot?.full == true,
            device: device, refresh: reload)
        }
      }
    }
    .sheet(isPresented: $showArchive) {
      if let snapshot, snapshot.full {
        ArchiveSheet(device: device, snapshot: snapshot, refresh: reload)
      }
    }
    .sheet(
      isPresented: $showRunning,
      onDismiss: {
        guard let task = pendingTask else { return }
        pendingTask = nil
        if snapshot?.permits(task) == true { open(task) } else { accessHint = true }
      }
    ) {
      NavigationStack {
        if snapshot?.full == true {
          LibraryScreen(device: device, kind: "tasks", openTask: selectTask)
        } else {
          // Limited pairings see only the same summary rows as the main list.
          List {
            ForEach(snapshot?.chats.filter(\.active) ?? []) { chat in
              Button {
                selectTask(chat)
              } label: {
                Label(
                  chat.title, systemImage: snapshot?.permits(chat) == true ? "bolt.fill" : "lock")
              }
            }
            if snapshot?.chats.contains(where: \.active) != true {
              Text("当前没有运行中的对话").foregroundStyle(.secondary)
            }
          }.navigationTitle("运行中的对话").navigationBarTitleDisplayMode(.inline)
        }
      }.modexPage()
    }
    .task(id: snapshot?.full == true && online ? scenePhase : nil) {
      guard snapshot?.full == true && online else {
        quotas.clear()
        return
      }
      guard scenePhase == .active else { return }
      while !Task.isCancelled {
        await quotas.refresh(device)
        do { try await Task.sleep(for: .seconds(quotas.loading ? 2 : 120)) } catch { break }
      }
    }
    .alert("重命名会话", isPresented: $showRenameAlert) {
      TextField("输入新标题", text: $renameText)
      Button("取消", role: .cancel) {
        chatToRename = nil
      }
      Button("保存") {
        guard let target = chatToRename else { return }
        let submitted = renameText
        chatToRename = nil
        Task {
          await browser.rename(
            chat: target,
            newTitle: submitted,
            full: snapshot?.full == true,
            device: device,
            onBegin: { updatedTitle in onBeginRename(target.id, updatedTitle) },
            onCommit: { onCommitRename(target.id) },
            onRevert: { originalTitle in onRevertRename(target.id, originalTitle) },
            refresh: refresh)
        }
      }
    }
    .alert("需要电脑端授权", isPresented: $accessHint) {
      Button("知道了", role: .cancel) {}
    } message: {
      Text("在 Modex 网关的「已配对设备」中，选择允许控制的对话，保存权限后下拉刷新。")
    }
    .alert(
      "操作失败",
      isPresented: Binding(
        get: { browser.error != nil },
        set: { if !$0 { browser.error = nil } }
      )
    ) {
      Button("知道了", role: .cancel) { browser.error = nil }
    } message: {
      Text(browser.error ?? "")
    }
    .sheet(isPresented: $limits) {
      QuotaSheet(
        device: device, snapshot: snapshot, online: online, store: quotas, reconnect: refresh)
    }
  }

  private func listHeader(
    _ matches: [Snapshot.Chat], _ groups: [ConversationGroup], _ partial: Bool,
    _ reader: ScrollViewProxy
  ) -> some View {
    VStack(spacing: 12) {
      status
      if snapshot?.accountChanged == true {
        ContentUnavailableView(
          "电脑已切换 Codex 账号", systemImage: "person.crop.circle.badge.exclamationmark",
          description: Text("对话访问已暂停。请在电脑切回原账号，或在 Modex 网关重新选择当前账号允许访问的对话。"))
      } else if let snapshot {
        if online && (snapshot.scope ?? "").isEmpty {
          Button {
            accessHint = true
          } label: {
            HStack(spacing: 8) {
              Image(systemName: "lock").foregroundStyle(.indigo)
              Text("仅概览 · 在电脑上授权后即可操作对话")
              Spacer()
              Image(systemName: "chevron.right").font(.caption2)
            }.font(.caption.weight(.medium)).padding(.horizontal, 12).frame(minHeight: 36)
              .background(.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
          }.buttonStyle(.plain)
        }
        if let error { Text(error).foregroundStyle(.orange).font(.footnote) }
        if let error = browser.error { Text(error).font(.footnote).foregroundStyle(.orange) }
        if snapshot.projectsPartial == true {
          Text("项目列表未完整载入。仍可打开已有对话，下拉刷新可重试。")
            .font(.footnote).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        let count = snapshot.chats.filter(\.active).count
        if count > 0 {
          Button {
            focused = false
            showRunning = true
          } label: {
            HStack(spacing: 8) {
              ProgressView()
                .controlSize(.mini)
                .tint(.green)
              Text((snapshot.cursor ?? "").isEmpty ? "\(count) 个对话运行中" : "最近有 \(count) 个对话运行中")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
              Spacer(minLength: 4)
              HStack(spacing: 3) {
                Text("查看")
                  .font(.system(size: 11.5, weight: .semibold))
                Image(systemName: "chevron.right")
                  .font(.system(size: 9.5, weight: .bold))
              }
              .foregroundStyle(Color.indigo)
              .fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
            .overlay(Capsule().stroke(Color.indigo.opacity(0.28), lineWidth: 0.8))
          }.buttonStyle(.plain).accessibilityIdentifier("home.running")
        }
        if statusBar && !snapshot.chats.isEmpty {
          ConversationFilterBar(
            chats: matches, selection: $filter, full: snapshot.full,
            more: partial && project == nil)
        }
        if let project {
          let activeProjectName =
            project.isEmpty
            ? ungroupedName : snapshot.projects.first { $0.id == project }?.name ?? "项目"
          HStack(spacing: 8) {
            Menu {
              Button("全部对话", systemImage: "tray.full") {
                self.project = nil
                self.filter = .all
              }
              Divider()
              if snapshot.full {
                Button(
                  ungroupedName,
                  systemImage: project.isEmpty ? "checkmark" : "bubble.left.and.bubble.right"
                ) { self.project = "" }
              }
              ForEach(projectOrder.sorted(snapshot.projects, by: \.id)) { p in
                Button(p.name, systemImage: project == p.id ? "checkmark" : "folder") {
                  self.project = p.id
                }
              }
            } label: {
              HStack(spacing: 6) {
                Image(systemName: project.isEmpty ? "bubble.left.fill" : "folder.fill")
                  .font(.system(size: 11.5, weight: .semibold))
                  .foregroundStyle(.indigo)
                Text(activeProjectName)
                  .font(
                    .system(
                      size: 12.5, weight: .semibold,
                      design: project.isEmpty ? .default : .monospaced)
                  )
                  .foregroundStyle(.primary)
                  .lineLimit(1)
                Image(systemName: "chevron.down")
                  .font(.system(size: 9.5, weight: .bold))
                  .foregroundStyle(.secondary)
              }
              .padding(.vertical, 2)
              .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .tint(.primary)
            Spacer(minLength: 4)
            Text(partial ? "\(matches.count)+ 个会话" : "\(matches.count) 个会话")
              .font(.system(size: 11.5, weight: .medium))
              .foregroundStyle(.secondary)
              .fixedSize()
            Button {
              self.project = nil
            } label: {
              Image(systemName: "xmark.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .padding(.leading, 2)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("退出项目筛选")
          }
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
          .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
          .overlay(Capsule().stroke(Color.indigo.opacity(0.28), lineWidth: 0.8))
        }

        if groups.count > 1 {
          groupTools(groups, reader: reader)
        }
      } else if let error {
        Text(error).foregroundStyle(.secondary).padding()
      } else {
        ProgressView().padding()
      }

    }.buttonStyle(.borderless)
  }

  private func listFooter(_ snapshot: Snapshot, _ empty: Bool, _ partial: Bool) -> some View {
    VStack(spacing: 10) {
      if browser.loading || browser.busy {
        ProgressView()
      } else if let cursor = nextPage {
        Button("加载更多对话") { Task { await browser.fetch(device, query, cursor: cursor) } }
          .padding(.vertical, 8).accessibilityIdentifier("home.next")
      }
      if empty && !browser.loading && browser.error == nil {
        if statusBar && filter != .all {
          Button("清除状态筛选") { filter = .all }
        }
        ContentUnavailableView(
          partial
            ? "已加载的对话中没有匹配项"
            : query.term.isEmpty && filter == .all && project == nil ? "暂无对话" : "没有匹配的对话",
          systemImage: "bubble.left.and.bubble.right",
          description: Text(partial ? "可继续加载，或更改筛选条件。" : "下拉刷新或更改筛选条件"))
      }

      if snapshot.full && project == nil && query.term.isEmpty && filter == .all {
        Button {
          focused = false
          showArchive = true
        } label: {
          HStack(spacing: 6) {
            Image(systemName: "archivebox")
            Text("已归档会话")
            Image(systemName: "chevron.right").font(.caption2)
          }.font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.secondary).frame(maxWidth: .infinity)
            .padding(.vertical, 10).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("home.archivedFooter")
      }
      Color.clear.frame(height: 1)
    }.frame(maxWidth: .infinity).buttonStyle(.borderless)
  }

  private func card(_ chat: Snapshot.Chat, _ snapshot: Snapshot) -> some View {
    let show = {
      if snapshot.permits(chat) { open(chat) } else { accessHint = true }
    }
    let isPinned = browser.isPinned(chat)
    let isUnread = chat.unread == true
    return ConversationCard(
      item: chat, project: projectName(chat), locked: !snapshot.permits(chat),
      pinned: isPinned,
      branch: chat.fork == true || branches.contains(BranchHints.digest(chat.id)),
      showBranch: branchLabels, open: show,
      focusProject: projectTap && project != chat.project ? { project = chat.project } : nil
    )
    .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 14, style: .continuous))
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { show() }
    .accessibilityIdentifier("chat." + chat.id)
    .modifier(ChatRowManagement(id: chat.id, browser: browser, device: device, refresh: reload))
    .swipeActions(edge: .leading, allowsFullSwipe: false) {
      Button {
        browser.presentConfirmation(.pin(chat, isPinned: isPinned), delay: 0.12)
      } label: {
        Image(uiImage: ChatSwipeBadge.pin(isPinned: isPinned))
      }
      .tint(.clear)
      .accessibilityLabel(isPinned ? "取消置顶" : "置顶")
      .accessibilityIdentifier("home.pin")
    }
    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
      if snapshot.full && !chat.active && !browser.busy {
        Button {
          browser.presentConfirmation(.delete(chat, isArchived: false), delay: 0.12)
        } label: {
          Image(uiImage: ChatSwipeBadge.trash)
        }
        .tint(.clear)
        .accessibilityLabel("删除")
        .accessibilityIdentifier("home.deleteChat")

        Button {
          browser.presentConfirmation(.archive(chat, isArchived: false), delay: 0.12)
        } label: {
          Image(uiImage: ChatSwipeBadge.archive(isArchived: false))
        }
        .tint(.clear)
        .accessibilityLabel("归档")
        .accessibilityIdentifier("home.archiveChat")
      }
    }
    .contextMenu {
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.snappy) { browser.pin(chat) }
      } label: {
        Label(isPinned ? "取消置顶" : "置顶", systemImage: isPinned ? "pin.slash" : "pin")
      }
      if snapshot.full && !browser.busy {
        Button {
          chatToRename = chat
          renameText = chat.title
          pendingRenamePresentTask?.cancel()
          pendingRenamePresentTask = Task {
            // Let the context menu dismiss cleanly before presenting UIAlertController.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, chatToRename?.id == chat.id else { return }
            showRenameAlert = true
          }
        } label: {
          Label("重命名", systemImage: "pencil")
        }
        if snapshot.projectsPartial != true {
          Button {
            browser.movingProject = chat
          } label: {
            Label("移至项目", systemImage: "folder.badge.gearshape")
          }
        }
        if !chat.active {
          Button {
            browser.presentConfirmation(.archive(chat, isArchived: false))
          } label: {
            Label("归档", systemImage: "archivebox")
          }
        }
        if isUnread || !chat.active {
          Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            let kind = isUnread ? "markRead" : "markUnread"
            Task {
              await browser.organize(
                kind, chat: chat, full: snapshot.full, device: device, refresh: reload)
            }
          } label: {
            Label(
              isUnread ? "标为已读" : "标为未读",
              systemImage: isUnread ? "envelope.open" : "envelope.badge"
            )
          }
        }
      }
      if project != chat.project {
        Button {
          project = chat.project
        } label: {
          Label("仅显示此项目", systemImage: "folder")
        }
      }
      Button {
        UIPasteboard.general.string = chat.id
        CopiedHUD.show("已复制会话 ID")
      } label: {
        Label("复制会话 ID", systemImage: "doc.on.doc")
      }
      Button {
        UIPasteboard.general.string = chat.title
        CopiedHUD.show("已复制标题")
      } label: {
        Label("复制标题", systemImage: "doc.on.doc")
      }
      if snapshot.full && !chat.active && !browser.busy {
        Button(role: .destructive) {
          browser.presentConfirmation(.delete(chat, isArchived: false))
        } label: {
          Label("删除", systemImage: "trash")
        }
      }
    }
  }
  private func createInGroup(_ group: ConversationGroup, _ snapshot: Snapshot) -> (() -> Void)? {
    guard snapshot.full, snapshot.projectsPartial != true else { return nil }
    let project =
      group.project.isEmpty
      ? Snapshot.Project.independent
      : snapshot.projects.first { $0.id == group.project && $0.unavailable != true }
    guard let project else { return nil }
    return {
      collapsed.remove(group.id)
      start(project)
    }
  }
  private func groupTools(_ groups: [ConversationGroup], reader: ScrollViewProxy) -> some View {
    let allClosed = groups.allSatisfy { collapsed.contains($0.id) }
    return HStack {
      Menu {
        ForEach(groups) { group in
          Button(group.title) {
            collapsed.remove(group.id)
            withAnimation { reader.scrollTo(group.id, anchor: .top) }
          }
        }
      } label: {
        Label("定位分组", systemImage: "list.bullet.indent")
      }
      Spacer()
      Button(
        allClosed ? "全部展开" : "全部收起",
        systemImage: allClosed ? "arrow.up.and.down" : "chevron.up.chevron.down"
      ) {
        withAnimation { collapsed = allClosed ? [] : Set(groups.map(\.id)) }
      }
    }.font(.footnote.weight(.medium)).tint(.indigo)
  }

  private func selectTask(_ item: Snapshot.Chat) {
    pendingTask = item
    showRunning = false
  }

  var online: Bool { snapshot?.connected == true && error == nil }
  var status: some View {
    Button {
      limits = true
    } label: {
      TimelineView(.periodic(from: .now, by: 60)) { context in
        HStack(spacing: 6) {
          let activeLimit = online ? quotas.current?.firstWindow : nil
          let boltColor: Color =
            if !online { Color.orange }
            else if quotas.current?.spendLimited == true || quotas.current?.ordinaryAllowed == false { Color.orange }
            else if let activeLimit { activeLimit.tint }
            else { Color.green }

          Image(systemName: "bolt.fill")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(boltColor)

          if let limit = activeLimit {
            Text((quotas.current?.planLabel ?? "Codex") + " · " + limit.interval)
              .font(.system(size: 12, weight: .medium))
              .foregroundStyle(.primary)
              .lineLimit(1)
              .layoutPriority(1)
            if quotas.current?.spendLimited == true || quotas.current?.ordinaryAllowed == false {
              Spacer(minLength: 4)
              Text("用量受限")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.orange)
            } else if let reset = limit.reset, reset <= context.date {
              Spacer(minLength: 4)
              Text("等待更新")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            } else {
              QuotaProgressBar(
                remainingPercent: limit.remaining,
                tint: limit.tint,
                pace: limit.pace(at: context.date),
                height: 6
              )
              Text("\(limit.remaining)%")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(limit.tint)
                .lineLimit(1)
                .layoutPriority(1)
              if let countdown = limit.compactResetText(at: context.date, includeClock: true) {
                Text(countdown)
                  .font(.system(size: 10))
                  .monospacedDigit()
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
                  .minimumScaleFactor(0.82)
                  .layoutPriority(0.8)
              }
            }
          } else {
            Text(device.displayName)
              .font(.system(size: 12, weight: .medium))
              .lineLimit(1)
            Spacer(minLength: 4)
            Text(
              snapshot?.accountChanged == true
                ? "授权已暂停" : online ? "已连接共享服务" : (error != nil ? "网关离线" : "等待共享桌面")
            )
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
          }

          Circle()
            .fill(online ? Color.green : Color.orange)
            .frame(width: 7, height: 7)
            .padding(3.5)
            .background((online ? Color.green : Color.orange).opacity(0.18), in: Circle())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color(uiColor: .secondarySystemGroupedBackground))
            .shadow(color: Color.black.opacity(0.04), radius: 3, x: 0, y: 1)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(Color.primary.opacity(0.06), lineWidth: 0.5)
        )
      }
    }.buttonStyle(.plain).accessibilityIdentifier(online ? "host.online" : "host.offline")
  }
}
struct ConversationCard: View {
  let item: Snapshot.Chat
  let project: String
  let locked: Bool
  let pinned: Bool
  let branch: Bool
  let showBranch: Bool
  let open: () -> Void
  let focusProject: (() -> Void)?
  @State private var tagFrame = CGRect.null
  private var formattedModel: String? {
    guard let raw = item.model?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty
    else { return nil }
    return ModelChoice.formatModelName(raw)
  }
  var body: some View {
    TimelineView(.periodic(from: .now, by: 60)) { context in
      VStack(alignment: .leading, spacing: 8) {
        HStack(alignment: .center, spacing: 6) {
          if pinned {
            Image(systemName: "pin.fill")
              .font(.system(size: 11, weight: .bold))
              .foregroundStyle(.orange)
          }
          if branch {
            Image(systemName: "arrow.triangle.branch")
              .font(.system(size: 12, weight: .bold))
              .foregroundStyle(.indigo)
              .accessibilityLabel("分叉会话")
          }
          Text(item.title)
            .font(.system(size: 15.5, weight: .semibold))
            .lineLimit(1)
            .truncationMode(.tail)
            .foregroundStyle(.primary)

          Spacer(minLength: 4)

          statusAccessory

          if locked {
            Image(systemName: "lock").font(.caption).foregroundStyle(.secondary)
          }
        }
        HStack(spacing: 6) {
          let tag = HStack(spacing: 4) {
            Image(systemName: item.project.isEmpty ? "bubble.left" : "folder")
              .font(.system(size: item.project.isEmpty ? 10.5 : 11))
              .frame(width: 15, height: 14)
            Text(project)
              .font(.system(size: 12, design: item.project.isEmpty ? .default : .monospaced))
              .lineLimit(1)
              .truncationMode(.tail)
          }
          .layoutPriority(2)
          if focusProject != nil {
            tag.onGeometryChange(for: CGRect.self) { proxy in
              proxy.frame(in: .named(item.id))
            } action: {
              tagFrame = $0
            }
          } else {
            tag
          }
          if showBranch, let ref = item.branch, !ref.isEmpty {
            HStack(spacing: 2.5) {
              Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 9, weight: .semibold))
              Text(verbatim: ref)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .layoutPriority(0.5)
          }
          Spacer(minLength: 6)
          HStack(spacing: 4) {
            if let model = formattedModel {
              Text(model)
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(0.6)
            }
            if let date = item.updated, date > 0 {
              if formattedModel != nil {
                Text("·").font(.system(size: 12))
              }
              Text(CompactRelativeTime.string(for: date, now: context.date))
                .font(.system(size: 12))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .layoutPriority(2)
            }
          }
        }
        .foregroundStyle(.secondary)
      }
      .padding(14)
      .background(Color(uiColor: .secondarySystemBackground))
      .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
      .coordinateSpace(name: item.id)
      .contentShape(Rectangle())
      .onTapGesture(coordinateSpace: .local) { location in
        // Nested gestures expand the small tag's hit target into the title.
        if let focusProject, !tagFrame.isNull,
          tagFrame.insetBy(dx: -4, dy: -2).contains(location)
        {
          focusProject()
        } else {
          open()
        }
      }
    }
  }

  /// Trailing status badge / unread halo dot strictly matching Multigravity's `standardConversationCard`.
  @ViewBuilder
  private var statusAccessory: some View {
    if item.category == .attention, let badge = item.badge {
      Text(badge)
        .font(.system(size: 11, weight: .bold))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(1)
        .foregroundStyle(.blue)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color.blue.opacity(0.15), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    } else if item.category == .error, let badge = item.badge {
      Text(badge)
        .font(.system(size: 11, weight: .bold))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(1)
        .foregroundStyle(.red)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color.red.opacity(0.15), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    } else if item.category == .running, let badge = item.badge {
      HStack(spacing: 4) {
        ProgressView()
          .controlSize(.mini)
          .tint(.green)
        Text(badge)
          .lineLimit(1)
      }
      .fixedSize(horizontal: true, vertical: false)
      .layoutPriority(1)
      .font(.system(size: 11, weight: .bold))
      .foregroundStyle(.green)
      .padding(.horizontal, 7)
      .padding(.vertical, 3)
      .background(Color.green.opacity(0.15), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    } else if item.unread == true {
      ZStack {
        Circle()
          .fill(Color.blue.opacity(0.15))
          .frame(width: 14, height: 14)
        Circle()
          .fill(Color.blue)
          .frame(width: 6, height: 6)
      }
      .frame(width: 16, height: 16)
      .fixedSize()
      .layoutPriority(1)
      .accessibilityLabel("桌面未读")
    }
  }
}
