// Adapted from Multigravity's ChatActivityFloatingHubView. See ../Multigravity-LICENSE.txt.
import SwiftUI

struct ConversationHub: View {
  @ObservedObject var chat: Conversation
  let full: Bool
  let close: () -> Void
  let settings: () -> Void
  let open: (ComposerAction) -> Void
  let read: (ReadingTarget) -> Void

  private var recent: [ChatItem] {
    chat.turns.reversed().filter { $0.status == "completed" }.compactMap {
      $0.items.last(where: { $0.role == "assistant" })
    }
  }

  var body: some View {
    let replies = recent
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Text("概览").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
        Spacer()
        Label(full ? "全部对话" : "当前对话", systemImage: "lock.shield")
          .font(.system(size: 11.5, weight: .medium)).foregroundStyle(.secondary)
        Button(action: close) {
          Image(systemName: "chevron.up").font(.system(size: 11, weight: .bold)).foregroundStyle(
            .secondary
          )
          .frame(width: 24, height: 24).background(
            Color(uiColor: .tertiarySystemFill), in: Circle())
        }.buttonStyle(.plain).accessibilityLabel("收起概览")
      }.padding(.horizontal, 14).padding(.top, 11).padding(.bottom, 9)
      Divider().opacity(0.35)
      ScrollView {
        VStack(alignment: .leading, spacing: 2) {
          row(
            "对话导航", "list.bullet",
            detail: chat.turns.isEmpty ? nil : chat.turnLabel(at: chat.turns.last?.id)
          ) { open(.search) }
          if chat.canReadChanges || chat.canSearchFiles {
            row(chat.canReadChanges ? "工作区改动与搜索" : "项目文件", "folder") { open(.changes) }
          }
          row("任务与记忆", "terminal") { open(.tasks) }
          if full { row("技能、插件与 MCP", "puzzlepiece.extension") { open(.skills) } }
          row("上下文用量", "gauge.with.dots.needle.67percent", detail: chat.usage?.label) {
            open(.compact)
          }
          row("设置", "gearshape") {
            close()
            settings()
          }.accessibilityIdentifier("chat.hub.settings")
          if let last = replies.first {
            Divider().padding(.vertical, 4)
            row("查看与分享最新回复", "doc.richtext") { read(.reply(last)) }
            row("分享长图", "photo.badge.plus") { read(.image(last)) }
            let files = documents(in: replies)
            if !files.isEmpty {
              Text("最近文档").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(
                .top, 10
              ).padding(.horizontal, 6)
              ForEach(files) { ref in
                row(ref.title, ref.icon) { read(.link(ref)) }
              }
            }
          }
        }.padding(.horizontal, 8).padding(.vertical, 6)
      }.scrollBounceBehavior(.basedOnSize).frame(maxHeight: 436)
    }
    .frame(maxWidth: 326, maxHeight: 488, alignment: .top)
    .fixedSize(horizontal: false, vertical: true)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 20).stroke(.secondary.opacity(0.18), lineWidth: 0.6))
    .shadow(color: .black.opacity(0.13), radius: 14, y: 6).padding(.horizontal, 14).padding(.top, 6)
  }
  private func documents(in replies: [ChatItem]) -> [DocumentReference] {
    var seen = Set<String>()
    return Array(
      replies.prefix(12).flatMap { DocumentReference.links(in: $0.text) }.filter {
        seen.insert($0.path).inserted
      }.prefix(6))
  }
  private func row(
    _ title: String, _ icon: String, detail: String? = nil, action: @escaping () -> Void
  ) -> some View {
    Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      action()
    } label: {
      HStack(spacing: 10) {
        Image(systemName: icon).font(.system(size: 14)).foregroundStyle(.indigo).frame(width: 20)
        Text(verbatim: title).font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(
          .middle)
        Spacer(minLength: 4)
        if let detail { Text(detail).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
          .foregroundStyle(.tertiary)
      }.padding(.horizontal, 8).frame(minHeight: 40).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
}
