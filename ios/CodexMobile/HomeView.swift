import SwiftUI

// Multigravity's single-column conversation cards, floating search and quota strip.
struct HomeView: View {
  @Environment(\.scenePhase) private var scenePhase
  let device: Device
  let snapshot: Snapshot?
  let error: String?
  let open: (Snapshot.Chat) -> Void
  let refresh: () async -> Void
  @StateObject private var browser = ChatBrowser()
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
      .environment(\.defaultMinListRowHeight, 0)
      .scrollContentBackground(.hidden)
      .scrollDismissesKeyboard(.immediately)
      .onChange(of: grouping) { _, _ in collapsed = [] }
      .onChange(of: statusBar) { _, _ in filter = .all }
      .onChange(of: filter) { _, _ in collapsed = [] }
      .onAppear {
        branches = BranchHints.list(device)
        projectOrder = .load(device)
      }
      .onChange(of: projectOrder) { _, order in order.save(device) }
      .refreshable { await reload() }
      .safeAreaInset(edge: .bottom) {
        if snapshot?.accountChanged != true {
          HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索会话或工作区…", text: $search).focused($focused).submitLabel(.search)
              .autocorrectionDisabled()
            if !search.isEmpty {
              Button {
                search = ""
              } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
              }
            }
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
              Button("刷新", systemImage: "arrow.clockwise") { Task { await reload() } }
            } label: {
              Image(systemName: "line.3.horizontal.decrease.circle").font(.title3)
            }.accessibilityLabel("项目筛选").accessibilityIdentifier("home.filter")
          }.padding(.horizontal, 16).frame(height: 49).mgyGlassCapsule(interactive: false)
            .padding(.horizontal, 28).padding(.vertical, 6)
        }
      }
      .overlay(alignment: .bottomTrailing) {
        if visibleCount > 6 && !focused {
          Button {
            withAnimation { reader.scrollTo("end") }
          } label: {
            Image(systemName: "chevron.down.2").frame(width: 42, height: 42)
          }.mgyGlassCapsule().padding(.bottom, 66).padding(.trailing, 16).accessibilityLabel("跳到末尾")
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
    .alert("需要电脑端授权", isPresented: $accessHint) {
      Button("知道了", role: .cancel) {}
    } message: {
      Text("在 Modex 网关的「已配对设备」中，选择允许控制的对话，保存权限后下拉刷新。")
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
            HStack(spacing: 7) {
              Image(systemName: "terminal.fill").foregroundStyle(Color.indigo)
              Text((snapshot.cursor ?? "").isEmpty ? "\(count) 个对话运行中" : "最近有 \(count) 个对话运行中")
                .foregroundStyle(.primary)
              Spacer()
              Text("查看").foregroundStyle(Color.indigo)
              Image(systemName: "chevron.right").foregroundStyle(Color.indigo)
            }.font(.caption.weight(.medium)).padding(.horizontal, 13).frame(height: 32)
              .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
              .overlay(Capsule().stroke(Color.indigo.opacity(0.3)))
          }.buttonStyle(.plain).accessibilityIdentifier("home.running")
        }
        if statusBar && !snapshot.chats.isEmpty {
          ConversationFilterBar(
            chats: matches, selection: $filter, full: snapshot.full,
            more: partial && project == nil)
        }
        if let project {
          Button {
            self.project = nil
          } label: {
            Label(
              (project.isEmpty
                ? ungroupedName : snapshot.projects.first { $0.id == project }?.name ?? "项目")
                + " · 清除筛选",
              systemImage: "xmark.circle.fill"
            ).font(.footnote)
          }.frame(maxWidth: .infinity, alignment: .leading)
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
    return ConversationCard(
      item: chat, project: projectName(chat), locked: !snapshot.permits(chat),
      pinned: browser.isPinned(chat),
      branch: chat.fork == true || branches.contains(BranchHints.digest(chat.id)),
      showBranch: branchLabels, open: show,
      focusProject: projectTap && project != chat.project ? { project = chat.project } : nil
    )
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { show() }
    .accessibilityIdentifier("chat." + chat.id)
    .modifier(ChatRowManagement(id: chat.id, browser: browser, device: device, refresh: refresh))
    .swipeActions(edge: .leading, allowsFullSwipe: false) {
      Button(
        browser.isPinned(chat) ? "取消置顶" : "置顶",
        systemImage: browser.isPinned(chat) ? "pin.slash" : "pin"
      ) {
        browser.pinning = chat
      }.tint(.orange).accessibilityIdentifier("home.pin")
    }
    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
      if snapshot.full && !chat.active && !browser.busy {
        Button("归档", systemImage: "archivebox") {
          browser.organizing = chat
        }.tint(.indigo).accessibilityIdentifier("home.archiveChat")
      }
    }
    .contextMenu {
      Button(
        browser.isPinned(chat) ? "取消置顶" : "在此设备置顶",
        systemImage: browser.isPinned(chat) ? "pin.slash" : "pin"
      ) { browser.pin(chat) }
      if snapshot.full && !browser.busy {
        Button("重命名", systemImage: "pencil") {
          browser.name = chat.title
          browser.renaming = chat
        }
        if !chat.active {
          Button("归档", systemImage: "archivebox") {
            browser.organizing = chat
          }
        }
      }
      if snapshot.permits(chat) {
        Button("打开对话", systemImage: "bubble.left") { open(chat) }
      }
      if project != chat.project {
        Button("仅显示此项目", systemImage: "folder") { project = chat.project }
      }
      Button("复制会话 ID", systemImage: "doc.on.doc") {
        UIPasteboard.general.string = chat.id
        CopiedHUD.show("已复制会话 ID")
      }
      Button("复制标题", systemImage: "doc.on.doc") {
        UIPasteboard.general.string = chat.title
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
      HStack(spacing: 7) {
        Image(systemName: "bolt.fill").foregroundStyle(online ? Color.green : Color.orange)
        if let limit = quotas.current?.firstWindow, online {
          Text((quotas.current?.planLabel ?? "Codex") + " · " + limit.interval)
          if quotas.current?.spendLimited == true || quotas.current?.ordinaryAllowed == false {
            Spacer()
            Text("用量受限").foregroundStyle(.orange)
          } else if let reset = limit.reset, reset <= Date() {
            Spacer()
            Text("等待更新").foregroundStyle(.secondary)
          } else {
            ProgressView(value: Double(limit.remaining), total: 100).tint(limit.tint)
            Text("\(limit.remaining)%").foregroundStyle(limit.tint).monospacedDigit()
            if let reset = limit.reset {
              Text(reset, style: .relative).foregroundStyle(.secondary).lineLimit(1)
            }
          }
        } else {
          Text(device.displayName).lineLimit(1)
          Spacer()
          Text(
            snapshot?.accountChanged == true
              ? "授权已暂停" : online ? "已连接共享服务" : (error != nil ? "网关离线" : "等待共享桌面")
          ).foregroundStyle(.secondary)
        }
        Circle().fill(online ? Color.green : Color.orange).frame(width: 8, height: 8).padding(3)
          .background(.secondary.opacity(0.2), in: Circle())
      }.font(.caption.weight(.medium)).padding(.horizontal, 12).frame(height: 34).background(
        Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 13))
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
  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 8) {
        if item.unread == true {
          Circle().fill(.indigo).frame(width: 7, height: 7).accessibilityLabel("桌面未读")
        }
        if branch {
          Image(systemName: "arrow.triangle.branch").font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.indigo).accessibilityLabel("分叉会话")
        }
        if pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.orange) }
        Text(item.title).font(.body.weight(.semibold)).lineLimit(1).frame(
          maxWidth: .infinity, alignment: .leading)
        if let badge = item.badge {
          let tint = item.category.tint
          Label(
            badge,
            systemImage: item.category == .error
              ? "exclamationmark.circle"
              : item.category == .attention ? "hand.raised.fill" : "circle.dotted"
          )
          .font(.caption.weight(.semibold)).foregroundStyle(tint)
          .padding(.horizontal, 9).padding(.vertical, 3).background(
            tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 6))
        }
        if locked {
          Image(systemName: "lock").font(.caption).foregroundStyle(.secondary)
        }
      }
      HStack(spacing: 6) {
        let tag = HStack(spacing: 6) {
          Image(systemName: item.project.isEmpty ? "bubble.left.and.bubble.right" : "folder")
          Text(project).fontDesign(item.project.isEmpty ? .default : .monospaced).lineLimit(1)
        }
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
          Image(systemName: "arrow.triangle.branch").font(.caption2)
          Text(verbatim: ref).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
        }
        Spacer()
        if let model = item.model, !model.isEmpty { Text(model + " ·").lineLimit(1) }
        if let date = item.updated, date > 0 {
          Text(Date(timeIntervalSince1970: Double(date)), style: .relative).lineLimit(1)
        }
      }.foregroundStyle(.secondary).font(.footnote)
    }.padding(.horizontal, 15).padding(.vertical, 13).background(
      Color(uiColor: .secondarySystemBackground),
      in: RoundedRectangle(cornerRadius: 15, style: .continuous)
    )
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
