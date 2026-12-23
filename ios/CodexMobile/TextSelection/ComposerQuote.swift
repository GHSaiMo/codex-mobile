// Adapted from Multigravity. See ../../Multigravity-LICENSE.txt.
import SwiftUI

struct QuotedText: Identifiable, Equatable {
  let id = UUID()
  let text: String
  var quoteCompactPreview: String { String(text.prefix(230)) }
  var markdown: String {
    text.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n")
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
      error = "最多引用 6 个片段，引用过长时请缩短选区。"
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
