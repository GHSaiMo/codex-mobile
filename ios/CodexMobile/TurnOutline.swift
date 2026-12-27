// Adapted from Multigravity's ConversationNavigatorSheet. See ../Multigravity-LICENSE.txt.
import SwiftUI

struct OutlineRow: Codable, Identifiable, Equatable {
  let id, status: String
  let startedAt: Int
  let prompt, reply: String
  init(_ turn: ChatTurn) {
    id = turn.id
    status = turn.status
    startedAt = turn.startedAt
    let user = turn.items.first { $0.role == "user" }
    prompt =
      user?.text.isEmpty == false
      ? user!.text : (user?.images?.isEmpty == false ? String(localized: "[图片]") : "")
    reply =
      turn.items.last { $0.role == "assistant" || $0.role == "plan" }?.text ?? ""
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
  var turnCount: Int { (earlier?.count ?? 0) + transcript.turnIDs.count }
  func turnLabel(at id: String?) -> String {
    let ids = transcript.turnIDs
    guard knownTotal else { return String(localized: "最近 \(ids.count) 轮") }
    let position = id.flatMap { key in ids.firstIndex(of: key) }.map {
      $0 + 1 + (earlier?.count ?? 0)
    }
    return String(localized: "第 \(position ?? turnCount)/\(turnCount) 轮")
  }
}

struct TurnNavigator: View {
  @ObservedObject var chat: Conversation
  let current: String?
  let select: (String) -> Void
  @State private var search = ""

  private func cleanPreview(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    let plain = MarkdownPlainText.convert(trimmed)
    var text = plain.isEmpty ? trimmed : plain
    // Gateway outline summaries flatten newlines, so inline markdown links or
    // mid-line heading/bold markers may survive block parsing.
    text = text.replacingOccurrences(
      of: #"\[([^\]\r\n]+)\]\([^)\r\n]+\)"#, with: "$1", options: .regularExpression)
    text = text.replacingOccurrences(
      of: #"(?:^|\s)#{1,6}\s+"#, with: " ", options: .regularExpression)
    text = text.replacingOccurrences(of: "**", with: "")
    text = text.replacingOccurrences(of: "__", with: "")
    return text.components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .joined(separator: " ")
      .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func highlightedSnippet(_ source: String, query: String) -> AttributedString {
    let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedQuery.isEmpty else { return AttributedString(source) }

    // Center snippet around first match when source is long
    var display = source
    if source.count > 120,
      let firstRange = source.range(of: trimmedQuery, options: .caseInsensitive)
    {
      let startDist = source.distance(from: source.startIndex, to: firstRange.lowerBound)
      if startDist > 36 {
        let snippetStart = source.index(firstRange.lowerBound, offsetBy: -24, limitedBy: source.startIndex) ?? source.startIndex
        display = "…" + String(source[snippetStart...])
      }
    }

    var attributed = AttributedString(display)
    var searchStart = attributed.startIndex
    while searchStart < attributed.endIndex,
      let match = attributed[searchStart..<attributed.endIndex].range(
        of: trimmedQuery, options: .caseInsensitive)
    {
      attributed[match].backgroundColor = Color.orange.opacity(0.28)
      attributed[match].foregroundColor = .primary
      attributed[match].inlinePresentationIntent = .stronglyEmphasized
      searchStart = match.upperBound
    }
    return attributed
  }

  var body: some View {
    let turns = (chat.earlier ?? []) + chat.turns.map(OutlineRow.init)
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    let matches = turns.indices.filter { idx in
      let row = turns[idx]
      return query.isEmpty || row.prompt.localizedCaseInsensitiveContains(query)
        || row.reply.localizedCaseInsensitiveContains(query)
        || chat.turns.first(where: { $0.id == row.id })?.items.contains(where: {
          $0.text.localizedCaseInsensitiveContains(query)
        }) == true
    }
    NavigationStack {
      VStack(spacing: 0) {
        HStack(spacing: 8) {
          Image(systemName: "magnifyingglass")
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(.secondary)
          TextField("搜索问题和回复", text: $search)
            .font(.system(size: 15))
            .autocorrectionDisabled()
            .submitLabel(.search)
          if !search.isEmpty {
            Button {
              search = ""
            } label: {
              Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.secondary)
            }.buttonStyle(.plain)
          }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(
          Color(uiColor: .secondarySystemBackground),
          in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
        Divider().opacity(0.4)

        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
              if !chat.knownTotal {
                HStack(spacing: 8) {
                  Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.orange)
                  Text(query.isEmpty ? "尚有更早轮次未载入" : "搜索仅覆盖已载入轮次")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                  Spacer()
                  Button("加载更早") { Task { await chat.loadOlder() } }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.indigo)
                    .disabled(chat.paging)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                  Color.orange.opacity(0.09),
                  in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.bottom, 8)
              }
              if matches.isEmpty { ContentUnavailableView.search(text: search) }
              ForEach(matches, id: \.self) { index in
                let turn = turns[index]
                Button {
                  select(turn.id)
                } label: {
                  row(
                    turn, index: index, first: index == matches.first, last: index == matches.last,
                    query: query)
                }.buttonStyle(.plain).id(turn.id).accessibilityIdentifier("outline.\(index+1)")
              }
            }.padding(.horizontal, 16).padding(.vertical, 10)
          }
          .defaultScrollAnchor(.bottom)
          .onAppear { if let current { proxy.scrollTo(current, anchor: .center) } }
        }
      }
      .safeAreaInset(edge: .bottom) {
        HStack {
          Button {
            if let first = turns.first { select(first.id) }
          } label: {
            Label("跳到开头", systemImage: "arrow.up.to.line")
          }
          .foregroundStyle(.indigo)
          .accessibilityIdentifier("outline.first").disabled(!chat.knownTotal || turns.isEmpty)
          Spacer()
          Text(query.isEmpty ? "\(turns.count) 轮" : "\(matches.count) 个结果")
            .font(.footnote.weight(.medium))
            .monospacedDigit()
            .foregroundStyle(.secondary)
          Spacer()
          Button {
            select("bottom")
          } label: {
            Label("跳到最新", systemImage: "arrow.down.to.line")
          }
          .foregroundStyle(.indigo)
          .accessibilityIdentifier("outline.last")
        }.font(.subheadline.weight(.medium)).padding(.horizontal, 20).padding(.vertical, 12)
          .background(.bar)
      }
      .navigationTitle("对话大纲与步骤导轨").navigationBarTitleDisplayMode(.inline)
    }.modexPage()
  }

  private func roleBadge(_ label: LocalizedStringKey, color: Color) -> some View {
    Text(label)
      .font(.system(size: 9.5, weight: .bold))
      .foregroundStyle(color)
      .padding(.horizontal, 5.5)
      .padding(.vertical, 1.5)
      .background(color.opacity(0.13), in: Capsule())
      .fixedSize()
  }

  private func row(_ turn: OutlineRow, index: Int, first: Bool, last: Bool, query: String) -> some View {
    let selected = turn.id == current
    let promptText = cleanPreview(turn.prompt)
    let replyText = cleanPreview(turn.reply)
    let promptDisplay = promptText.isEmpty ? String(localized: "任务") : promptText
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
          Image(systemName: "chevron.right").foregroundStyle(.secondary.opacity(0.6))
        }.font(.caption2)

        HStack(alignment: .top, spacing: 6) {
          roleBadge("提问", color: .indigo)
          Text(highlightedSnippet(promptDisplay, query: query))
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.primary)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        if !replyText.isEmpty {
          HStack(alignment: .top, spacing: 6) {
            roleBadge("回复", color: .teal)
            Text(highlightedSnippet(replyText, query: query))
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(2)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
        }
      }.padding(13).background(
        selected ? Color.indigo.opacity(0.09) : Color(uiColor: .secondarySystemBackground),
        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .stroke(selected ? Color.indigo.opacity(0.28) : Color.primary.opacity(0.05), lineWidth: 0.6)
      )
      .padding(.vertical, 6)
    }.fixedSize(horizontal: false, vertical: true).contentShape(Rectangle())
  }
}
