// Adapted from Multigravity's ArchivedConversationsSheet. See ../Multigravity-LICENSE.txt.
import SwiftUI

struct ArchiveSheet: View {
  let device: Device
  let snapshot: Snapshot
  let refresh: () async -> Void
  @StateObject private var browser = ChatBrowser()
  @State private var search = ""

  private var query: ChatQuery {
    .init(
      term: search.trimmingCharacters(in: .whitespacesAndNewlines), archived: true,
      full: snapshot.full, partialProjects: snapshot.projectsPartial == true)
  }
  private var title: String {
    guard !browser.pages.isEmpty else { return "已归档会话" }
    let more = (browser.cursor ?? "").isEmpty ? "" : "+"
    return "已归档会话 (\(browser.pages.count)\(more))"
  }

  var body: some View {
    NavigationStack {
      List {
        if let error = browser.error {
          VStack(alignment: .leading, spacing: 8) {
            Text(error).font(.footnote).foregroundStyle(.secondary)
            Button("刷新列表") { Task { await browser.begin(query, device) } }
              .disabled(browser.loading || browser.busy)
          }
        }
        ForEach(browser.pages) { chat in
          row(chat)
            .modifier(
              ChatRowManagement(id: chat.id, browser: browser, device: device, refresh: refresh)
            )
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
              Button("取消归档", systemImage: "tray.and.arrow.up") { browser.organizing = chat }
                .tint(.indigo)
            }
            .disabled(browser.busy)
        }
        if browser.loading || browser.busy {
          ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
        } else if let cursor = browser.cursor, !cursor.isEmpty {
          Button("加载更多已归档会话") {
            Task { await browser.fetch(device, query, cursor: cursor) }
          }.frame(maxWidth: .infinity)
        }
      }
      .overlay {
        if browser.pages.isEmpty && !browser.loading && browser.error == nil && browser.cursor == ""
        {
          ContentUnavailableView(
            query.term.isEmpty ? "暂无已归档会话" : "没有匹配的会话",
            systemImage: query.term.isEmpty ? "archivebox" : "magnifyingglass")
        }
      }
      .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
      .searchable(
        text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索归档会话"
      )
      .task(id: query) { await browser.begin(query, device) }
      .refreshable { await browser.begin(query, device) }
    }
    .interactiveDismissDisabled(browser.busy)
    .modexPage()
  }

  private func row(_ chat: Snapshot.Chat) -> some View {
    let project = snapshot.projects.first { $0.id == chat.project }
    return HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 4) {
        Text(chat.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
        HStack(spacing: 6) {
          Text(
            chat.project.isEmpty
              ? (snapshot.projectsPartial == true ? "未确认项目" : "独立会话") : project?.name ?? "未归属项目"
          )
          .fontDesign(chat.project.isEmpty ? .default : .monospaced).lineLimit(1)
          if let updated = chat.updated, updated > 0 {
            Text("·")
            Text(Date(timeIntervalSince1970: Double(updated)), style: .relative).lineLimit(1)
          }
        }.font(.system(size: 12)).foregroundStyle(.secondary)
      }
      Spacer(minLength: 8)
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        browser.organizing = chat
      } label: {
        Text("取消归档").font(.system(size: 12, weight: .medium))
          .padding(.horizontal, 10).padding(.vertical, 5)
          .background(Color(uiColor: .secondarySystemFill), in: Capsule())
      }.buttonStyle(.borderless).accessibilityIdentifier("archive.restore")
    }.padding(.vertical, 3)
  }
}
