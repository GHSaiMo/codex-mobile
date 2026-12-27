// Adapted from Multigravity's ChatActivityFloatingHubView. See ../Multigravity-LICENSE.txt.
import SwiftUI

struct ConversationHub: View {
  @ObservedObject var chat: Conversation
  let full: Bool
  let close: () -> Void
  let settings: () -> Void
  let open: (ComposerAction) -> Void
  let read: (ReadingTarget) -> Void
  var onNewSession: (() -> Void)? = nil
  @Environment(\.colorScheme) private var scheme
  @State private var stoppingTask: BackgroundTask?
  @State private var stoppingBusy = false

  private var recent: [(turnId: String, item: ChatItem)] {
    chat.turns.reversed().compactMap { turn in
      guard let item = turn.items.last(where: { ($0.role == "assistant" || $0.role == "plan") && !$0.text.isEmpty }) else {
        return nil
      }
      return (turn.id, item)
    }
  }

  var body: some View {
    let replies = recent
    let files = documents(in: replies.map(\.item))
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Text("概览")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(.secondary)
        Spacer()
        HStack(spacing: 4) {
          Image(systemName: chat.isArchived ? "archivebox" : "lock.shield")
            .font(.system(size: 10.5, weight: .medium))
          Text(chat.isArchived ? "已归档只读" : full ? "全部对话" : "当前对话")
            .font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(Color(uiColor: .tertiarySystemFill).opacity(0.8), in: Capsule())
        Button(action: close) {
          Image(systemName: "chevron.up")
            .font(.system(size: 10.5, weight: .bold))
            .foregroundStyle(.secondary)
            .frame(width: 26, height: 26)
            .background(Color(uiColor: .tertiarySystemFill), in: Circle())
        }.buttonStyle(.plain).accessibilityLabel("收起概览")
      }
      .padding(.horizontal, 14)
      .padding(.top, 11)
      .padding(.bottom, 9)

      Divider().opacity(0.45)

      ScrollView {
        VStack(alignment: .leading, spacing: 2) {
          // Embedded live background tasks section (matching MGY ChatActivityFloatingHubView)
          if !chat.liveTasks.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
              HStack(spacing: 6) {
                Circle().fill(Color.green).frame(width: 6.5, height: 6.5)
                Text("后台终端 (\(chat.liveTasks.count))")
                  .font(.system(size: 11.5, weight: .semibold))
                  .foregroundStyle(.secondary)
                Spacer()
                Button("全部") { open(.tasks) }
                  .font(.system(size: 11, weight: .semibold))
                  .foregroundStyle(.indigo)
                  .buttonStyle(.plain)
              }
              .padding(.horizontal, 8)

              ForEach(Array(chat.liveTasks.prefix(3).enumerated()), id: \.offset) { idx, task in
                liveTaskCard(task, index: idx)
              }
            }
            .padding(.vertical, 6)
            Divider().opacity(0.45).padding(.vertical, 4).padding(.horizontal, 6)
          }

          // Embedded live diff summary pill when changes exist
          if chat.canReadChanges && chat.liveDiffCount > 0 {
            Button {
              UIImpactFeedbackGenerator(style: .light).impactOccurred()
              open(.changes)
            } label: {
              HStack(spacing: 8) {
                Image(systemName: "doc.text.magnifyingglass")
                  .font(.system(size: 13.5, weight: .semibold))
                  .foregroundStyle(.indigo)
                  .frame(width: 22)
                Text("本会话改动 · \(chat.liveDiffCount) 项")
                  .font(.system(size: 13.5, weight: .semibold))
                  .foregroundStyle(.primary)
                  .lineLimit(1)
                Spacer(minLength: 4)
                HStack(spacing: 5) {
                  Text("+\(chat.liveDiffAdded)")
                    .foregroundStyle(.green)
                  Text("-\(chat.liveDiffRemoved)")
                    .foregroundStyle(.red)
                }
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                Image(systemName: "chevron.right")
                  .font(.system(size: 10.5, weight: .semibold))
                  .foregroundStyle(.secondary.opacity(0.7))
              }
              .padding(.horizontal, 10)
              .padding(.vertical, 9)
              .background(
                Color.indigo.opacity(scheme == .dark ? 0.14 : 0.08),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
              )
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
          }

          row(
            String(localized: "对话导航"), "list.bullet",
            detail: chat.turns.isEmpty ? nil : chat.turnLabel(at: chat.turns.last?.id)
          ) { open(.search) }
          if chat.canReadChanges || chat.canSearchFiles {
            row(
              chat.canReadChanges ? String(localized: "工作区改动与搜索") : String(localized: "项目文件"),
              "folder"
            ) { open(.changes) }
          }
          if !chat.isArchived {
            row(
              String(localized: "任务与记忆"), "terminal",
              badge: chat.activeTaskCount > 0
                ? String(localized: "\(chat.activeTaskCount) 个后台")
                : (chat.live ? String(localized: "运行中") : nil),
              badgeColor: .green
            ) { open(.tasks) }
          }
          if full && !chat.isArchived {
            row(String(localized: "技能、插件与 MCP"), "puzzlepiece.extension") { open(.skills) }
            if let onNewSession {
              row(String(localized: "在此工作区新开会话"), "plus.bubble") {
                close()
                onNewSession()
              }
            }
          }
          if !chat.isArchived {
            row(
              String(localized: "上下文用量"), "gauge.with.dots.needle.67percent",
              detail: chat.usage?.label
            ) {
              open(.compact)
            }
          }
          row(String(localized: "设置"), "gearshape") {
            close()
            settings()
          }.accessibilityIdentifier("chat.hub.settings")

          if let last = replies.first {
            Divider().opacity(0.45).padding(.vertical, 6).padding(.horizontal, 6)
            row(String(localized: "查看与分享最新回复"), "doc.richtext") { read(.reply(last.item)) }
            row(String(localized: "分享长图"), "photo.badge.plus") { read(.image(last.item, turnId: last.turnId)) }
          }
          if !files.isEmpty {
            Divider().opacity(0.45).padding(.vertical, 6).padding(.horizontal, 6)
            Text("最近文档")
              .font(.system(size: 11.5, weight: .semibold))
              .foregroundStyle(.secondary)
              .padding(.horizontal, 8)
              .padding(.top, 2)
              .padding(.bottom, 4)
            ForEach(files) { ref in
              row(ref.title, ref.icon) { read(.link(ref)) }
            }
          }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
      }
      .scrollBounceBehavior(.basedOnSize)
      .frame(maxHeight: 460)
    }
    .frame(width: 318, alignment: .topLeading)
    .background {
      ZStack {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
          .fill(.regularMaterial)
        RoundedRectangle(cornerRadius: 20, style: .continuous)
          .fill(Color(uiColor: .systemBackground).opacity(scheme == .dark ? 0.55 : 0.78))
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 20, style: .continuous)
        .stroke(Color.primary.opacity(scheme == .dark ? 0.14 : 0.08), lineWidth: 0.7)
    )
    .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.14), radius: 16, y: 6)
    .padding(.horizontal, 14)
    .padding(.top, 6)
    .task {
      await chat.refreshHubSummary()
    }
    .confirmationDialog(
      "停止此后台任务？",
      isPresented: Binding(get: { stoppingTask != nil }, set: { if !$0 { stoppingTask = nil } }),
      titleVisibility: .visible,
      presenting: stoppingTask
    ) { task in
      Button("停止任务", role: .destructive) {
        Task { await stopLiveTask(task) }
      }
      Button("取消", role: .cancel) {}
    } message: { task in
      Text(task.command ?? String(localized: "此后台终端将被终止。"))
    }
  }

  private func liveTaskCard(_ task: BackgroundTask, index: Int) -> some View {
    let cmd = task.command?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let label = cmd.isEmpty ? String(localized: "后台终端 \(index + 1)") : cmd
    return HStack(spacing: 8) {
      Image(systemName: "terminal.fill")
        .font(.system(size: 11.5, weight: .semibold))
        .foregroundStyle(.teal)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: label)
          .font(.system(size: 12, weight: .medium, design: .monospaced))
          .foregroundStyle(.primary)
          .lineLimit(1)
        if !task.tag.isEmpty {
          Text(task.tag)
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(.secondary)
        }
      }
      Spacer(minLength: 4)
      if task.version != nil && task.thread == chat.chat.id {
        Button {
          UIImpactFeedbackGenerator(style: .medium).impactOccurred()
          stoppingTask = task
        } label: {
          Image(systemName: "stop.circle.fill")
            .font(.system(size: 17))
            .foregroundStyle(.red.opacity(0.88))
        }
        .buttonStyle(.plain)
        .disabled(stoppingBusy)
        .accessibilityLabel("停止后台任务")
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 7)
    .background(
      Color(uiColor: .tertiarySystemFill).opacity(0.7),
      in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .padding(.horizontal, 4)
  }

  @MainActor
  private func stopLiveTask(_ task: BackgroundTask) async {
    guard !stoppingBusy, let id = task.id, let version = task.version else { return }
    stoppingBusy = true
    defer { stoppingBusy = false }
    _ = try? await API.mutate(
      chat.device,
      Mutation(kind: "stopTerminal", thread: chat.chat.id, entry: id, version: version))
    await chat.refreshHubSummary()
  }

  private func documents(in replies: [ChatItem]) -> [DocumentReference] {
    var seen = Set<String>()
    return Array(
      replies.prefix(12).flatMap { DocumentReference.links(in: $0.text) }.filter {
        seen.insert($0.path).inserted
      }.prefix(6))
  }

  private func row(
    _ title: String, _ icon: String, detail: String? = nil,
    badge: String? = nil, badgeColor: Color = .indigo,
    action: @escaping () -> Void
  ) -> some View {
    Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      action()
    } label: {
      HStack(spacing: 10) {
        Image(systemName: icon)
          .font(.system(size: 14, weight: .medium))
          .foregroundStyle(.indigo)
          .frame(width: 22)
        Text(verbatim: title)
          .font(.system(size: 14, weight: .medium))
          .foregroundStyle(.primary)
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer(minLength: 6)
        if let badge {
          Text(badge)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(badgeColor)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(badgeColor.opacity(0.14), in: Capsule())
            .fixedSize()
        }
        if let detail {
          Text(detail)
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(.secondary)
            .fixedSize()
        }
        Image(systemName: "chevron.right")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(.secondary.opacity(0.7))
      }
      .padding(.horizontal, 10)
      .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
      .contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
}
