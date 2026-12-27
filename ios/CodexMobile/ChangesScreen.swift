// Adapted from Multigravity for iOS. See ../Multigravity-LICENSE.txt.
import SwiftUI

struct ChangeReference: Identifiable {
  let turn, item: String
  var id: String { turn + "." + item }
}
struct PatchLine: Sendable, Equatable {
  let type, text: String
  let number: Int
}
struct PatchPreviewFile: Decodable, Identifiable, Sendable {
  let id = UUID()
  let key: String?
  let name, kind: String
  let moveTo: String?
  let truncated: Bool
  let diffLines: [PatchLine]
  let additions, deletions: Int
  var fileName: String { String((moveTo ?? name).split(separator: "/").last ?? "") }
  var fileUri: String {
    if let moveTo { return name + " → " + moveTo }
    return name
  }
  var actionType: String { moveTo == nil ? (kind == "add" ? "CREATE" : kind.uppercased()) : "MOVE" }
  enum CodingKeys: String, CodingKey { case key, name, moveTo, kind, truncated, diff }
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    key = try c.decodeIfPresent(String.self, forKey: .key)
    name = try c.decode(String.self, forKey: .name)
    kind = try c.decode(String.self, forKey: .kind)
    moveTo = try c.decodeIfPresent(String.self, forKey: .moveTo)
    truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
    let diff = try c.decode(String.self, forKey: .diff)
    diffLines = Self.lines(diff, kind: kind)
    additions = diffLines.filter { $0.type == "INSERT" }.count
    deletions = diffLines.filter { $0.type == "DELETE" }.count
  }
  // For add/delete Codex returns the file text. Updates contain unified diff hunks.
  static func lines(_ diff: String, kind: String) -> [PatchLine] {
    var old = 1
    var new = 1
    var inHunk = false
    var rows: [PatchLine] = []
    var raw = diff.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    if raw.last == "" { raw.removeLast() }
    for text in raw {
      if kind == "update" && text.hasPrefix("@@ ") {
        let fields = text.split(separator: " ")
        if fields.count >= 4, fields[1].hasPrefix("-"), fields[2].hasPrefix("+"),
          let a = Int(fields[1].dropFirst().prefix(while: { $0.isNumber })),
          let b = Int(fields[2].dropFirst().prefix(while: { $0.isNumber })), a < 1_000_000_000,
          b < 1_000_000_000
        {
          old = a
          new = b
          inHunk = true
        }
        rows.append(PatchLine(type: "META", text: text, number: 0))
      } else if kind == "add"
        || (text.hasPrefix("+") && (inHunk || !text.hasPrefix("+++ "))) && kind == "update"
      {
        rows.append(
          PatchLine(
            type: "INSERT", text: kind == "add" ? text : String(text.dropFirst()), number: new))
        new += 1
      } else if kind == "delete" || (text.hasPrefix("-") && (inHunk || !text.hasPrefix("--- "))) {
        rows.append(
          PatchLine(
            type: "DELETE", text: kind == "delete" ? text : String(text.dropFirst()), number: old))
        old += 1
      } else if inHunk && text.hasPrefix(" ") {
        rows.append(PatchLine(type: "CONTEXT", text: String(text.dropFirst()), number: new))
        old += 1
        new += 1
      } else {
        rows.append(PatchLine(type: "META", text: text, number: 0))
      }
    }
    return rows
  }
}
struct ChangeSet: Decodable, Sendable {
  let status: String
  let files: [PatchPreviewFile]
  let omitted: Int
  var caption: String {
    switch status {
    case "inProgress": String(localized: "处理中，尚未确认应用")
    case "completed": String(localized: "本次改动已应用")
    case "declined": String(localized: "已拒绝，以下改动未应用")
    default: String(localized: "应用失败，请在电脑上核对")
    }
  }
}
struct ChangesScreen: View {
  @ObservedObject var chat: Conversation
  let ref: ChangeReference
  @State private var data: ChangeSet?
  @State private var error: String?
  @State private var viewingDiffFile: PatchPreviewFile?
  @Environment(\.dismiss) private var dismiss
  private var itemStatus: String? {
    chat.turns.first { $0.id == ref.turn }?.items.first { $0.id == ref.item }?.status
  }
  var body: some View {
    NavigationStack {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
          if let data {
            Label(
              data.caption,
              systemImage: data.status == "completed" ? "checkmark.circle" : "info.circle"
            )
            .font(.subheadline).foregroundStyle(.secondary)
            ForEach(data.files) { file in fileCard(file) }
            if data.omitted > 0 { Text("还有 \(data.omitted) 个文件，请在电脑上查看。").font(.footnote) }
          } else if let error {
            Text(error).foregroundStyle(.secondary)
          } else {
            ProgressView().frame(maxWidth: .infinity)
          }
        }.padding()
      }.navigationTitle("文件改动").navigationBarTitleDisplayMode(.inline)
        .presentationDragIndicator(.visible)
        .sheet(item: $viewingDiffFile) { file in DiffViewerSheet(file: file) }
        .task(id: itemStatus) {
          viewingDiffFile = nil
          data = nil
          error = nil
          guard chat.canReadChanges, !chat.denied, itemStatus != nil else {
            dismiss()
            return
          }
          do {
            let value = try await API.fetch(
              ChangeSet.self, chat.device,
              API.path("changes", ["thread": chat.chat.id, "turn": ref.turn, "item": ref.item]))
            guard !Task.isCancelled, chat.canReadChanges else { return }
            data = value
          } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
  }
  private func fileCard(_ file: PatchPreviewFile) -> some View {
    FileChangeCard(
      title: file.fileUri, action: file.actionType,
      added: file.additions, removed: file.deletions, truncated: file.truncated
    ) { viewingDiffFile = file }
    .accessibilityIdentifier("review.showfile")
  }
}

struct FileChangeCard: View {
  let title, action: String
  let added, removed: Int
  let truncated: Bool
  let open: () -> Void
  var body: some View {
    Button(action: open) {
      HStack(spacing: 10) {
        Image(systemName: "doc.text.fill")
          .font(.system(size: 16))
          .foregroundColor(.accentColor)
        VStack(alignment: .leading, spacing: 3) {
          Text(verbatim: title)
            .font(.system(size: 14, weight: .medium))
            .foregroundColor(.primary)
            .lineLimit(1)
          HStack(spacing: 6) {
            actionBadge(action)
            HStack(spacing: 6) {
              if added > 0 {
                Text(verbatim: "+\(added)")
                  .font(.system(size: 11, weight: .bold, design: .monospaced))
                  .foregroundColor(.green)
              }
              if removed > 0 {
                Text(verbatim: "-\(removed)")
                  .font(.system(size: 11, weight: .bold, design: .monospaced))
                  .foregroundColor(.red)
              }
            }
            .environment(\.layoutDirection, .leftToRight)
            if truncated { Text("部分内容").font(.caption2).foregroundColor(.secondary) }
          }
        }
        Spacer()
        Image(systemName: "chevron.right").flipsForRightToLeftLayoutDirection(true)
          .font(.system(size: 12, weight: .semibold))
          .foregroundColor(.secondary)
      }
      .padding(12)
      .background(Color(uiColor: .secondarySystemBackground))
      .clipShape(RoundedRectangle(cornerRadius: 10))
    }
    .buttonStyle(.plain)
  }

  private func actionBadge(_ action: String) -> some View {
    let (color, text): (Color, String) = {
      switch action.uppercased() {
      case "CREATE": return (.green, String(localized: "新增"))
      case "MOVE": return (.orange, String(localized: "移动"))
      case "DELETE": return (.red, String(localized: "删除"))
      default: return (.blue, String(localized: "修改"))
      }
    }()
    return Text(text)
      .font(.system(size: 10, weight: .bold))
      .foregroundColor(color)
      .padding(.horizontal, 5)
      .padding(.vertical, 1.5)
      .background(color.opacity(0.12))
      .clipShape(RoundedRectangle(cornerRadius: 3))
  }
}
