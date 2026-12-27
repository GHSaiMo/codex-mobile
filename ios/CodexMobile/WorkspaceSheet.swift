// Adapted from Multigravity's CascadeChangesSheet. See ../Multigravity-LICENSE.txt.
import SwiftUI

private struct AppliedChange: Decodable {
  let id, turn, item, name, kind: String
  let moveTo: String?
  let added, removed: Int
  let truncated: Bool
  var identity: [String] { [turn, item, id] }
  var title: String { moveTo.map { name + " → " + $0 } ?? name }
}
private struct ChangePage: Decodable {
  let items: [AppliedChange]
  let cursor: String
  let partial: Bool
}

struct WorkspaceSheet: View {
  private enum Tab: String, CaseIterable {
    case changes = "本会话改动"
    case code = "搜索代码"
    case files = "搜索文件"
    var displayName: String {
      switch self {
      case .changes: return String(localized: "本会话改动")
      case .code: return String(localized: "搜索代码")
      case .files: return String(localized: "搜索文件")
      }
    }
  }
  @ObservedObject var chat: Conversation
  @Environment(\.dismiss) private var dismiss
  @State private var selection: Tab
  @State private var rows: [AppliedChange] = []
  @State private var cursor = ""
  @State private var partial = false
  @State private var loaded = false
  @State private var loading = false
  @State private var problem: String?
  @State private var opening: AppliedChange?
  @State private var viewingDiffFile: PatchPreviewFile?
  @State private var detailError: String?

  init(chat: Conversation) {
    self.chat = chat
    _selection = State(
      initialValue: chat.canReadChanges ? .changes : (chat.canReadWorkspace ? .code : .files))
  }
  private var tabs: [Tab] {
    Tab.allCases.filter { tab in
      switch tab {
      case .changes: chat.canReadChanges
      case .code: chat.canReadWorkspace
      case .files: chat.canSearchFiles
      }
    }
  }
  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        Picker("视图", selection: $selection) {
          ForEach(tabs, id: \.self) { tab in Text(tab.displayName).tag(tab) }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 6)
        switch selection {
        case .changes: changes
        case .code: WorkspaceSearchTabView(chat: chat, mode: .code)
        case .files: WorkspaceSearchTabView(chat: chat, mode: .files)
        }
      }
      .navigationTitle("工作区改动与搜索")
      .navigationBarTitleDisplayMode(.inline)
      .presentationDragIndicator(.visible)
    }
    .onChange(of: tabs) { before, after in
      if !Set(before).isSubset(of: after) { dismiss() }
    }
    .sheet(item: $viewingDiffFile) { file in
      DiffViewerSheet(file: file).presentationDetents([.large]).presentationDragIndicator(.visible)
    }
    .alert(
      "无法打开改动",
      isPresented: Binding(get: { detailError != nil }, set: { if !$0 { detailError = nil } })
    ) {
      Button("好", role: .cancel) {}
    } message: {
      Text(detailError ?? "")
    }
  }
  private var changes: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 10) {
        if !rows.isEmpty {
          HStack(spacing: 8) {
            Text("\(rows.count) 次文件改动").font(.system(size: 13)).foregroundColor(.secondary)
            Group {
              Text(verbatim: "+\(rows.reduce(0) { $0 + $1.added })").foregroundColor(.green)
              Text(verbatim: "-\(rows.reduce(0) { $0 + $1.removed })").foregroundColor(.red)
            }.font(.system(size: 13, weight: .bold, design: .monospaced)).environment(
              \.layoutDirection, .leftToRight)
            Spacer()
            if opening != nil { ProgressView().controlSize(.small) }
          }
          ForEach(rows, id: \.identity) { row in
            FileChangeCard(
              title: row.title,
              action: row.moveTo != nil ? "MOVE" : (row.kind == "add" ? "CREATE" : row.kind),
              added: row.added, removed: row.removed, truncated: row.truncated
            ) { opening = row }
            .disabled(opening != nil || loading)
            .accessibilityIdentifier("workspace.change")
          }
          Text("仅统计已加载的补丁，同一文件可多次计入。与 Git 净改动可能不同。").font(.footnote).foregroundStyle(.secondary)
        }
        if partial { Text("部分改动已省略，请在电脑上查看。").font(.footnote).foregroundStyle(.secondary) }
        if let problem { Text(problem).font(.footnote).foregroundStyle(.secondary) }
        if loading || (!loaded && problem == nil) {
          VStack(spacing: 12) {
            ProgressView()
            Text("正在汇总代码改动...").font(.system(size: 13)).foregroundColor(.secondary)
          }.frame(maxWidth: .infinity).padding(.vertical, 20)
        } else if !cursor.isEmpty || problem != nil {
          Button {
            Task { await load(refresh: !loaded) }
          } label: {
            Text(problem != nil ? "重新加载" : "加载更多")
              .font(.system(size: 13, weight: .medium)).frame(maxWidth: .infinity).padding(
                .vertical, 10
              )
              .background(Color(uiColor: .secondarySystemBackground)).clipShape(
                RoundedRectangle(cornerRadius: 10))
          }.buttonStyle(.plain).accessibilityIdentifier("workspace.more")
        }
      }.padding(16)
    }
    .overlay {
      if loaded && rows.isEmpty && cursor.isEmpty && !partial && !loading && problem == nil {
        VStack(spacing: 10) {
          Image(systemName: "checkmark.circle.fill").font(.system(size: 32)).foregroundColor(.green)
          Text("本会话没有已应用的文件改动").font(.system(size: 14)).foregroundColor(.secondary)
        }
      }
    }
    .refreshable { await load(refresh: true) }
    .task { if !loaded { await load(refresh: true) } }
    .task(id: opening?.identity) {
      guard let row = opening else { return }
      defer { if opening?.identity == row.identity { opening = nil } }
      do {
        let result = try await API.fetch(
          ChangeSet.self, chat.device,
          API.path("changes", ["thread": chat.chat.id, "turn": row.turn, "item": row.item]))
        guard !Task.isCancelled, chat.canReadChanges, !chat.denied else { return }
        guard result.status == "completed",
          let file = result.files.first(where: { $0.key == row.id })
        else { throw LinkFailure.changed }
        viewingDiffFile = file
      } catch { if !Task.isCancelled { detailError = error.localizedDescription } }
    }
  }
  private func load(refresh: Bool) async {
    guard !loading, chat.canReadChanges, !chat.denied else { return }
    loading = true
    problem = nil
    defer { loading = false }
    do {
      let page = try await API.fetch(
        ChangePage.self, chat.device,
        API.path(
          "changes",
          ["thread": chat.chat.id, "scope": "conversation", "cursor": refresh ? "" : cursor]))
      guard !Task.isCancelled, chat.canReadChanges, !chat.denied else { return }
      var updated = refresh ? [] : rows
      var seen = Set(updated.map(\.identity))
      updated.append(contentsOf: page.items.filter { seen.insert($0.identity).inserted })
      rows = updated
      cursor = page.cursor
      partial = (!refresh && partial) || page.partial || page.items.contains { $0.truncated }
      loaded = true
    } catch { if !Task.isCancelled { problem = error.localizedDescription } }
  }
}
