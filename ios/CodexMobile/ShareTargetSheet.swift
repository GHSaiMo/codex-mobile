// Adapted from Multigravity's ShareTargetSheet. See ../Multigravity-LICENSE.txt.
import SwiftUI

/// "投递到…" destination sheet shown when files (including WeChat `.zip` archives), links,
/// or text are shared into Modex from outside.
/// Content is never auto-sent: selecting a destination opens or focuses that conversation and
/// attaches files to its composer (and inserts text into the draft box) for user review.
struct ShareTargetSheet: View {
  @Bindable var inbox: ShareInbox
  let snapshot: Snapshot?
  let currentConversationId: String?
  let onSelectProject: (Snapshot.Project) -> Void
  let onSelectConversation: (Snapshot.Chat) -> Void

  private enum Tab: Hashable { case new, existing }
  @State private var tab: Tab
  @State private var query = ""
  @ObservedObject private var aliases = WorkspaceAliasStore.shared

  init(
    inbox: ShareInbox,
    snapshot: Snapshot?,
    currentConversationId: String?,
    onSelectProject: @escaping (Snapshot.Project) -> Void,
    onSelectConversation: @escaping (Snapshot.Chat) -> Void
  ) {
    self.inbox = inbox
    self.snapshot = snapshot
    self.currentConversationId = currentConversationId
    self.onSelectProject = onSelectProject
    self.onSelectConversation = onSelectConversation
    let canCreateNew = snapshot?.full == true
    _tab = State(
      initialValue: (!canCreateNew || currentConversationId != nil) ? .existing : .new
    )
  }

  private var canCreateNew: Bool { snapshot?.full == true }
  private var deliverableCount: Int { inbox.files.filter(\.isDeliverable).count }
  private var hasSharedText: Bool { !(inbox.sharedText?.isEmpty ?? true) }
  private var hasDeliverable: Bool { deliverableCount > 0 || hasSharedText }

  private var navigationTitleText: String {
    if deliverableCount > 0 && hasSharedText {
      return String(localized: "投递文本与 \(deliverableCount) 个文件到…")
    }
    if hasSharedText {
      return String(localized: "投递分享文本到…")
    }
    return String(localized: "投递 \(deliverableCount) 个文件到…")
  }

  private var projects: [Snapshot.Project] {
    (snapshot?.projects ?? []).filter { $0.unavailable != true }
  }

  private func projectName(for chat: Snapshot.Chat) -> String {
    guard !chat.project.isEmpty else { return String(localized: "独立会话") }
    if let p = snapshot?.projects.first(where: { $0.id == chat.project }) {
      return p.name
    }
    return String(localized: "未归属项目")
  }

  private var permittedConversations: [Snapshot.Chat] {
    guard let snapshot else { return [] }
    return snapshot.chats.filter { $0.isArchived != true && snapshot.permits($0) }
  }

  private var filteredConversations: [Snapshot.Chat] {
    let q = query.trimmingCharacters(in: .whitespaces).lowercased()
    return permittedConversations
      .filter { $0.id != currentConversationId }
      .filter {
        q.isEmpty
          || $0.title.lowercased().contains(q)
          || projectName(for: $0).lowercased().contains(q)
      }
      .sorted { a, b in
        if a.active != b.active { return a.active }
        return (a.updated ?? 0) > (b.updated ?? 0)
      }
      .prefix(50)
      .map { $0 }
  }

  var body: some View {
    let _ = aliases.revision
    NavigationStack {
      VStack(spacing: 0) {
        if let text = inbox.sharedText, !text.isEmpty {
          sharedTextCard(text)
        }
        if !inbox.files.isEmpty {
          fileList
        }

        if canCreateNew {
          Picker("", selection: $tab) {
            Text("新对话").tag(Tab.new)
            Text("现有对话").tag(Tab.existing)
          }
          .pickerStyle(.segmented)
          .padding(.horizontal, 16)
          .padding(.vertical, 10)
        } else {
          HStack(spacing: 6) {
            Image(systemName: "lock.fill")
              .font(.system(size: 11.5))
              .foregroundStyle(.secondary)
            Text("请更新电脑上的 Modex 网关以支持新建对话，或直接投递至现有会话")
              .font(.system(size: 12))
              .foregroundStyle(.secondary)
            Spacer()
          }
          .padding(.horizontal, 16)
          .padding(.vertical, 10)
        }

        if !hasDeliverable {
          Text("没有可投递的内容")
            .font(.system(size: 13.5))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if snapshot == nil {
          VStack(spacing: 10) {
            ProgressView()
            Text("正在同步会话与工作区…")
              .font(.system(size: 13))
              .foregroundStyle(.secondary)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if tab == .new && canCreateNew {
          newConversationList
        } else {
          existingConversationList
        }
      }
      .navigationTitle(navigationTitleText)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("全部丢弃", role: .destructive) { inbox.discardAll() }
            .font(.system(size: 14))
        }
      }
    }
    .presentationDetents([.large])
    .presentationDragIndicator(.visible)
  }

  private func sharedTextCard(_ text: String) -> some View {
    let containsURL =
      text.localizedCaseInsensitiveContains("http://")
      || text.localizedCaseInsensitiveContains("https://")
    return HStack(spacing: 12) {
      Image(systemName: containsURL ? "link" : "text.quote")
        .font(.system(size: 16, weight: .semibold))
        .foregroundStyle(.indigo)
        .frame(width: 40, height: 40)
        .background(Color.indigo.opacity(0.14))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
      Text(text)
        .font(.system(size: 14))
        .foregroundStyle(.primary)
        .lineLimit(3)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button {
        inbox.clearText()
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.secondary)
          .frame(width: 32, height: 32)
      }
      .accessibilityLabel("移除文本")
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
    .background(Color(uiColor: .secondarySystemBackground))
    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    .padding(.horizontal, 16)
    .padding(.top, 8)
  }

  @ViewBuilder
  private var fileList: some View {
    let maxInlineCount = hasSharedText ? 2 : 3
    if inbox.files.count <= maxInlineCount {
      fileRows
    } else {
      ScrollView { fileRows }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: hasSharedText ? 220 : 300)
    }
  }

  private var fileRows: some View {
    VStack(spacing: 10) {
      ForEach(inbox.files) { f in
        HStack(spacing: 14) {
          FileTypeBadge(fileName: f.name, size: 52)
          VStack(alignment: .leading, spacing: 4) {
            Text(f.name)
              .font(.system(size: 15, weight: .medium))
              .lineLimit(2)
            Text(
              f.rejectReason
                ?? (AttachmentRules.isWeChatChatArchive(f.name)
                  ? String(localized: "微信聊天记录 · \(AttachmentRules.formatFileSize(f.size))")
                  : AttachmentRules.formatFileSize(f.size))
            )
            .font(.system(size: 12))
            .foregroundStyle(f.rejectReason == nil ? Color.secondary : Color.red)
            .lineLimit(2)
          }
          Spacer(minLength: 4)
          Button {
            inbox.remove(f.id)
          } label: {
            Image(systemName: "xmark")
              .font(.system(size: 12, weight: .semibold))
              .foregroundStyle(.secondary)
              .frame(width: 32, height: 32)
          }
          .accessibilityLabel("移除文件")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
      }
    }
    .padding(.horizontal, 16)
    .padding(.top, 8)
  }

  private var newConversationList: some View {
    ScrollView {
      LazyVStack(spacing: 8) {
        targetRow(
          icon: "bubble.left.and.bubble.right.fill",
          title: String(localized: "独立会话"),
          subtitle: String(localized: "不关联任何工作区"),
          tint: .indigo
        ) {
          onSelectProject(.independent)
        }
        ForEach(projects) { p in
          let remark = aliases.alias(for: p.id)
          targetRow(
            icon: "folder.fill",
            title: remark?.isEmpty == false ? "\(p.name) · \(remark!)" : p.name,
            subtitle: String(localized: "在此工作区开始新会话"),
            tint: .blue
          ) {
            onSelectProject(p)
          }
        }
      }
      .padding(16)
    }
  }

  private var existingConversationList: some View {
    VStack(spacing: 0) {
      HStack {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索会话或工作区", text: $query)
          .textFieldStyle(.plain)
        if !query.isEmpty {
          Button {
            query = ""
          } label: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
          }
        }
      }
      .padding(10)
      .background(Color(uiColor: .secondarySystemBackground))
      .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
      .padding(.horizontal, 16)

      ScrollView {
        LazyVStack(spacing: 8) {
          if let cid = currentConversationId, query.isEmpty,
            let current = permittedConversations.first(where: { $0.id == cid })
          {
            targetRow(
              icon: "bubble.left.fill",
              title: String(localized: "当前对话"),
              subtitle: current.title,
              tint: .green
            ) {
              onSelectConversation(current)
            }
          }
          ForEach(filteredConversations) { c in
            targetRow(
              icon: "bubble.left",
              title: c.title,
              subtitle: [
                projectName(for: c),
                c.active ? String(localized: "运行中") : nil,
              ].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
              tint: .indigo
            ) {
              onSelectConversation(c)
            }
          }
          if filteredConversations.isEmpty && currentConversationId == nil {
            Text("暂无匹配的会话")
              .font(.system(size: 13))
              .foregroundStyle(.secondary)
              .padding(.top, 24)
          }
        }
        .padding(16)
      }
    }
  }

  private func targetRow(
    icon: String, title: String, subtitle: String, tint: Color, action: @escaping () -> Void
  ) -> some View {
    Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      action()
    } label: {
      HStack(spacing: 14) {
        Image(systemName: icon)
          .font(.system(size: 15.5, weight: .semibold))
          .foregroundStyle(tint)
          .frame(width: 38, height: 38)
          .background(tint.opacity(0.14), in: Circle())
        VStack(alignment: .leading, spacing: 2) {
          Text(title)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
          if !subtitle.isEmpty {
            Text(subtitle)
              .font(.system(size: 12))
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
        Spacer()
        Image(systemName: "chevron.right")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.tertiary)
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 11)
      .background(Color(uiColor: .secondarySystemBackground))
      .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
    .buttonStyle(.plain)
  }
}

/// Floating pill shown on the conversation list when the user dismissed `ShareTargetSheet`
/// without discarding staged files/text.
struct SharePendingDeliveryPill: View {
  let fileCount: Int
  let hasSharedText: Bool
  let onTap: () -> Void

  private var label: String {
    if fileCount > 0 && hasSharedText {
      return String(localized: "文本与 \(fileCount) 个文件待投递 · 选择去向")
    }
    if hasSharedText {
      return String(localized: "分享文本待投递 · 选择去向")
    }
    return String(localized: "\(fileCount) 个文件待投递 · 选择去向")
  }

  var body: some View {
    Button(action: onTap) {
      HStack(spacing: 7) {
        Image(systemName: "paperclip")
          .font(.system(size: 13, weight: .semibold))
        Text(label)
          .font(.system(size: 13.5, weight: .semibold))
          .lineLimit(1)
      }
      .foregroundStyle(.white)
      .padding(.horizontal, 16)
      .padding(.vertical, 10)
      .background(Color.indigo, in: Capsule())
      .shadow(color: Color.indigo.opacity(0.32), radius: 10, x: 0, y: 4)
    }
    .buttonStyle(.plain)
    .padding(.bottom, 74)
  }
}
