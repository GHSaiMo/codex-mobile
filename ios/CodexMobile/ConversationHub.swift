// Adapted from Multigravity's ChatActivityFloatingHubView. See ../Multigravity-LICENSE.txt.
import SwiftUI

struct ConversationHub: View {
  @ObservedObject var chat: Conversation
  let full: Bool
  let close: () -> Void
  let settings: () -> Void
  let open: (ComposerAction) -> Void
  let read: (ReadingTarget) -> Void
  @Environment(\.colorScheme) private var scheme

  private var recent: [ChatItem] {
    chat.turns.reversed().compactMap { turn in
      turn.items.last(where: { $0.role == "assistant" && !$0.text.isEmpty })
    }
  }

  var body: some View {
    let replies = recent
    let files = documents(in: replies)
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Text("概览")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(.secondary)
        Spacer()
        HStack(spacing: 4) {
          Image(systemName: "lock.shield")
            .font(.system(size: 10.5, weight: .medium))
          Text(full ? "全部对话" : "当前对话")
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
          row(
            "对话导航", "list.bullet",
            detail: chat.turns.isEmpty ? nil : chat.turnLabel(at: chat.turns.last?.id)
          ) { open(.search) }
          if chat.canReadChanges || chat.canSearchFiles {
            row(chat.canReadChanges ? "工作区改动与搜索" : "项目文件", "folder") { open(.changes) }
          }
          row(
            "任务与记忆", "terminal",
            badge: chat.live ? "运行中" : nil,
            badgeColor: .green
          ) { open(.tasks) }
          if full {
            row("技能、插件与 MCP", "puzzlepiece.extension") { open(.skills) }
          }
          row("上下文用量", "gauge.with.dots.needle.67percent", detail: chat.usage?.label) {
            open(.compact)
          }
          row("设置", "gearshape") {
            close()
            settings()
          }.accessibilityIdentifier("chat.hub.settings")

          if let last = replies.first {
            Divider().opacity(0.45).padding(.vertical, 6).padding(.horizontal, 6)
            row("查看与分享最新回复", "doc.richtext") { read(.reply(last)) }
            row("分享长图", "photo.badge.plus") { read(.image(last)) }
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
      .frame(maxHeight: 430)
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
