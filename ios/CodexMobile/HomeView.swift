import SwiftUI

// Multigravity's single-column conversation cards, floating search and quota strip.
struct HomeView: View {
  let device: Device
  let snapshot: Snapshot?
  let error: String?
  let open: (Snapshot.Chat) -> Void
  let refresh: () async -> Void
  @StateObject private var browser = ChatBrowser()
  @State private var search = ""
  @State private var branches: Set<String> = []
  @State private var project: String?
  @State private var newMenu = false
  @State private var pendingProject: Snapshot.Project?
  private func start(_ target: Snapshot.Project) {
    guard snapshot?.full == true else {
      accessHint = true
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
    if !browser.archived, project == "" {
      start(.independent)
    } else if !browser.archived, let project,
      let p = snapshot?.projects.first(where: { $0.id == project })
    {
      start(p)
    } else {
      newMenu = true
    }
  }
  @State private var runningOnly = false
  @State private var accessHint = false
  @State private var quota: Quotas?
  @State private var limits = false
  @State private var showHistory = false
  @FocusState private var focused: Bool
  private var filtered: [Snapshot.Chat] {
    var seen = Set<String>()
    var items =
      browser.archived
      ? []
      : (snapshot?.chats ?? []).filter { chat in
        (project == nil || project == chat.project) && (!runningOnly || chat.active)
          && (search.isEmpty || chat.title.localizedCaseInsensitiveContains(search)
            || projectName(chat).localizedCaseInsensitiveContains(search))
      }
    if snapshot?.full == true {
      items += browser.pages.filter {
        (project == nil || project == $0.project) && (!runningOnly || $0.active)
      }
    }
    items = items.filter { seen.insert($0.id).inserted }
    return items.filter { browser.isPinned($0) } + items.filter { !browser.isPinned($0) }
  }
  private var query: ChatQuery {
    .init(
      term: search.trimmingCharacters(in: .whitespacesAndNewlines), archived: browser.archived,
      full: snapshot?.full == true)
  }
  private func reload() async {
    await refresh()
    await browser.begin(query, device)
  }
  private func projectName(_ c: Snapshot.Chat) -> String {
    c.project.isEmpty ? "独立会话" : snapshot?.projects.first { $0.id == c.project }?.name ?? "未归属项目"
  }
  var body: some View {
    ScrollViewReader { reader in
      ScrollView {
        LazyVStack(spacing: 12) {
          status.id("top")
          if let snapshot {
            if online && (snapshot.scope ?? "").isEmpty {
              Button {
                accessHint = true
              } label: {
                HStack(spacing: 8) {
                  Image(systemName: "lock").foregroundStyle(.indigo)
                  Text("仅概览 · 在 Mac 上授权后即可操作对话")
                  Spacer()
                  Image(systemName: "chevron.right").font(.caption2)
                }.font(.caption.weight(.medium)).padding(.horizontal, 12).frame(minHeight: 36)
                  .background(.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
              }.buttonStyle(.plain)
            }
            if let error { Text(error).foregroundStyle(.orange).font(.footnote) }
            if browser.archived {
              Button("已归档 · 返回全部对话", systemImage: "archivebox") { browser.archived = false }.font(
                .subheadline)
            }
            if let error = browser.error { Text(error).font(.footnote).foregroundStyle(.orange) }
            let count = browser.archived ? 0 : snapshot.chats.filter(\.active).count
            if count > 0 || runningOnly {
              Button {
                runningOnly.toggle()
              } label: {
                HStack(spacing: 7) {
                  Image(systemName: "terminal.fill").foregroundStyle(Color.indigo)
                  Text("\(count) 个任务运行中").foregroundStyle(.primary)
                  Spacer()
                  Text(runningOnly ? "显示全部" : "查看").foregroundStyle(Color.indigo)
                  Image(systemName: "chevron.right").foregroundStyle(Color.indigo)
                }.font(.caption.weight(.medium)).padding(.horizontal, 13).frame(height: 32)
                  .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                  .overlay(Capsule().stroke(Color.indigo.opacity(0.3)))
              }.buttonStyle(.plain)
            }
            if let project {
              Button {
                self.project = nil
              } label: {
                Label(
                  (project.isEmpty
                    ? "独立会话" : snapshot.projects.first { $0.id == project }?.name ?? "项目")
                    + " · 清除筛选",
                  systemImage: "xmark.circle.fill"
                ).font(.footnote)
              }.frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(filtered) { chat in
              Button {
                if browser.archived {
                  browser.organizing = chat
                } else if snapshot.permits(chat) {
                  open(chat)
                } else {
                  accessHint = true
                }
              } label: {
                ConversationCard(
                  item: chat, project: projectName(chat), locked: !snapshot.permits(chat),
                  pinned: browser.isPinned(chat),
                  branch: branches.contains(BranchHints.digest(chat.id)))
              }.buttonStyle(.plain).accessibilityIdentifier("chat." + chat.id)
                .contextMenu {
                  Button(
                    browser.isPinned(chat) ? "取消置顶" : "在此设备置顶",
                    systemImage: browser.isPinned(chat) ? "pin.slash" : "pin"
                  ) { browser.pin(chat) }
                  if snapshot.full && !browser.busy {
                    if !browser.archived {
                      Button("重命名", systemImage: "pencil") {
                        browser.name = chat.title
                        browser.renaming = chat
                      }
                    }
                    if !chat.active || browser.archived {
                      Button(browser.archived ? "取消归档" : "归档", systemImage: "archivebox") {
                        browser.organizing = chat
                      }
                    }
                  }
                  if snapshot.permits(chat) && !browser.archived {
                    Button("打开对话", systemImage: "bubble.left") { open(chat) }
                  }
                  if !chat.project.isEmpty {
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
            if browser.loading || browser.busy {
              ProgressView()
            } else if snapshot.full,
              let cursor = browser.cursor
                ?? (query.term.isEmpty && !browser.archived ? snapshot.cursor : nil),
              !cursor.isEmpty
            {
              Button("加载更多对话") { Task { await browser.fetch(device, query, cursor: cursor) } }
                .padding(.vertical, 8)
            }
            if filtered.isEmpty && !browser.loading {
              ContentUnavailableView(
                search.isEmpty ? "暂无对话" : "没有匹配的对话", systemImage: "bubble.left.and.bubble.right",
                description: Text("下拉刷新或更改筛选条件"))
            }
          } else if let error {
            Text(error).foregroundStyle(.secondary).padding()
          } else {
            ProgressView().padding()
          }
          Color.clear.frame(height: 1).id("end")
        }.padding(.horizontal, 17).padding(.bottom, 18)
      }
      .scrollDismissesKeyboard(.immediately)
      .onAppear { branches = BranchHints.list(device) }
      .refreshable { await reload() }
      .safeAreaInset(edge: .bottom) {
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
            Button("全部对话", systemImage: "tray.full") {
              project = nil
              browser.archived = false
              runningOnly = false
            }
            if snapshot?.full == true {
              Button(
                "独立会话", systemImage: project == "" ? "checkmark" : "bubble.left.and.bubble.right"
              ) {
                project = ""
                browser.archived = false
                runningOnly = false
              }
              Button("已归档", systemImage: "archivebox") {
                runningOnly = false
                project = nil
                browser.archived = true
              }
            }
            ForEach(snapshot?.projects ?? []) { p in
              let number = snapshot?.chats.filter { $0.project == p.id }.count ?? 0
              Button(p.name + "  \(number)", systemImage: project == p.id ? "checkmark" : "folder")
              {
                project = p.id
                browser.archived = false
              }
            }
            Button("刷新", systemImage: "arrow.clockwise") { Task { await reload() } }
          } label: {
            Image(systemName: "line.3.horizontal.decrease.circle").font(.title3)
          }.accessibilityLabel("项目筛选")
        }.padding(.horizontal, 16).frame(height: 49).mgyGlassCapsule(interactive: false)
          .padding(.horizontal, 28).padding(.vertical, 6)
      }
      .overlay(alignment: .bottomTrailing) {
        if filtered.count > 6 && !focused {
          Button {
            withAnimation { reader.scrollTo("end") }
          } label: {
            Image(systemName: "chevron.down.2").frame(width: 42, height: 42)
          }.mgyGlassCapsule().padding(.bottom, 66).padding(.trailing, 16).accessibilityLabel("跳到末尾")
        }
      }
    }
    .toolbar {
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
          .accessibilityLabel("新建会话").accessibilityHint("长按直接发起独立会话")
          .accessibilityIdentifier("home.new").accessibilityAction { newConversation() }
          .accessibilityAction(named: "独立会话") { start(.independent) }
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
        NewConversationSheet(snapshot: snapshot) { p in
          pendingProject = p
          newMenu = false
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
      }
    }
    .task(id: query) { await browser.begin(query, device) }
    .modifier(ChatManagement(browser: browser, device: device, refresh: refresh))
    .task(id: snapshot?.full) {
      guard snapshot?.full == true else {
        quota = nil
        return
      }
      while !Task.isCancelled {
        if let next = try? await API.fetch(Quotas.self, device, "library?kind=limits") {
          quota = next
        }
        try? await Task.sleep(for: .seconds(120))
      }
    }
    .alert("需要 Mac 授权", isPresented: $accessHint) {
      Button("知道了", role: .cancel) {}
    } message: {
      Text("在 Modex Gateway 的已配对设备中，选择允许控制的对话，保存权限后下拉刷新。")
    }
    .sheet(isPresented: $limits) {
      NavigationStack {
        VStack(spacing: 0) {
          if snapshot?.usageHistory == true {
            Picker("用量", selection: $showHistory) {
              Text("实时配额").tag(false)
              Text("Token 历史").tag(true)
            }.pickerStyle(.segmented).padding(.horizontal, 16).padding(.vertical, 10)
          }
          if snapshot?.usageHistory == true && showHistory {
            TokenHistoryPage(device: device)
          } else {
            quotaContent
          }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("账户与配额").navigationBarTitleDisplayMode(.inline)
      }.presentationDetents(snapshot?.usageHistory == true ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
    }
  }
  private var quotaContent: some View {
    List {
      Section(device.name) {
        Label(online ? "已连接共享服务" : "未连接共享服务", systemImage: "desktopcomputer")
      }
      if let quota {
        ForEach([quota.primary, quota.secondary].compactMap { $0 }, id: \.windowDurationMins) {
          l in
          VStack(alignment: .leading, spacing: 10) {
            Text("\(l.interval) · 剩余 \(l.remaining)%").font(.headline)
            ProgressView(value: Double(l.remaining), total: 100).tint(.green)
            if l.resetsAt > 0 {
              Text("重置于 \(Date(timeIntervalSince1970:Double(l.resetsAt)).formatted())").font(
                .caption
              ).foregroundStyle(.secondary)
            }
          }.padding(.vertical, 6)
        }
      }
      Button("刷新", systemImage: "arrow.clockwise") {
        limits = false
        Task { await refresh() }
      }
    }
  }

  var online: Bool { snapshot?.connected == true && error == nil }
  var status: some View {
    Button {
      limits = true
    } label: {
      HStack(spacing: 7) {
        Image(systemName: "bolt.fill").foregroundStyle(online ? Color.green : Color.orange)
        if let limit = quota?.primary, online {
          Text("Codex · " + limit.interval)
          ProgressView(value: Double(limit.remaining), total: 100).tint(.green)
          Text("\(limit.remaining)%").foregroundStyle(.green).monospacedDigit()
          if limit.resetsAt > 0 {
            Text(Date(timeIntervalSince1970: Double(limit.resetsAt)), style: .relative)
              .foregroundStyle(.secondary).lineLimit(1)
          }
        } else {
          Text(device.name).lineLimit(1)
          Spacer()
          Text(online ? "已连接共享服务" : (error != nil ? "网关离线" : "等待共享桌面")).foregroundStyle(.secondary)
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
  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 8) {
        if branch {
          Image(systemName: "arrow.triangle.branch").font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.indigo).accessibilityLabel("分叉会话")
        }
        if pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.orange) }
        Text(item.title).font(.body.weight(.semibold)).lineLimit(1).frame(
          maxWidth: .infinity, alignment: .leading)
        if item.active {
          Label("运行中", systemImage: "circle.dotted").font(.caption.weight(.semibold))
            .foregroundStyle(.green)
            .padding(.horizontal, 9).padding(.vertical, 3).background(
              .green.opacity(0.13), in: RoundedRectangle(cornerRadius: 6))
        }
        if locked {
          Image(systemName: "lock").font(.caption).foregroundStyle(.secondary)
        }
      }
      HStack(spacing: 6) {
        Image(systemName: "folder")
        Text(project).fontDesign(.monospaced).lineLimit(1)
        Spacer()
        if let model = item.model, !model.isEmpty { Text(model + " ·").lineLimit(1) }
        if let date = item.updated, date > 0 {
          Text(Date(timeIntervalSince1970: Double(date)), style: .relative).lineLimit(1)
        }
      }.foregroundStyle(.secondary).font(.footnote)
    }.padding(.horizontal, 15).padding(.vertical, 13).background(
      Color(uiColor: .secondarySystemBackground),
      in: RoundedRectangle(cornerRadius: 15, style: .continuous))
  }
}
