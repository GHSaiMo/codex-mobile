// Native presentation adapted from Multigravity's MarkdownContentView+Blocks.
// See ../../Multigravity-LICENSE.txt.
import SwiftUI

struct ChatMarkdown: View {
  let source: String
  let streaming: Bool
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let blocks =
      streaming
      ? MarkdownBlockCache.shared.streamingBlocks(for: source)
      : MarkdownBlockCache.shared.blocks(for: source)
    VStack(alignment: .leading, spacing: 10) {
      ForEach(blocks) { block in
        render(block)
      }
    }
    .environment(
      \.openURL,
      OpenURLAction { url in
        // The transcript may contain desktop paths and app-specific links.
        ["https", "http"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded
      })
  }
  private func inline(_ raw: String) -> Text {
    let markdown = raw.replacingOccurrences(of: "<br>", with: "\n").replacingOccurrences(
      of: "<br/>", with: "\n")
    return Text(
      (try? AttributedString(
        markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
        ?? AttributedString(raw))
  }
  @ViewBuilder private func render(_ block: MarkdownBlock) -> some View {
    switch block {
    case .heading(_, let level, let text):
      inline(text).font(.system(size: [1: 20, 2: 18, 3: 16, 4: 15][level] ?? 14, weight: .bold))
        .padding(.top, level <= 2 ? 6 : 2).padding(.bottom, 2)
    case .divider: Divider()
    case .paragraph(_, let text): inline(text).fixedSize(horizontal: false, vertical: true)
    case .list(_, let items, let indents):
      VStack(alignment: .leading, spacing: 7) {
        ForEach(Array(items.enumerated()), id: \.offset) { i, line in
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("•").fontWeight(.semibold).foregroundStyle(.secondary)
            inline(line)
          }.padding(.leading, CGFloat(min(5, indents.indices.contains(i) ? indents[i] : 0)) * 10)
        }
      }
    case .orderedList(_, let start, let items):
      VStack(alignment: .leading, spacing: 7) {
        ForEach(Array(items.enumerated()), id: \.offset) { i, line in
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(String(start &+ i) + ".").monospacedDigit().foregroundStyle(.secondary)
            inline(line)
          }
        }
      }
    case .codeBlock(_, let lang, let code): codePanel(lang, code)
    case .mathBlock(_, let latex): codePanel("LaTeX", latex)
    case .frontmatter(_, let text, _): DisclosureGroup("元数据") { codePanel("YAML", text) }
    case .alert(_, let type, let content):
      VStack(alignment: .leading, spacing: 7) {
        Label(type.title, systemImage: type.systemImage).font(.subheadline.bold()).foregroundStyle(
          type.accentColor)
        inline(content)
      }.padding(12).background(
        type.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    case .blockquote(_, let content):
      inline(content).foregroundStyle(.secondary).padding(.leading, 13)
        .overlay(alignment: .leading) { Capsule().fill(.secondary.opacity(0.5)).frame(width: 3) }
    case .details(_, let summary, let content, _, _):
      DisclosureGroup {
        inline(content)
      } label: {
        inline(summary).fontWeight(.medium)
      }
    case .table(_, let header, let rows, let alignments):
      ScrollView(.horizontal) {
        Grid(alignment: .leading, horizontalSpacing: 1, verticalSpacing: 1) {
          ForEach(Array(([header] + rows).enumerated()), id: \.offset) { i, row in
            GridRow {
              ForEach(Array(row.enumerated()), id: \.offset) { j, cell in
                let alignment =
                  alignments.indices.contains(j) ? alignments[j].swiftUIAlignment : .leading
                inline(cell).font(.subheadline.weight(i == 0 ? .semibold : .regular))
                  .padding(.horizontal, 10).padding(.vertical, 8)
                  .frame(minWidth: 65, maxWidth: 235, alignment: alignment)
                  .background(
                    i == 0 ? Color.indigo.opacity(0.1) : Color(uiColor: .tertiarySystemBackground))
              }
            }
          }
        }.background(.secondary.opacity(0.2)).clipShape(RoundedRectangle(cornerRadius: 9))
      }
    case .image(_, let alt, _):
      Label(alt.isEmpty ? "图片 · 在电脑查看" : alt, systemImage: "photo").foregroundStyle(.secondary)
    case .agentEmbed(_, let text), .pluginCard(_, let text), .automationCard(_, let text):
      Label(text, systemImage: "rectangle.on.rectangle").font(.footnote).foregroundStyle(.secondary)
    case .carousel(_, let slides):
      ForEach(slides) { slide in
        DisclosureGroup(slide.title ?? "内容") { inline(slide.content) }
      }
    }
  }
  private func codePanel(_ lang: String, _ code: String) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Circle().fill(Color.indigo).frame(width: 7, height: 7)
        Text(lang.isEmpty ? "代码" : lang).font(.system(size: 11, weight: .bold, design: .monospaced))
          .lineLimit(1)
        Spacer()
        Button("复制代码", systemImage: "doc.on.doc") { UIPasteboard.general.string = code }
          .labelStyle(.iconOnly).font(.footnote).buttonStyle(.borderless).padding(4)
      }.padding(.horizontal, 12).padding(.vertical, 6).background(
        Color(uiColor: .tertiarySystemBackground).opacity(0.8))
      ScrollView(.horizontal) {
        Text(
          CodeSyntaxHighlighter.highlight(
            code: code, language: lang, isDark: scheme == .dark, isStreaming: streaming)
        )
        .font(.system(size: 13, design: .monospaced)).textSelection(.enabled).padding(12)
      }
    }.background(Color(uiColor: .tertiarySystemBackground).opacity(0.5))
      .clipShape(RoundedRectangle(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).stroke(.secondary.opacity(0.2)))
  }
}
