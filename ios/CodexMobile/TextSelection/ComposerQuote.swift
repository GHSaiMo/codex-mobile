// Adapted from Multigravity. See ../../Multigravity-LICENSE.txt.
import SwiftUI

struct QuotedText: Identifiable, Equatable {
  let id = UUID()
  let text: String
  var quoteCompactPreview: String { String(text.prefix(230)) }
  var markdown: String {
    text.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n")
  }

  /// Extracts leading Markdown quote blocks (`> ...`) composed by Modex so user bubbles can
  /// display styled quote cards instead of raw `> ` lines.
  static func extractLeadingQuotes(from raw: String) -> (quotes: [String], body: String) {
    let normalized = raw
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard normalized.hasPrefix(">") else { return ([], normalized) }

    let paragraphs = normalized.components(separatedBy: "\n\n")
    var extracted: [String] = []
    var bodyStartIndex = 0
    for (idx, para) in paragraphs.enumerated() {
      let lines = para.components(separatedBy: "\n")
      let allQuoted = !lines.isEmpty && lines.allSatisfy { line in
        let t = line.trimmingCharacters(in: .whitespaces)
        return t == ">" || t.hasPrefix("> ")
      }
      if allQuoted {
        let cleaned = lines.map { line -> String in
          let t = line.trimmingCharacters(in: .whitespaces)
          if t.hasPrefix("> ") { return String(t.dropFirst(2)) }
          if t == ">" { return "" }
          return t
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty { extracted.append(cleaned) }
        bodyStartIndex = idx + 1
      } else {
        break
      }
    }
    guard !extracted.isEmpty else { return ([], normalized) }
    let remaining = paragraphs[bodyStartIndex...].joined(separator: "\n\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return (extracted, remaining)
  }
}

struct UserBubbleQuotedTextCard: View {
  let text: String
  let scale: CGFloat
  let palette: UserBubblePalette

  var body: some View {
    HStack(alignment: .top, spacing: 7) {
      Capsule(style: .continuous)
        .fill(palette.foreground.opacity(0.55))
        .frame(width: 2.5)
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 4) {
          Image(systemName: "quote.opening")
            .font(.system(size: 9.5 * scale, weight: .semibold))
          Text("引用")
            .font(.system(size: 10.5 * scale, weight: .semibold))
        }
        .foregroundStyle(palette.foreground.opacity(0.76))
        Text(verbatim: text)
          .font(.system(size: 13 * scale))
          .foregroundStyle(palette.foreground.opacity(0.90))
          .lineLimit(4)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.horizontal, 9)
    .padding(.vertical, 7)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      palette.foreground.opacity(palette.isLightSurface ? 0.08 : 0.14),
      in: RoundedRectangle(cornerRadius: 10, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .stroke(palette.foreground.opacity(palette.isLightSurface ? 0.12 : 0.18), lineWidth: 0.6)
    )
  }
}

extension Conversation {
  func addQuote(_ value: String) {
    let snippet = value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(
      of: "\r", with: "\n"
    ).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !denied, !busy, !snippet.isEmpty, !quotes.contains(where: { $0.text == snippet }) else {
      return
    }
    let quote = QuotedText(text: snippet)
    guard quotes.count < 6, (quotes + [quote]).reduce(0, { $0 + $1.markdown.utf8.count }) <= 32000
    else {
      error = String(localized: "最多引用 6 个片段，引用过长时请缩短选区。")
      return
    }
    quotes.append(quote)
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
  }
  func composing(_ body: String) -> String {
    guard !quotes.isEmpty else { return body }
    return (quotes.map(\.markdown) + [body]).joined(separator: "\n\n")
  }
}

struct ComposerQuoteStripCard: View {
  let item: QuotedText
  let onTap: () -> Void
  let onRemove: () -> Void

  var body: some View {
    HStack(alignment: .center, spacing: 8) {
      Button(action: onTap) {
        HStack(alignment: .top, spacing: 6) {
          Image(systemName: "quote.opening")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundColor(.indigo)
            .padding(.top, 2.5)
          Text(item.quoteCompactPreview)
            .font(.system(size: 12.5))
            .foregroundColor(.primary.opacity(0.88))
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      Button(action: onRemove) {
        Image(systemName: "xmark.circle.fill")
          .font(.system(size: 16))
          .foregroundColor(.secondary.opacity(0.78))
          .padding(2)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(String(localized: "移除引用"))
    }
    .padding(.leading, 17)
    .padding(.trailing, 8)
    .padding(.vertical, 7)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.indigo.opacity(0.09))
    .overlay(alignment: .leading) {
      Capsule(style: .continuous)
        .fill(Color.indigo)
        .frame(width: 3)
        .padding(.leading, 8)
        .padding(.vertical, 6)
    }
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .stroke(Color.indigo.opacity(0.24), lineWidth: 0.75)
    )
    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    .fixedSize(horizontal: false, vertical: true)
  }
}
