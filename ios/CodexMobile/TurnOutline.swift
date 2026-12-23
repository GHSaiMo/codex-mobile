// Adapted from Multigravity's ConversationNavigatorSheet. See ../Multigravity-LICENSE.txt.
import SwiftUI

struct OutlineRow: Decodable, Identifiable {
  let id, status: String
  let startedAt: Int
  let prompt, reply: String
  init(_ turn: ChatTurn) {
    id = turn.id
    status = turn.status
    startedAt = turn.startedAt
    let user = turn.items.first { $0.role == "user" }
    prompt =
      user?.text.isEmpty == false ? user!.text : (user?.images?.isEmpty == false ? "[图片]" : "")
    reply = turn.items.last { $0.role == "assistant" }?.text ?? ""
  }
}
struct OutlinePage: Decodable {
  let items: [OutlineRow]
  let cursor: String
}

extension Conversation {
  // The history and outline cursors both come from thread/turns/list.
  // Only retrieve summaries for turns which are not already in the transcript.
  func indexEarlierTurns() async {
    guard streaming, !denied, !cursor.isEmpty, let anchor = turns.first?.id else { return }
    var token = cursor
    var collected: [OutlineRow] = []
    var visited = Set<String>()
    var ids = Set<String>()
    do {
      while !token.isEmpty, visited.count < 32, visited.insert(token).inserted {
        let page = try await API.fetch(
          OutlinePage.self, device, API.path("outline", ["thread": chat.id, "cursor": token]))
        guard !Task.isCancelled, streaming, !denied else { return }
        collected += page.items.filter { ids.insert($0.id).inserted }
        token = page.cursor
      }
      guard token.isEmpty, turns.first?.id == anchor, !denied, !Task.isCancelled else { return }
      earlier = collected.reversed().filter { row in !turns.contains { $0.id == row.id } }
    } catch {
      // Older gateways can still page through complete messages.
    }
  }
  var knownTotal: Bool { cursor.isEmpty || earlier != nil }
  var turnCount: Int { (earlier?.count ?? 0) + turns.count }
  func turnLabel(at id: String?) -> String {
    guard knownTotal else { return "最近 \(turns.count) 轮" }
    let position = id.flatMap { key in turns.firstIndex { $0.id == key } }.map {
      $0 + 1 + (earlier?.count ?? 0)
    }
    return "第 \(position ?? turnCount)/\(turnCount) 轮"
  }
}
struct TurnPositions: PreferenceKey {
  static var defaultValue: [String: CGFloat] { [:] }
  static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
    value.merge(nextValue(), uniquingKeysWith: { _, new in new })
  }
}

struct TurnNavigator: View {
  @ObservedObject var chat: Conversation
  let current: String?
  let select: (String) -> Void
  @State private var search = ""
  var body: some View {
    let turns = (chat.earlier ?? []) + chat.turns.map(OutlineRow.init)
    let matches = turns.indices.filter { idx in
      let row = turns[idx]
      return search.isEmpty || row.prompt.localizedCaseInsensitiveContains(search)
        || row.reply.localizedCaseInsensitiveContains(search)
        || chat.turns.first(where: { $0.id == row.id })?.items.contains(where: {
          $0.text.localizedCaseInsensitiveContains(search)
        }) == true
    }
    NavigationStack {
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            if !chat.knownTotal {
              Button("加载更早的消息") { Task { await chat.loadOlder() } }.disabled(chat.paging).padding()
            }
            if matches.isEmpty { ContentUnavailableView.search(text: search) }
            ForEach(matches, id: \.self) { index in
              let turn = turns[index]
              Button {
                select(turn.id)
              } label: {
                row(turn, index: index, first: index == matches.first, last: index == matches.last)
              }.buttonStyle(.plain).id(turn.id).accessibilityIdentifier("outline.\(index+1)")
            }
          }.padding(.horizontal, 16).padding(.vertical, 10)
        }
        .onAppear { if let current { proxy.scrollTo(current, anchor: .center) } }
      }
      .safeAreaInset(edge: .bottom) {
        HStack {
          Button("跳到开头", systemImage: "arrow.up.to.line") {
            if let first = turns.first { select(first.id) }
          }.accessibilityIdentifier("outline.first").disabled(!chat.knownTotal || turns.isEmpty)
          Spacer()
          Text(search.isEmpty ? "\(turns.count) 轮" : "\(matches.count) 个结果").foregroundStyle(
            .secondary)
          Spacer()
          Button("跳到最新", systemImage: "arrow.down.to.line") { select("bottom") }
            .accessibilityIdentifier("outline.last")
        }.font(.subheadline.weight(.medium)).padding(.horizontal, 20).padding(.vertical, 12)
          .background(.bar)
      }
      .navigationTitle("对话大纲与步骤导轨").navigationBarTitleDisplayMode(.inline)
      .searchable(
        text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索问题和回复")
    }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
  }
  private func row(_ turn: OutlineRow, index: Int, first: Bool, last: Bool) -> some View {
    let selected = turn.id == current
    return HStack(alignment: .top, spacing: 12) {
      VStack(spacing: 0) {
        Rectangle().fill(first ? Color.clear : Color.indigo.opacity(0.22)).frame(
          width: 2, height: 22)
        Circle().fill(selected ? Color.indigo : Color(uiColor: .systemBackground)).frame(
          width: 10, height: 10
        )
        .overlay(Circle().stroke(.indigo.opacity(selected ? 1 : 0.5), lineWidth: 2))
        .background(Circle().fill(.indigo.opacity(selected ? 0.14 : 0)).padding(-5))
        Rectangle().fill(last ? Color.clear : Color.indigo.opacity(0.22)).frame(width: 2)
      }.frame(width: 18)
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Text(chat.knownTotal ? "第 \(index+1) 轮" : "倒数第 \(chat.turnCount-index) 轮")
            .foregroundStyle(.indigo).font(.caption.bold())
          if turn.startedAt > 0 {
            Text(Date(timeIntervalSince1970: Double(turn.startedAt)), style: .time).foregroundStyle(
              .secondary)
          }
          Spacer()
          if turn.status == "inProgress" {
            Text("运行中").foregroundStyle(.green)
          } else if turn.status == "interrupted" {
            Text("已中断").foregroundStyle(.secondary)
          } else if turn.status == "failed" {
            Text("失败").foregroundStyle(.orange)
          }
          if selected { Text("当前位置").foregroundStyle(.indigo) }
          Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }.font(.caption2)
        Text(turn.prompt.isEmpty ? "任务" : turn.prompt).font(.subheadline.weight(.medium)).lineLimit(
          2)
        if !turn.reply.isEmpty {
          Text(turn.reply).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
      }.padding(13).background(
        selected ? Color.indigo.opacity(0.09) : Color(uiColor: .secondarySystemBackground),
        in: RoundedRectangle(cornerRadius: 14)
      )
      .padding(.vertical, 6)
    }.fixedSize(horizontal: false, vertical: true).contentShape(Rectangle())
  }
}
