// Adapted from Multigravity's ArchivedConversationsModalSheet. See ../Multigravity-LICENSE.txt.
import SwiftUI

struct ArchiveSheet: View {
  @Environment(\.dismiss) private var dismiss
  let device: Device
  let snapshot: Snapshot
  let refresh: () async -> Void
  let onOpen: (Snapshot.Chat) -> Void
  @StateObject private var browser = ChatBrowser()
  @State private var search = ""
  @State private var pendingDelete: Snapshot.Chat?

  private var query: ChatQuery {
    .init(
      term: search.trimmingCharacters(in: .whitespacesAndNewlines),
      archived: true,
      full: snapshot.full,
      partialProjects: snapshot.projectsPartial == true
    )
  }

  private var title: String {
    if query.term.isEmpty, let serverTotal = snapshot.archivedCount {
      let displayTotal = max(serverTotal, browser.pages.count)
      if displayTotal > 0 {
        let more = (browser.cursor ?? "").isEmpty ? "" : "+"
        return String(localized: "已归档会话 (\(displayTotal)\(more))")
      }
      return String(localized: "已归档会话")
    }
    guard !browser.pages.isEmpty else { return String(localized: "已归档会话") }
    let more = (browser.cursor ?? "").isEmpty ? "" : "+"
    return String(localized: "已归档会话 (\(browser.pages.count)\(more))")
  }

  var body: some View {
    NavigationStack {
      Group {
        if browser.loading && browser.pages.isEmpty {
          VStack(spacing: 12) {
            ProgressView()
            Text("正在加载归档会话…")
              .font(.subheadline)
              .foregroundStyle(.secondary)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(Color(uiColor: .systemGroupedBackground))
        } else if let error = browser.error, browser.pages.isEmpty {
          ContentUnavailableView {
            Label("加载归档会话失败", systemImage: "exclamationmark.triangle")
          } description: {
            Text(error)
          } actions: {
            Button("重试") {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              Task { await browser.begin(query, device) }
            }
            .buttonStyle(.borderedProminent)
            .disabled(browser.loading || browser.busy)
          }
          .background(Color(uiColor: .systemGroupedBackground))
        } else if browser.pages.isEmpty && !browser.loading {
          ContentUnavailableView(
            query.term.isEmpty ? "暂无归档会话" : "未找到匹配的归档会话",
            systemImage: query.term.isEmpty ? "archivebox" : "magnifyingglass",
            description: Text(
              query.term.isEmpty
                ? "归档后的会话会收纳在这里，随时可一键恢复到主列表。"
                : "尝试更换关键词，或清空搜索查看全部已归档会话。"
            )
          )
          .background(Color(uiColor: .systemGroupedBackground))
        } else {
          List {
            if let error = browser.error {
              HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                  .foregroundStyle(.orange)
                Text(error)
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .lineLimit(2)
                Spacer(minLength: 4)
                Button("重试") {
                  UIImpactFeedbackGenerator(style: .light).impactOccurred()
                  Task { await browser.begin(query, device) }
                }
                .font(.caption.weight(.semibold))
                .disabled(browser.loading || browser.busy)
              }
            }

            ForEach(browser.pages) { chat in
              Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                var archivedChat = chat
                archivedChat.isArchived = true
                onOpen(archivedChat)
              } label: {
                row(chat)
              }
              .buttonStyle(.plain)
              .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button(role: .destructive) {
                  pendingDelete = chat
                } label: {
                  Label("删除", systemImage: "trash")
                }
                .accessibilityIdentifier("archive.delete")

                Button {
                  unarchiveImmediately(chat)
                } label: {
                  Label("取消归档", systemImage: "tray.and.arrow.up")
                }
                .tint(.indigo)
                .accessibilityIdentifier("archive.unarchive")
              }
              .contextMenu {
                Button {
                  unarchiveImmediately(chat)
                } label: {
                  Label("取消归档", systemImage: "tray.and.arrow.up")
                }
                Button {
                  UIPasteboard.general.string = chat.id
                  CopiedHUD.show(String(localized: "已复制会话 ID"))
                } label: {
                  Label("复制会话 ID", systemImage: "doc.on.doc")
                }
                Button(role: .destructive) {
                  pendingDelete = chat
                } label: {
                  Label("删除", systemImage: "trash")
                }
              }
              .disabled(browser.busy)
            }

            if browser.loading || browser.busy || !(browser.cursor ?? "").isEmpty {
              HStack {
                Spacer()
                if browser.loading || browser.busy {
                  ProgressView()
                    .controlSize(.small)
                } else if let cursor = browser.cursor, !cursor.isEmpty {
                  Button {
                    Task { await browser.fetch(device, query, cursor: cursor) }
                  } label: {
                    Text("加载更多已归档会话")
                      .font(.system(size: 12.5, weight: .medium))
                      .foregroundStyle(.secondary)
                  }
                  .buttonStyle(.plain)
                  .onAppear {
                    Task { await browser.fetch(device, query, cursor: cursor) }
                  }
                }
                Spacer()
              }
              .listRowSeparator(.hidden)
              .listRowBackground(Color.clear)
            }
          }
          .listStyle(.insetGrouped)
          .refreshable { await browser.begin(query, device) }
        }
      }
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .searchable(
        text: $search,
        placement: .navigationBarDrawer(displayMode: .always),
        prompt: "搜索归档会话"
      )
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("完成") {
            dismiss()
          }
          .fontWeight(.semibold)
          .accessibilityIdentifier("archive.done")
        }
      }
      .task(id: query) { await browser.begin(query, device) }
      .confirmationDialog(
        "确定永久删除此归档会话吗？\n此操作将永久删除会话记录且无法撤销。",
        isPresented: Binding(
          get: { pendingDelete != nil },
          set: { if !$0 { pendingDelete = nil } }
        ),
        titleVisibility: .visible,
        presenting: pendingDelete
      ) { chat in
        Button("删除", role: .destructive) {
          pendingDelete = nil
          Task {
            await browser.organize("delete", chat: chat, device: device, refresh: refresh)
          }
        }
        Button("取消", role: .cancel) {
          pendingDelete = nil
        }
      }
    }
    .interactiveDismissDisabled(browser.busy)
    .modexPage()
  }

  private func unarchiveImmediately(_ chat: Snapshot.Chat) {
    guard !browser.busy else { return }
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    Task {
      await browser.organize("unarchive", chat: chat, device: device, refresh: refresh)
    }
  }

  private func row(_ chat: Snapshot.Chat) -> some View {
    let project = snapshot.projects.first { $0.id == chat.project }
    return HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 4) {
        Text(chat.title)
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(.primary)
          .lineLimit(1)
        HStack(spacing: 6) {
          Text(
            chat.project.isEmpty
              ? (snapshot.projectsPartial == true
                ? String(localized: "未确认项目") : String(localized: "独立会话"))
              : project?.name ?? String(localized: "未归属项目")
          )
          .fontDesign(chat.project.isEmpty ? .default : .monospaced)
          .lineLimit(1)
          if let updated = chat.updated, updated > 0 {
            Text("·")
            Text(CompactRelativeTime.string(for: updated))
              .monospacedDigit()
              .lineLimit(1)
          }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
      }
      Spacer(minLength: 8)
      Button {
        unarchiveImmediately(chat)
      } label: {
        Text("取消归档")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.primary.opacity(0.82))
          .padding(.horizontal, 10)
          .padding(.vertical, 5)
          .background(Color(uiColor: .secondarySystemFill), in: Capsule())
      }
      .buttonStyle(.borderless)
      .disabled(browser.busy)
      .accessibilityIdentifier("archive.restore")
    }
    .padding(.vertical, 3)
    .contentShape(Rectangle())
  }
}
