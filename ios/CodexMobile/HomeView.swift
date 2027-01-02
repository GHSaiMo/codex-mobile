import SwiftUI
import UIKit

// Multigravity's single-column conversation cards, floating search, edge-jump control,
// offline/skeleton states, and quota strip.
struct HomeView: View {
  @Environment(\.scenePhase) private var scenePhase
  @Environment(ModexNavTitleCollapseState.self) private var navTitleCollapse
  let device: Device
  let snapshot: Snapshot?
  let error: String?
  var errorKind: LinkFailure? = nil
  let open: (Snapshot.Chat) -> Void
  let onBeginRename: (String, String) -> Void
  let onCommitRename: (String) -> Void
  let onRevertRename: (String, String) -> Void
  let refresh: () async -> Void
  var onExitDemo: (() -> Void)? = nil
  @StateObject private var browser = ChatBrowser()
  @State private var chatToRename: Snapshot.Chat?
  @State private var renameText = ""
  @State private var showRenameAlert = false
  @State private var pendingRenamePresentTask: Task<Void, Never>?
  @State private var projectToRename: (id: String, name: String)?
  @State private var renameProjectText = ""
  @State private var showRenameProjectAlert = false
  @State private var pendingProjectRenameTask: Task<Void, Never>?
  @State private var sectionFilter: String?
  @State private var showSectionManager = false
  @State private var showQuickCreateSectionAlert = false
  @State private var quickSectionName = ""
  @State private var pendingMoveToNewSectionChat: Snapshot.Chat?
  @State private var pendingQuickSectionTask: Task<Void, Never>?
  @State private var search = ""
  @State private var branches: Set<String> = []
  @State private var projectOrder = ProjectOrder()
  @State private var project: String?
  @State private var newMenu = false
  @State private var pendingProject: Snapshot.Project?
  @State private var retryingOffline = false
  @State private var expandedOverflow = Set<String>()
  @State private var highlightedGroupID: String?
  @State private var highlightGroupTask: Task<Void, Never>?
  @State private var recentlyOpenedID: String?
  @State private var highlightReturningID: String?
  @State private var returningHighlightTask: Task<Void, Never>?
  @State private var edgeJumpState = HomeEdgeJumpState()

  @AppStorage("home.groupBy") private var grouping = ConversationGrouping.none
  @AppStorage("home.statusBar") private var statusBar = false
  @AppStorage("home.projectTap") private var projectTap = false
  @AppStorage("home.branch") private var branchLabels = true
  @AppStorage("home.sortOrder") private var sortOrder = "updated"
  @AppStorage("home.paceCursor") private var paceCursor = true
  @AppStorage("home.quotaWindow") private var quotaWindow = QuotaWindowPreference.auto.rawValue
  @AppStorage("home.hostTitle") private var useHostTitle = false
  @AppStorage("home.floatingNewChat") private var floatingNewChat = false
  @AppStorage("home.defaultNewTarget") private var defaultNewTarget = "ask"
  @AppStorage("home.lastProjectID") private var lastProjectID = ""

  @State private var filter = ConversationFilter.all
  @State private var collapsed = Set<String>()
  @State private var showArchive = false
  @State private var showRunning = false
  @State private var pendingTask: Snapshot.Chat?
  @StateObject private var quotas = QuotaStore()
  @State private var limits = false
  @FocusState private var focused: Bool

  private func openChat(_ chat: Snapshot.Chat) {
    if !chat.localDraft {
      recentlyOpenedID = chat.id
    }
    open(chat)
  }

  private func start(_ target: Snapshot.Project) {
    guard snapshot?.full == true else {
      browser.error = String(localized: "请更新电脑上的 Modex 网关后重试。")
      return
    }
    guard target.unavailable != true else {
      newMenu = true
      return
    }
    focused = false
    if !target.id.isEmpty {
      lastProjectID = target.id
    }
    open(
      Snapshot.Chat(
        id: UUID().uuidString, title: target.name, project: target.id, active: false, updated: nil,
        model: nil, localDraft: true))
  }

  private func newConversation() {
    guard snapshot?.full == true else {
      browser.error = String(localized: "请更新电脑上的 Modex 网关后重试。")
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
      switch defaultNewTarget {
      case "independent":
        start(.independent)
      case "lastProject":
        if !lastProjectID.isEmpty,
          let last = snapshot?.projects.first(where: {
            $0.id == lastProjectID && $0.unavailable != true
          })
        {
          start(last)
        } else {
          newMenu = true
        }
      default:
        newMenu = true
      }
    }
  }

  private var nextPage: String? {
    guard snapshot?.full == true else { return nil }
    let fallback = (query.term.isEmpty && sortOrder != "created") ? snapshot?.cursor : nil
    guard let cursor = browser.cursor ?? fallback, !cursor.isEmpty else { return nil }
    return cursor
  }

  private var loaded: [Snapshot.Chat] {
    let term = query.term
    let snapshotChats = snapshot?.chats ?? []
    if sortOrder == "created" && snapshot?.full == true && !browser.pages.isEmpty {
      let liveByID = Dictionary(uniqueKeysWithValues: snapshotChats.map { ($0.id, $0) })
      var seen = Set<String>()
      var items = browser.pages.compactMap { pageChat -> Snapshot.Chat? in
        guard seen.insert(pageChat.id).inserted else { return nil }
        return liveByID[pageChat.id] ?? pageChat
      }
      items.sort { lhs, rhs in
        let lTime = lhs.created ?? lhs.updated ?? 0
        let rTime = rhs.created ?? rhs.updated ?? 0
        if lTime != rTime { return lTime > rTime }
        return (lhs.updated ?? 0) > (rhs.updated ?? 0)
      }
      return items
    }

    var seen = Set<String>()
    var items = snapshotChats.filter { chat in
      term.isEmpty || chat.title.localizedCaseInsensitiveContains(term)
        || projectName(chat).localizedCaseInsensitiveContains(term)
    }
    if snapshot?.full == true { items += browser.pages }
    var unique = items.filter { seen.insert($0.id).inserted }
    if sortOrder == "created" {
      unique.sort { lhs, rhs in
        let lTime = lhs.created ?? lhs.updated ?? 0
        let rTime = rhs.created ?? rhs.updated ?? 0
        if lTime != rTime { return lTime > rTime }
        return (lhs.updated ?? 0) > (rhs.updated ?? 0)
      }
    }
    return unique
  }

  private var query: ChatQuery {
    .init(
      term: search.trimmingCharacters(in: .whitespacesAndNewlines),
      archived: false,
      full: snapshot?.full == true,
      partialProjects: snapshot?.projectsPartial == true,
      sortOrder: sortOrder
    )
  }

  private func reload() async {
    await refresh()
    await browser.begin(query, device)
  }

  private var ungroupedName: String {
    snapshot?.projectsPartial == true ? String(localized: "未确认项目") : String(localized: "独立会话")
  }

  private func projectName(_ c: Snapshot.Chat) -> String {
    c.project.isEmpty
      ? ungroupedName
      : snapshot?.projects.first { $0.id == c.project }?.name ?? String(localized: "未归属项目")
  }

  private var activeProjectDisplayName: String? {
    guard let project else { return nil }
    if project.isEmpty { return ungroupedName }
    return snapshot?.projects.first { $0.id == project }?.name ?? String(localized: "项目")
  }

  private var resolvedHomeLargeTitle: String {
    guard useHostTitle else { return "Modex" }
    let name = device.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? "Modex" : name
  }

  private var usesServerSections: Bool {
    snapshot?.sections != nil
  }

  private var customSections: [Snapshot.ThreadSection] {
    (snapshot?.sections ?? []).filter { $0.id != ChatBrowser.pinnedSectionID }
  }

  private func customSection(for chat: Snapshot.Chat) -> Snapshot.ThreadSection? {
    guard let secID = browser.effectiveSectionID(for: chat),
      secID != ChatBrowser.pinnedSectionID
    else { return nil }
    return customSections.first(where: { $0.id == secID })
  }

  private var activeSectionDisplayName: String? {
    guard let sectionFilter else { return nil }
    return customSections.first(where: { $0.id == sectionFilter })?.name
  }

  private var searchPlaceholder: String {
    if let secName = activeSectionDisplayName {
      return String(localized: "在分区「\(secName)」中搜索…")
    }
    if let name = activeProjectDisplayName {
      return String(localized: "在「\(name)」中搜索…")
    }
    return String(localized: "搜索会话或工作区…")
  }

  private var newLabel: String {
    guard let project,
      let name = snapshot?.projects.first(where: { $0.id == project && $0.unavailable != true })?
        .name
    else { return String(localized: "新建会话") }
    return String(localized: "在 \(name) 新建会话")
  }

  private func archivedMenuLabel(_ snapshot: Snapshot?) -> String {
    if let count = snapshot?.archivedCount {
      return String(localized: "已归档 (\(count))")
    }
    return String(localized: "已归档")
  }

  private func archivedFooterLabel(_ snapshot: Snapshot) -> String {
    if let count = snapshot.archivedCount {
      return String(localized: "已归档会话 (\(count))")
    }
    return String(localized: "已归档会话")
  }

  private func pulseHighlightedGroup(_ id: String, reader: ScrollViewProxy) {
    highlightGroupTask?.cancel()
    highlightGroupTask = Task {
      try? await Task.sleep(for: .milliseconds(120))
      guard !Task.isCancelled else { return }
      withAnimation(.snappy(duration: 0.28)) {
        reader.scrollTo(id, anchor: .center)
        highlightedGroupID = id
      }
      try? await Task.sleep(for: .milliseconds(1400))
      guard !Task.isCancelled else { return }
      withAnimation(.easeOut(duration: 0.35)) {
        if highlightedGroupID == id { highlightedGroupID = nil }
      }
    }
  }

  private func syncSharedCaches() {
    browser.syncServerCapabilities(sectionsAvailable: snapshot?.sections != nil)
    if let activeSec = sectionFilter,
      !customSections.contains(where: { $0.id == activeSec })
    {
      sectionFilter = nil
    }
    guard let snapshot else { return }
    DraftWorkspaceCache.shared.update(
      projects: snapshot.projects,
      partial: snapshot.projectsPartial == true,
      for: device.id
    )
    HostSummaryCache.shared.record(snapshot, for: device.id)
  }

  var body: some View {
    let loaded = self.loaded
    let serverSections = usesServerSections
    let projectMatches = loaded.filter { project == nil || project == $0.project }
    let matches = projectMatches.filter { chat in
      guard let sectionFilter else { return true }
      return browser.effectiveSectionID(for: chat) == sectionFilter
    }
    let filtered = statusBar && filter != .all ? matches.filter(filter.includes) : matches
    let pinnedChats = filtered.filter { browser.isPinned($0, serverBacked: serverSections) }
    let unpinnedChats = filtered.filter { !browser.isPinned($0, serverBacked: serverSections) }
    let sortedPinned: [Snapshot.Chat] =
      serverSections
      ? pinnedChats.sorted { lhs, rhs in
        let lp = lhs.sectionPosition ?? Int.max
        let rp = rhs.sectionPosition ?? Int.max
        if lp != rp { return lp < rp }
        return (lhs.updated ?? 0) > (rhs.updated ?? 0)
      }
      : pinnedChats
    let items = sortedPinned + unpinnedChats
    let partial = nextPage != nil
    let mode =
      !query.term.isEmpty || (project != nil && grouping == .project)
      ? ConversationGrouping.none : grouping
    let sections = ConversationGroup.sections(items, by: mode, name: projectName)
    let groups = mode == .project ? projectOrder.sorted(sections, by: \.project) : sections
    let projects = projectOrder.sorted(snapshot?.projects ?? [], by: \.id)
    let rows = ConversationRow.display(
      items,
      groups: groups,
      grouping: mode,
      collapsed: collapsed,
      expandedOverflow: expandedOverflow
    )
    let visibleProjects = groups.map(\.project)
    let allGroupIDs = groups.map(\.id)

    let base = homeScrollContent(
      loaded: loaded,
      matches: matches,
      items: items,
      groups: groups,
      projects: projects,
      rows: rows,
      visibleProjects: visibleProjects,
      allGroupIDs: allGroupIDs,
      mode: mode,
      partial: partial
    )
    let withSheets = applyHomeSheets(
      to: base,
      loaded: loaded,
      projects: projects,
      partial: partial
    )
    return applyHomeAlerts(to: withSheets)
  }

  private func handleHomeAppear() {
    _ = ModexSwipeActionAdjuster.activateOnce
    branches = BranchHints.list(device)
    projectOrder = .load(device)
    syncSharedCaches()
    if let chats = snapshot?.chats, !chats.isEmpty {
      ModexSessionCache.shared.prewarmSessions(
        deviceID: device.id, threadIDs: Array(chats.prefix(6).map(\.id)))
    }
    if let returningID = recentlyOpenedID {
      recentlyOpenedID = nil
      returningHighlightTask?.cancel()
      highlightReturningID = returningID
      returningHighlightTask = Task {
        try? await Task.sleep(for: .milliseconds(2400))
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.45)) {
          if highlightReturningID == returningID {
            highlightReturningID = nil
          }
        }
      }
    }
  }

  private func cancelPendingHomeTasks() {
    pendingRenamePresentTask?.cancel()
    pendingRenamePresentTask = nil
    pendingProjectRenameTask?.cancel()
    pendingProjectRenameTask = nil
    pendingQuickSectionTask?.cancel()
    pendingQuickSectionTask = nil
    highlightGroupTask?.cancel()
    highlightGroupTask = nil
    returningHighlightTask?.cancel()
    returningHighlightTask = nil
  }

  @ViewBuilder
  private func homeRowView(
    _ row: ConversationRow,
    snapshot: Snapshot,
    groups: [ConversationGroup],
    mode: ConversationGrouping,
    visibleProjects: [String],
    allGroupIDs: [String],
    reader: ScrollViewProxy
  ) -> some View {
    switch row {
    case .group(let group):
      ConversationGroupHeader(
        group: group,
        grouping: mode,
        collapsed: $collapsed,
        order: $projectOrder,
        visible: visibleProjects,
        allGroupIDs: allGroupIDs,
        currentFilter: $project,
        isHighlighted: highlightedGroupID == group.id,
        canManageProjects: snapshot.full,
        onMovedFolder: { movedID in pulseHighlightedGroup(movedID, reader: reader) },
        onReorderProject: { projectId, beforeProjectId in
          Task {
            await browser.reorderProject(
              projectId: projectId,
              beforeProjectId: beforeProjectId,
              full: snapshot.full,
              device: device,
              refresh: reload
            )
          }
        },
        onRenameProject: { projectId, currentName in
          projectToRename = (id: projectId, name: currentName)
          renameProjectText = currentName
          pendingProjectRenameTask?.cancel()
          pendingProjectRenameTask = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, projectToRename?.id == projectId else { return }
            showRenameProjectAlert = true
          }
        },
        add: createInGroup(group, snapshot)
      )
      .id(group.id)
      .listRowInsets(
        EdgeInsets(
          top: group.id == groups.first?.id ? 4 : 10, leading: 16, bottom: 2, trailing: 16)
      )
      .listRowSeparator(.hidden).listRowBackground(Color.clear)
    case .chat(let chat):
      card(chat, snapshot, hideProjectTag: mode == .project)
        .listRowInsets(
          EdgeInsets(
            top: mode == .none ? 6 : 4, leading: 16, bottom: mode == .none ? 6 : 4,
            trailing: 16)
        )
        .listRowSeparator(.hidden).listRowBackground(Color.clear)
    case .overflow(let group, let hiddenChats, let isExpanded):
      ConversationOverflowRow(
        hiddenChats: hiddenChats,
        isExpanded: isExpanded
      ) {
        if expandedOverflow.contains(group.id) {
          expandedOverflow.remove(group.id)
        } else {
          expandedOverflow.insert(group.id)
        }
      }
      .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 6, trailing: 16))
      .listRowSeparator(.hidden).listRowBackground(Color.clear)
    }
  }

  private func homeScrollContent(
    loaded: [Snapshot.Chat],
    matches: [Snapshot.Chat],
    items: [Snapshot.Chat],
    groups: [ConversationGroup],
    projects: [Snapshot.Project],
    rows: [ConversationRow],
    visibleProjects: [String],
    allGroupIDs: [String],
    mode: ConversationGrouping,
    partial: Bool
  ) -> some View {
    ScrollViewReader { reader in
      let list = List {
        listHeader(loaded, matches, groups, partial, reader)
          .id("top")
          .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 6, trailing: 16))
          .listRowSeparator(.hidden).listRowBackground(Color.clear)
        if let snapshot, snapshot.accountChanged != true {
          ForEach(rows) { row in
            homeRowView(
              row,
              snapshot: snapshot,
              groups: groups,
              mode: mode,
              visibleProjects: visibleProjects,
              allGroupIDs: allGroupIDs,
              reader: reader
            )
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
      .background(HomeListScrollObserver(state: edgeJumpState))

      applyHomeLifecycle(to: list)
        .safeAreaInset(edge: .bottom) {
          homeBottomBar(loaded: loaded, projects: projects, partial: partial)
        }
        .overlay(alignment: .bottomTrailing) {
          homeFloatingButtons(projects: projects, reader: reader)
        }
        .background(
          HostNavBarBridge(
            expectedLargeTitle: resolvedHomeLargeTitle,
            collapseState: navTitleCollapse,
            actionBridge: HostNavBarActionBridge.shared,
            onPullRefresh: { await reload() }
          )
        )
    }
  }

  private func applyHomeLifecycle<V: View>(to content: V) -> some View {
    content
      .onAppear(perform: handleHomeAppear)
      .onChange(of: snapshot) { _, _ in
        syncSharedCaches()
      }
      .onChange(of: device.id) { _, _ in
        sectionFilter = nil
      }
      .onChange(of: grouping) { _, _ in
        collapsed = []
        expandedOverflow = []
      }
      .onChange(of: statusBar) { _, _ in filter = .all }
      .onChange(of: filter) { _, _ in collapsed = [] }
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
      .onDisappear(perform: cancelPendingHomeTasks)
  }

  @ViewBuilder
  private func homeBottomBar(
    loaded: [Snapshot.Chat],
    projects: [Snapshot.Project],
    partial: Bool
  ) -> some View {
    if snapshot?.accountChanged != true {
      let hasActiveFilter =
        project != nil || sectionFilter != nil || grouping != .none
        || (statusBar && filter != .all) || sortOrder == "created"
      GlassEffectContainerCompat(spacing: 10) {
        HStack(spacing: 10) {
          Menu {
            Picker("列表分组", selection: $grouping) {
              ForEach(ConversationGrouping.allCases) { option in
                Text(option.displayName).tag(option)
              }
            }.pickerStyle(.menu)
            Picker("排序方式", selection: $sortOrder) {
              Label("最近活跃", systemImage: "clock").tag("updated")
              Label("创建时间", systemImage: "calendar").tag("created")
            }.pickerStyle(.menu)
            Toggle("状态筛选", systemImage: "line.3.horizontal.decrease", isOn: $statusBar)
            Toggle("项目聚合", systemImage: "hand.tap", isOn: $projectTap)
            if snapshot?.workspace == true {
              Toggle("分支标签", systemImage: "arrow.triangle.branch", isOn: $branchLabels)
            }
            if snapshot?.full == true && usesServerSections {
              Divider()
              Menu {
                Button("全部分区", systemImage: sectionFilter == nil ? "checkmark" : "rectangle.stack") {
                  sectionFilter = nil
                }
                if !customSections.isEmpty {
                  Divider()
                  ForEach(customSections) { sec in
                    let count = loaded.lazy.filter {
                      browser.effectiveSectionID(for: $0) == sec.id
                    }.count
                    let suffix = !partial ? "  \(count)" : (count == 0 ? "" : "  \(count)+")
                    Button(
                      sec.name + suffix,
                      systemImage: sectionFilter == sec.id ? "checkmark" : "tag"
                    ) {
                      sectionFilter = sec.id
                    }
                  }
                }
                Divider()
                Button("管理分区…", systemImage: "rectangle.stack.badge.plus") {
                  focused = false
                  showSectionManager = true
                }
              } label: {
                Label(
                  activeSectionDisplayName.map { String(localized: "分区：\($0)") }
                    ?? String(localized: "分区"),
                  systemImage: "rectangle.stack"
                )
              }
            }
            Divider()
            Button(
              "全部对话",
              systemImage: (project == nil && sectionFilter == nil) ? "checkmark" : "tray.full"
            ) {
              project = nil
              sectionFilter = nil
              filter = .all
            }
            if snapshot?.full == true {
              Button(
                ungroupedName,
                systemImage: project == "" ? "checkmark" : "bubble.left.and.bubble.right"
              ) { project = "" }
              Button(archivedMenuLabel(snapshot), systemImage: "archivebox") {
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
          .menuOrder(.fixed)
          .accessibilityLabel("项目筛选").accessibilityIdentifier("home.filter")

          HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
              .font(.system(size: 15, weight: .medium))
              .foregroundStyle(.secondary)
            TextField(searchPlaceholder, text: $search)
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

  private func homeFloatingButtons(
    projects: [Snapshot.Project],
    reader: ScrollViewProxy
  ) -> some View {
    VStack(alignment: .trailing, spacing: 10) {
      HomeEdgeJumpFloatingButton(
        state: edgeJumpState,
        isSuppressed: focused || snapshot == nil || snapshot?.accountChanged == true,
        onJumpToTop: {
          withAnimation(.snappy(duration: 0.3)) { reader.scrollTo("top", anchor: .top) }
        },
        onJumpToBottom: {
          withAnimation(.snappy(duration: 0.3)) { reader.scrollTo("end", anchor: .bottom) }
        }
      )

      if floatingNewChat && !focused && snapshot != nil && snapshot?.accountChanged != true {
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          newConversation()
        } label: {
          Image(systemName: "plus")
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 48, height: 48)
            .background(Color.indigo, in: Circle())
            .overlay(
              Circle()
                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8)
            )
            .shadow(color: Color.indigo.opacity(0.32), radius: 10, x: 0, y: 4)
        }
        .buttonStyle(.plain)
        .contextMenu {
          Button("独立会话", systemImage: "bubble.left.and.bubble.right") {
            start(.independent)
          }
          if !projects.isEmpty {
            Divider()
            ForEach(projects.filter { $0.unavailable != true }.prefix(4)) { item in
              Button(item.name, systemImage: "folder") {
                start(item)
              }
            }
          }
          Divider()
          Button("选择全部工作区…", systemImage: "square.grid.2x2") {
            newMenu = true
          }
        }
        .accessibilityLabel(newLabel)
        .accessibilityIdentifier("home.floatingNew")
      }
    }
    .padding(.bottom, 68)
    .padding(.trailing, 16)
  }

  private func applyHomeSheets<V: View>(
    to content: V,
    loaded: [Snapshot.Chat],
    projects: [Snapshot.Project],
    partial: Bool
  ) -> some View {
    content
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
          ArchiveSheet(device: device, snapshot: snapshot, refresh: reload) { archivedChat in
            showArchive = false
            Task {
              try? await Task.sleep(for: .milliseconds(120))
              openChat(archivedChat)
            }
          }
        }
      }
      .sheet(
        isPresented: $showRunning,
        onDismiss: {
          guard let task = pendingTask else { return }
          pendingTask = nil
          if snapshot?.permits(task) == true {
            openChat(task)
          } else {
            browser.error = String(localized: "请更新电脑上的 Modex 网关后重试。")
          }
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
      .sheet(isPresented: $limits) {
        QuotaSheet(
          device: device, snapshot: snapshot, online: online, store: quotas, reconnect: refresh)
      }
      .sheet(isPresented: $showSectionManager) {
        SectionManagementSheet(
          sections: snapshot?.sections ?? [],
          counts: Dictionary(
            grouping: loaded.compactMap { browser.effectiveSectionID(for: $0) },
            by: { $0 }
          ).mapValues(\.count),
          browser: browser,
          device: device,
          full: snapshot?.full == true,
          refresh: reload
        )
      }
  }

  private func applyHomeAlerts<V: View>(to content: V) -> some View {
    content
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
      .alert("重命名项目", isPresented: $showRenameProjectAlert) {
        TextField("输入项目名称", text: $renameProjectText)
        Button("取消", role: .cancel) {
          projectToRename = nil
        }
        Button("保存") {
          guard let target = projectToRename else { return }
          let submitted = renameProjectText
          projectToRename = nil
          Task {
            await browser.renameProject(
              projectId: target.id,
              newName: submitted,
              full: snapshot?.full == true,
              device: device,
              refresh: reload
            )
          }
        }
      }
      .alert("新建分区", isPresented: $showQuickCreateSectionAlert) {
        TextField("输入分区名称", text: $quickSectionName)
        Button("取消", role: .cancel) {
          pendingMoveToNewSectionChat = nil
        }
        Button("创建") {
          let name = quickSectionName
          let targetChat = pendingMoveToNewSectionChat
          pendingMoveToNewSectionChat = nil
          Task {
            let createdID = await browser.createSection(
              name: name,
              full: snapshot?.full == true,
              device: device,
              refresh: reload
            )
            if let createdID, !createdID.isEmpty, let targetChat {
              await browser.moveSection(
                chat: targetChat,
                sectionId: createdID,
                full: snapshot?.full == true,
                device: device,
                refresh: reload
              )
            }
          }
        }
      } message: {
        if pendingMoveToNewSectionChat != nil {
          Text("创建后将自动把该会话移入新分区。")
        }
      }
  }

  private func homeErrorBanner(_ error: String) -> some View {
    HStack(spacing: 8) {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(.orange)
      Text(error)
        .font(.system(size: 12.5))
        .foregroundStyle(.primary)
        .lineLimit(2)
      Spacer(minLength: 4)
      Button("刷新") {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        NotificationCenter.default.post(name: .modexRequestReconnect, object: nil)
        Task { await reload() }
      }
      .font(.system(size: 12, weight: .semibold))
      .foregroundStyle(.indigo)
      .buttonStyle(.borderless)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 9)
    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .stroke(Color.orange.opacity(0.28), lineWidth: 0.75)
    )
  }

  @ViewBuilder
  private func runningTasksBanner(_ snapshot: Snapshot) -> some View {
    let activeChats = snapshot.chats.filter(\.active).count
    let activeTerms = snapshot.activeTerminals ?? 0
    if activeChats > 0 || activeTerms > 0 {
      let runningLabel: String = {
        if activeChats > 0 && activeTerms > 0 {
          return String(localized: "\(activeChats) 个对话 · \(activeTerms) 个后台命令运行中")
        } else if activeChats > 0 {
          return (snapshot.cursor ?? "").isEmpty
            ? String(localized: "\(activeChats) 个对话运行中")
            : String(localized: "最近有 \(activeChats) 个对话运行中")
        } else {
          return String(localized: "\(activeTerms) 个后台命令运行中")
        }
      }()
      Button {
        focused = false
        showRunning = true
      } label: {
        HStack(spacing: 8) {
          ProgressView()
            .controlSize(.mini)
            .tint(.green)
          Text(runningLabel)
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
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("home.running")
    }
  }

  private func listHeader(
    _ loaded: [Snapshot.Chat], _ matches: [Snapshot.Chat], _ groups: [ConversationGroup],
    _ partial: Bool, _ reader: ScrollViewProxy
  ) -> some View {
    VStack(spacing: 12) {
      if device.isDemo {
        demoModeBanner
      }
      status
      if snapshot?.accountChanged == true {
        ContentUnavailableView(
          "电脑已切换 Codex 账号", systemImage: "person.crop.circle.badge.exclamationmark",
          description: Text("请下拉刷新以同步新账号，或更新电脑上的 Modex 网关。"))
      } else if let snapshot {
        if let error {
          homeErrorBanner(error)
        }
        if snapshot.projectsPartial == true {
          Text("项目列表未完整载入。仍可打开已有对话，下拉刷新可重试。")
            .font(.footnote).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        runningTasksBanner(snapshot)
        if statusBar && !snapshot.chats.isEmpty {
          ConversationFilterBar(
            chats: matches, selection: $filter, full: snapshot.full,
            more: partial && project == nil)
        }
        if let project {
          let activeProjectName =
            project.isEmpty
            ? ungroupedName : snapshot.projects.first { $0.id == project }?.name ?? String(localized: "项目")
          let loadedOtherAttention = loaded.filter {
            $0.project != project && $0.category == .attention
          }.count
          let loadedCurrentAttention = loaded.filter {
            $0.project == project && $0.category == .attention
          }.count
          let serverOtherAttention = max(0, (snapshot.pendingAttention ?? 0) - loadedCurrentAttention)
          let otherAttention = max(loadedOtherAttention, serverOtherAttention)

          if otherAttention > 0 {
            Button {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              withAnimation(.snappy(duration: 0.24, extraBounce: 0)) {
                self.project = nil
                self.statusBar = true
                self.filter = .attention
              }
            } label: {
              HStack(spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill")
                  .font(.system(size: 12, weight: .semibold))
                  .foregroundStyle(.orange)
                Text("其他工作区有 \(otherAttention) 个待处理")
                  .font(.system(size: 12, weight: .medium))
                  .foregroundStyle(.primary)
                  .lineLimit(1)
                  .minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                HStack(spacing: 2) {
                  Text("查看")
                    .font(.system(size: 11.5, weight: .semibold))
                  Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .bold))
                }
                .foregroundStyle(.orange)
                .fixedSize()
              }
              .padding(.horizontal, 12)
              .padding(.vertical, 8)
              .background(Color.orange.opacity(0.10), in: Capsule())
              .overlay(Capsule().stroke(Color.orange.opacity(0.32), lineWidth: 0.8))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home.otherAttention")
          }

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
              Divider()
              Section("排序方式") {
                Button {
                  sortOrder = "updated"
                } label: {
                  Label("最近活跃", systemImage: sortOrder == "updated" ? "checkmark" : "clock")
                }
                Button {
                  sortOrder = "created"
                } label: {
                  Label("创建时间", systemImage: sortOrder == "created" ? "checkmark" : "calendar")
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

        if let activeSectionID = sectionFilter,
          let activeSection = customSections.first(where: { $0.id == activeSectionID })
        {
          HStack(spacing: 8) {
            Menu {
              Button("全部分区", systemImage: "rectangle.stack") {
                sectionFilter = nil
              }
              Divider()
              ForEach(customSections) { sec in
                Button(sec.name, systemImage: sec.id == activeSectionID ? "checkmark" : "tag") {
                  sectionFilter = sec.id
                }
              }
              if snapshot.full {
                Divider()
                Button("管理分区…", systemImage: "rectangle.stack.badge.plus") {
                  showSectionManager = true
                }
              }
            } label: {
              HStack(spacing: 6) {
                Image(systemName: "tag.fill")
                  .font(.system(size: 11, weight: .semibold))
                  .foregroundStyle(activeSection.displayTint)
                Text(activeSection.name)
                  .font(.system(size: 12.5, weight: .semibold))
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
              sectionFilter = nil
            } label: {
              Image(systemName: "xmark.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .padding(.leading, 2)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("退出分区筛选")
          }
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
          .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
          .overlay(Capsule().stroke(activeSection.displayTint.opacity(0.32), lineWidth: 0.8))
        }

        if groups.count > 1 {
          groupTools(groups, reader: reader)
        }
      } else if let error {
        HomeOfflineErrorCard(
          hostName: device.displayName,
          error: error,
          retrying: retryingOffline
        ) {
          guard !retryingOffline else { return }
          retryingOffline = true
          NotificationCenter.default.post(name: .modexRequestReconnect, object: nil)
          Task {
            defer { retryingOffline = false }
            await reload()
          }
        }
      } else {
        HomeRefreshingSkeletonView()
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
            : query.term.isEmpty && filter == .all && project == nil && sectionFilter == nil
              ? "暂无对话" : "没有匹配的对话",
          systemImage: "bubble.left.and.bubble.right",
          description: Text(partial ? "可继续加载，或更改筛选条件。" : "下拉刷新或更改筛选条件"))
      }

      if snapshot.full && project == nil && sectionFilter == nil && query.term.isEmpty
        && filter == .all
      {
        Button {
          focused = false
          showArchive = true
        } label: {
          HStack(spacing: 6) {
            Image(systemName: "archivebox")
            Text(archivedFooterLabel(snapshot))
            Image(systemName: "chevron.right").font(.caption2)
          }.font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.secondary).frame(maxWidth: .infinity)
            .padding(.vertical, 10).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("home.archivedFooter")
      }
      Color.clear.frame(height: 1)
    }.frame(maxWidth: .infinity).buttonStyle(.borderless)
  }

  private func card(_ chat: Snapshot.Chat, _ snapshot: Snapshot, hideProjectTag: Bool) -> some View {
    let show = {
      if snapshot.permits(chat) {
        openChat(chat)
      } else {
        browser.error = String(localized: "请更新电脑上的 Modex 网关后重试。")
      }
    }
    let serverSections = snapshot.sections != nil
    let isPinned = browser.isPinned(chat, serverBacked: serverSections)
    let isUnread = chat.unread == true
    let currentSection = customSection(for: chat)
    let currentSectionID = browser.effectiveSectionID(for: chat)
    return ConversationCard(
      item: chat,
      project: projectName(chat),
      hideProjectTag: hideProjectTag,
      sortOrder: sortOrder,
      locked: !snapshot.permits(chat),
      pinned: isPinned,
      section: currentSection,
      branch: chat.fork == true || branches.contains(BranchHints.digest(chat.id)),
      showBranch: branchLabels,
      isRecentlyReturned: highlightReturningID == chat.id,
      open: show,
      focusProject: !hideProjectTag && projectTap && project != chat.project
        ? { project = chat.project } : nil
    )
    .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 14, style: .continuous))
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { show() }
    .accessibilityIdentifier("chat." + chat.id)
    .modifier(
      ChatRowManagement(
        id: chat.id,
        browser: browser,
        device: device,
        full: snapshot.full,
        serverBacked: serverSections,
        refresh: reload
      )
    )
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
        if serverSections && snapshot.full {
          Task {
            await browser.togglePin(
              chat, full: snapshot.full, serverBacked: true, device: device, refresh: reload)
          }
        } else {
          withAnimation(.snappy) { browser.pin(chat) }
        }
      } label: {
        Label(isPinned ? "取消置顶" : "置顶", systemImage: isPinned ? "pin.slash" : "pin")
      }
      if snapshot.full && !browser.busy {
        if serverSections {
          Menu {
            ForEach(customSections) { sec in
              let isHere = currentSectionID == sec.id
              Button {
                guard !isHere else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                Task {
                  await browser.moveSection(
                    chat: chat, sectionId: sec.id, full: snapshot.full, device: device,
                    refresh: reload)
                }
              } label: {
                Label(sec.name, systemImage: isHere ? "checkmark" : "tag")
              }
            }
            if let currentSectionID, !currentSectionID.isEmpty,
              currentSectionID != ChatBrowser.pinnedSectionID
            {
              Divider()
              Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                Task {
                  await browser.moveSection(
                    chat: chat, sectionId: "", full: snapshot.full, device: device,
                    refresh: reload)
                }
              } label: {
                Label("移出当前分区", systemImage: "xmark.circle")
              }
            }
            Divider()
            Button {
              quickSectionName = ""
              pendingMoveToNewSectionChat = chat
              pendingQuickSectionTask?.cancel()
              pendingQuickSectionTask = Task {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                showQuickCreateSectionAlert = true
              }
            } label: {
              Label("新建分区…", systemImage: "plus")
            }
          } label: {
            Label("移至分区", systemImage: "rectangle.stack")
          }
        }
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
        CopiedHUD.show(String(localized: "已复制会话 ID"))
      } label: {
        Label("复制会话 ID", systemImage: "doc.on.doc")
      }
      Button {
        UIPasteboard.general.string = chat.title
        CopiedHUD.show(String(localized: "已复制标题"))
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
  static func statusStripHint(
    accountChanged: Bool,
    isDemo: Bool,
    online: Bool,
    error: String?,
    errorKind: LinkFailure?
  ) -> LocalizedStringKey {
    if accountChanged || errorKind == .changed { return "账号已切换" }
    if isDemo { return "离线演示已就绪" }
    if online { return "已连接共享服务" }
    if errorKind == .serviceUnavailable || error == nil { return "等待共享桌面" }
    return "网关离线"
  }
  private var demoModeBanner: some View {
    HStack(spacing: 8) {
      Image(systemName: "play.circle.fill")
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(.indigo)
      VStack(alignment: .leading, spacing: 1) {
        Text("离线演示模式")
          .font(.system(size: 12.5, weight: .semibold))
          .foregroundStyle(.primary)
          .lineLimit(1)
        Text("本地模拟 · 无需电脑网关")
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: 6)
      if let onExitDemo {
        Button {
          onExitDemo()
        } label: {
          HStack(spacing: 4) {
            Image(systemName: "rectangle.portrait.and.arrow.right")
              .font(.system(size: 10.5, weight: .semibold))
            Text("退出体验")
              .font(.system(size: 11.5, weight: .semibold))
              .lineLimit(1)
          }
          .foregroundStyle(.indigo)
          .padding(.horizontal, 10)
          .padding(.vertical, 5.5)
          .background(Color.indigo.opacity(0.12), in: Capsule())
          .overlay(Capsule().stroke(Color.indigo.opacity(0.24), lineWidth: 0.6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("退出体验并连接电脑")
        .accessibilityIdentifier("home.exitDemo")
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8.5)
    .frame(maxWidth: .infinity)
    .background(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .fill(Color.indigo.opacity(0.07))
    )
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .stroke(Color.indigo.opacity(0.20), lineWidth: 0.75)
    )
    .accessibilityIdentifier("home.demoBanner")
  }
  var status: some View {
    Button {
      limits = true
    } label: {
      TimelineView(.periodic(from: .now, by: 60)) { context in
        HStack(spacing: 6) {
          let activeLimit = online ? quotas.current?.window(for: quotaWindow) : nil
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
                pace: paceCursor ? limit.pace(at: context.date) : nil,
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
              Self.statusStripHint(
                accountChanged: snapshot?.accountChanged == true,
                isDemo: device.isDemo,
                online: online,
                error: error,
                errorKind: errorKind
              )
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
    }
    .buttonStyle(.plain)
    .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12, style: .continuous))
    .contextMenu {
      Toggle(isOn: $useHostTitle) {
        Label("显示当前主机名", systemImage: "rectangle.topthird.inset.filled")
      }
      Toggle(isOn: $paceCursor) {
        Label("配额条匀速刻度针", systemImage: "gauge.with.needle")
      }
    }
    .accessibilityIdentifier(online ? "host.online" : "host.offline")
  }
}

private enum RecentlyReturnedCardStyle {
  static func surfaceOverlay(for colorScheme: ColorScheme) -> Color {
    colorScheme == .dark ? Color.white.opacity(0.075) : Color.black.opacity(0.06)
  }

  static func borderColor(for colorScheme: ColorScheme) -> Color {
    colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.13)
  }
}

private struct CompactRelativeTimeLabel: View {
  let timestamp: Int
  let prefix: String?
  let fontSize: CGFloat

  var body: some View {
    TimelineView(.periodic(from: .now, by: 60)) { context in
      let formatted = CompactRelativeTime.string(for: timestamp, now: context.date)
      if let prefix {
        Text("\(prefix) \(formatted)")
          .font(.system(size: fontSize))
          .monospacedDigit()
          .lineLimit(1)
      } else {
        Text(formatted)
          .font(.system(size: fontSize))
          .monospacedDigit()
          .lineLimit(1)
          .fixedSize()
      }
    }
  }
}

struct ConversationCard: View {
  @Environment(\.colorScheme) private var colorScheme
  let item: Snapshot.Chat
  let project: String
  var hideProjectTag: Bool = false
  var sortOrder: String = "updated"
  let locked: Bool
  let pinned: Bool
  var section: Snapshot.ThreadSection? = nil
  let branch: Bool
  let showBranch: Bool
  var isRecentlyReturned: Bool = false
  let open: () -> Void
  let focusProject: (() -> Void)?

  private var formattedModel: String? {
    guard let raw = item.model?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty
    else { return nil }
    return ModelChoice.formatModelName(raw)
  }

  var body: some View {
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
        if hideProjectTag {
          if showBranch, let ref = item.branch, !ref.isEmpty {
            branchBadge(ref)
          } else if sortOrder == "created", let created = item.created, created > 0 {
            HStack(spacing: 3.5) {
              Image(systemName: "calendar")
                .font(.system(size: 10))
              CompactRelativeTimeLabel(
                timestamp: created, prefix: String(localized: "创建"), fontSize: 11.5)
            }
          }
        } else {
            if let focusProject {
              Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                focusProject()
              } label: {
                HStack(spacing: 4) {
                  Image(systemName: item.project.isEmpty ? "bubble.left" : "folder")
                    .font(.system(size: item.project.isEmpty ? 10.5 : 11))
                    .frame(width: 15, height: 14)
                  Text(project)
                    .font(.system(size: 12, design: item.project.isEmpty ? .default : .monospaced))
                    .lineLimit(1)
                    .truncationMode(.tail)
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 5)
                .contentShape(Rectangle())
              }
              .buttonStyle(.borderless)
              .foregroundStyle(.secondary)
              .padding(.vertical, -6)
              .padding(.horizontal, -5)
              .layoutPriority(2)
              .accessibilityLabel("筛选 \(project) 的会话")
            } else {
              HStack(spacing: 4) {
                Image(systemName: item.project.isEmpty ? "bubble.left" : "folder")
                  .font(.system(size: item.project.isEmpty ? 10.5 : 11))
                  .frame(width: 15, height: 14)
                Text(project)
                  .font(.system(size: 12, design: item.project.isEmpty ? .default : .monospaced))
                  .lineLimit(1)
                  .truncationMode(.tail)
              }
              .layoutPriority(2)
            }
            if showBranch, let ref = item.branch, !ref.isEmpty {
              branchBadge(ref)
            }
          }

          if let section {
            sectionBadge(section)
          }

          Spacer(minLength: 6)

          if let queued = item.queuedCount, queued > 0 {
            HStack(spacing: 3) {
              Image(systemName: "text.line.first.and.arrowtriangle.forward")
                .font(.system(size: 9, weight: .semibold))
              Text("队列 \(queued)")
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
          }

          HStack(spacing: 4) {
            if let model = formattedModel {
              Text(model)
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(0.6)
            }
            let displayTimestamp: Int? =
              sortOrder == "created" ? (item.created ?? item.updated) : item.updated
            if let date = displayTimestamp, date > 0 {
              if formattedModel != nil {
                Text("·").font(.system(size: 12))
              }
              CompactRelativeTimeLabel(timestamp: date, prefix: nil, fontSize: 12)
                .layoutPriority(2)
            }
          }
        }
        .foregroundStyle(.secondary)
      }
      .padding(14)
      .background {
        ZStack {
          Color(uiColor: .secondarySystemBackground)
          if isRecentlyReturned {
            RecentlyReturnedCardStyle.surfaceOverlay(for: colorScheme)
          }
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
      .overlay {
        if isRecentlyReturned {
          RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(RecentlyReturnedCardStyle.borderColor(for: colorScheme), lineWidth: 0.75)
            .allowsHitTesting(false)
        }
      }
      .contentShape(Rectangle())
      .onTapGesture { open() }
  }

  private func branchBadge(_ ref: String) -> some View {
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

  private func sectionBadge(_ section: Snapshot.ThreadSection) -> some View {
    HStack(spacing: 2.5) {
      Image(systemName: "tag.fill")
        .font(.system(size: 8.5, weight: .semibold))
      Text(section.name)
        .font(.system(size: 10.5, weight: .medium))
        .lineLimit(1)
        .truncationMode(.tail)
    }
    .foregroundStyle(section.displayTint)
    .padding(.horizontal, 5.5)
    .padding(.vertical, 1.5)
    .background(section.displayTint.opacity(0.12), in: Capsule())
    .layoutPriority(0.5)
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
      let isTerminal = item.runningCommand == true
      HStack(spacing: 4) {
        if isTerminal {
          Image(systemName: "terminal.fill")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.green)
        } else {
          ProgressView()
            .controlSize(.mini)
            .tint(.green)
        }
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

/// Offline / initial connection failure card matching Multigravity's `ErrorDiagnosticStateView`.
private struct HomeOfflineErrorCard: View {
  let hostName: String
  let error: String
  let retrying: Bool
  let onRetry: () -> Void

  private var steps: [String] {
    [
      String(localized: "确认电脑已开机，且 Modex 网关与 Codex 桌面端正在运行。"),
      String(localized: "确认手机与电脑在同一局域网，或已开启 Tailscale / E2EE 远程中继。"),
      String(localized: "若刚切换网络或重启网关，点击下方「重试」刷新路由连接。"),
    ]
  }

  var body: some View {
    VStack(spacing: 14) {
      Circle()
        .fill(Color.orange.opacity(0.14))
        .frame(width: 56, height: 56)
        .overlay(
          Image(systemName: "wifi.exclamationmark")
            .font(.system(size: 24, weight: .semibold))
            .foregroundStyle(.orange)
        )
        .padding(.top, 12)

      VStack(spacing: 6) {
        Text("无法连接「\(hostName)」")
          .font(.system(size: 17, weight: .semibold))
          .foregroundStyle(.primary)
          .multilineTextAlignment(.center)

        Text(error)
          .font(.system(size: 13))
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.horizontal, 8)

      VStack(alignment: .leading, spacing: 9) {
        Text("建议排查步骤")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.secondary)

        ForEach(Array(steps.enumerated()), id: \.offset) { idx, tip in
          HStack(alignment: .top, spacing: 8) {
            Text("\(idx + 1)")
              .font(.system(size: 11, weight: .bold, design: .rounded))
              .foregroundStyle(.indigo)
              .frame(width: 18, height: 18)
              .background(Color.indigo.opacity(0.12), in: Circle())
            Text(tip)
              .font(.system(size: 12.5))
              .foregroundStyle(.primary.opacity(0.9))
              .fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(14)
      .background(
        Color(uiColor: .secondarySystemBackground),
        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
      )

      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onRetry()
      } label: {
        HStack(spacing: 6) {
          if retrying {
            ProgressView()
              .controlSize(.small)
              .tint(.white)
          } else {
            Image(systemName: "arrow.clockwise")
              .font(.system(size: 14, weight: .semibold))
          }
          Text(retrying ? "正在重试…" : "重试")
            .font(.system(size: 15, weight: .semibold))
        }
        .frame(maxWidth: .infinity)
        .frame(height: 44)
      }
      .buttonStyle(.borderedProminent)
      .tint(.indigo)
      .disabled(retrying)
      .accessibilityIdentifier("home.offlineRetry")
    }
    .padding(.vertical, 8)
  }
}

/// 4-card pulsing skeleton loader shown while fetching the initial host snapshot.
private struct HomeRefreshingSkeletonView: View {
  @State private var pulse = false

  var body: some View {
    VStack(spacing: 10) {
      HStack(spacing: 10) {
        ProgressView()
          .scaleEffect(0.9)
        Text("正在同步会话列表…")
          .font(.system(size: 13.5, weight: .medium))
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .center)
      .padding(.vertical, 6)

      ForEach(0..<4, id: \.self) { idx in
        let baseOpacity = 1.0 - Double(idx) * 0.16
        VStack(alignment: .leading, spacing: 12) {
          HStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
              .fill(Color.primary.opacity(0.08 * baseOpacity))
              .frame(width: idx.isMultiple(of: 2) ? 164 : 132, height: 16)
            Spacer()
            RoundedRectangle(cornerRadius: 6, style: .continuous)
              .fill(Color.primary.opacity(0.06 * baseOpacity))
              .frame(width: 48, height: 16)
          }
          HStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
              .fill(Color.primary.opacity(0.06 * baseOpacity))
              .frame(width: 84, height: 12)
            Spacer()
            RoundedRectangle(cornerRadius: 4, style: .continuous)
              .fill(Color.primary.opacity(0.05 * baseOpacity))
              .frame(width: 96, height: 12)
          }
        }
        .padding(14)
        .background(
          Color(uiColor: .secondarySystemBackground).opacity(baseOpacity),
          in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .opacity(pulse ? 0.58 : 1.0)
      }
    }
    .onAppear {
      withAnimation(.easeInOut(duration: 1.05).repeatForever(autoreverses: true)) {
        pulse = true
      }
    }
  }
}

private struct HomeScrollMetrics: Equatable {
  let distFromTop: CGFloat
  let distFromBottom: CGFloat
  let maxScroll: CGFloat
}

/// Isolated scroll-direction & edge-distance state for the floating jump button.
/// Only observed by `HomeEdgeJumpFloatingButton`, avoiding `HomeView.body` redraws on scroll.
@Observable
@MainActor
private final class HomeEdgeJumpState {
  private(set) var jumpToTopActive: Bool = false
  private(set) var opacity: Double = 0.0
  @ObservationIgnored private var lastMetrics: HomeScrollMetrics?
  @ObservationIgnored private var lastUpdateUptime: TimeInterval = 0

  func update(_ newMetrics: HomeScrollMetrics) {
    let now = ProcessInfo.processInfo.systemUptime
    if let old = lastMetrics {
      if now - lastUpdateUptime < 0.04 && abs(newMetrics.distFromTop - old.distFromTop) < 12 {
        return
      }
      commit(oldMetrics: old, newMetrics: newMetrics)
    } else {
      commit(oldMetrics: newMetrics, newMetrics: newMetrics)
    }
    lastMetrics = newMetrics
    lastUpdateUptime = now
  }

  private func commit(oldMetrics: HomeScrollMetrics, newMetrics: HomeScrollMetrics) {
    let canScroll = newMetrics.maxScroll >= 140
    var nextJumpToTop = jumpToTopActive
    if newMetrics.distFromTop <= 24 {
      nextJumpToTop = false
    } else if newMetrics.distFromBottom <= 24 {
      nextJumpToTop = true
    } else if newMetrics.distFromTop > oldMetrics.distFromTop + 4 {
      nextJumpToTop = false
    } else if newMetrics.distFromTop < oldMetrics.distFromTop - 4 {
      nextJumpToTop = true
    }

    let distanceToTarget: CGFloat =
      nextJumpToTop ? newMetrics.distFromTop : newMetrics.distFromBottom
    let rawOpacity: Double =
      canScroll ? min(1.0, max(0.0, Double(distanceToTarget - 24) / 260.0)) : 0.0
    let nextOpacity: Double =
      rawOpacity <= 0.02
      ? 0.0
      : (rawOpacity >= 0.99 ? 1.0 : (rawOpacity * 50).rounded() / 50)

    if jumpToTopActive != nextJumpToTop {
      jumpToTopActive = nextJumpToTop
    }
    if opacity != nextOpacity {
      opacity = nextOpacity
    }
  }
}

/// Bridges the enclosing `List`'s underlying `UIScrollView` to `HomeEdgeJumpState` on iOS 17–27.
private final class ScrollObserverHostView: UIView {
  var onWindowAttached: (() -> Void)?

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil {
      onWindowAttached?()
    }
  }
}

private struct HomeListScrollObserver: UIViewRepresentable {
  let state: HomeEdgeJumpState

  func makeCoordinator() -> Coordinator {
    Coordinator(state: state)
  }

  func makeUIView(context: Context) -> ScrollObserverHostView {
    let view = ScrollObserverHostView(frame: .zero)
    view.isUserInteractionEnabled = false
    view.backgroundColor = .clear
    let coordinator = context.coordinator
    view.onWindowAttached = { [weak view, weak coordinator] in
      DispatchQueue.main.async {
        guard let view, let coordinator else { return }
        coordinator.attachIfNeeded(from: view)
      }
    }
    return view
  }

  func updateUIView(_ uiView: ScrollObserverHostView, context: Context) {
    context.coordinator.state = state
    guard !context.coordinator.isAttachedToLiveScrollView else { return }
    DispatchQueue.main.async { [weak uiView, weak coordinator = context.coordinator] in
      guard let uiView, let coordinator else { return }
      coordinator.attachIfNeeded(from: uiView)
    }
  }

  static func dismantleUIView(_ uiView: ScrollObserverHostView, coordinator: Coordinator) {
    uiView.onWindowAttached = nil
    coordinator.detach()
  }

  @MainActor
  final class Coordinator {
    var state: HomeEdgeJumpState
    private weak var scrollView: UIScrollView?
    private var offsetObserver: NSKeyValueObservation?
    private var sizeObserver: NSKeyValueObservation?
    private var boundsObserver: NSKeyValueObservation?

    var isAttachedToLiveScrollView: Bool {
      scrollView != nil && scrollView?.window != nil
    }

    init(state: HomeEdgeJumpState) {
      self.state = state
    }

    func attachIfNeeded(from view: UIView) {
      guard let target = findScrollView(from: view) else { return }
      if scrollView === target { return }
      detach()
      scrollView = target
      offsetObserver = target.observe(\.contentOffset, options: [.new]) { [weak self] sv, _ in
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated { [weak self, weak sv] in
          guard let self, let sv else { return }
          self.emit(for: sv)
        }
      }
      sizeObserver = target.observe(\.contentSize, options: [.new]) { [weak self] sv, _ in
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated { [weak self, weak sv] in
          guard let self, let sv else { return }
          self.emit(for: sv)
        }
      }
      boundsObserver = target.observe(\.bounds, options: [.new]) { [weak self] sv, _ in
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated { [weak self, weak sv] in
          guard let self, let sv else { return }
          self.emit(for: sv)
        }
      }
      emit(for: target)
    }

    func detach() {
      offsetObserver?.invalidate()
      sizeObserver?.invalidate()
      boundsObserver?.invalidate()
      offsetObserver = nil
      sizeObserver = nil
      boundsObserver = nil
      scrollView = nil
    }

    private func emit(for sv: UIScrollView) {
      let inset = sv.adjustedContentInset
      let visibleHeight = max(0, sv.bounds.height - inset.top - inset.bottom)
      let maxScroll = max(0, sv.contentSize.height - visibleHeight)
      let distFromTop = max(0, sv.contentOffset.y + inset.top)
      let distFromBottom = max(0, maxScroll - distFromTop)
      state.update(
        HomeScrollMetrics(
          distFromTop: distFromTop,
          distFromBottom: distFromBottom,
          maxScroll: maxScroll
        )
      )
    }

    private func findScrollView(from view: UIView) -> UIScrollView? {
      var cursor: UIView? = view
      while let current = cursor {
        if let found = firstListScrollView(in: current) {
          return found
        }
        cursor = current.superview
      }
      return nil
    }

    private func firstListScrollView(in root: UIView) -> UIScrollView? {
      if let cv = root as? UICollectionView { return cv }
      if let tv = root as? UITableView { return tv }
      for child in root.subviews {
        if let found = firstListScrollView(in: child) {
          return found
        }
      }
      return nil
    }
  }
}

private struct HomeEdgeJumpFloatingButton: View {
  let state: HomeEdgeJumpState
  let isSuppressed: Bool
  let onJumpToTop: () -> Void
  let onJumpToBottom: () -> Void

  var body: some View {
    let computedOpacity: Double = isSuppressed ? 0.0 : state.opacity
    let showingTop = state.jumpToTopActive

    if computedOpacity > 0.02 {
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if showingTop {
          onJumpToTop()
        } else {
          onJumpToBottom()
        }
      } label: {
        Image(systemName: showingTop ? "chevron.up.2" : "chevron.down.2")
          .font(.system(size: 14, weight: .bold))
          .foregroundStyle(.indigo)
          .frame(width: 42, height: 42)
      }
      .buttonStyle(.plain)
      .mgyGlassCapsule(interactive: true)
      .opacity(computedOpacity)
      .allowsHitTesting(computedOpacity > 0.12)
      .animation(.easeOut(duration: 0.14), value: showingTop)
      .accessibilityLabel(showingTop ? "回到顶部" : "跳到末尾")
      .accessibilityIdentifier(showingTop ? "home.scrollTop" : "home.scrollBottom")
    }
  }
}
