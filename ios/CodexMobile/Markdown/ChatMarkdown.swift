// Native presentation adapted from Multigravity's MarkdownContentView+Blocks.
// See ../../Multigravity-LICENSE.txt.
import SwiftUI

struct ChatMarkdown: View {
  let source: String
  let streaming: Bool
  var openDocument: ((DocumentReference) -> Void)? = nil
  var depth = 0
  var images: [String: UIImage] = [:]
  @Environment(\.isShareExport) private var exporting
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
    .font(.system(size: 15.5)).lineSpacing(3)
    .environment(
      \.openURL,
      OpenURLAction { url in
        // The transcript may contain desktop paths and app-specific links.
        if ["https", "http"].contains(url.scheme?.lowercased() ?? "") { return .systemAction }
        if let ref = DocumentReference(url: url), let openDocument {
          openDocument(ref)
          return .handled
        }
        return .discarded
      })
  }
  private func inline(_ raw: String) -> Text {
    let markdown = raw.replacingOccurrences(of: "<br>", with: "\n").replacingOccurrences(
      of: "<br/>", with: "\n")
    var styled =
      (try? AttributedString(
        markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(raw)
    for run in styled.runs {
      if run.inlinePresentationIntent?.contains(.code) == true {
        styled[run.range].font = .system(size: 13.5, weight: .medium, design: .monospaced)
        styled[run.range].backgroundColor = Color.secondary.opacity(0.12)
      }
      if let link = run.link {
        if let reference = DocumentReference(url: link) {
          styled[run.range].link = openDocument == nil ? nil : reference.localURL
          styled[run.range].foregroundColor = .blue
        } else if !["https", "http"].contains(link.scheme?.lowercased() ?? "") {
          styled[run.range].link = nil
        }
      }
    }
    return Text(styled)
  }
  @ViewBuilder private func nested(_ text: String) -> some View {
    if depth < 4 {
      ChatMarkdown(
        source: text, streaming: streaming, openDocument: openDocument, depth: depth + 1,
        images: images)
    } else {
      inline(text)
    }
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
            let mark = String(line.prefix(4)).lowercased()
            if ["[x] ", "[ ] ", "[/] ", "[-] "].contains(mark) {
              Image(
                systemName: mark == "[x] "
                  ? "checkmark.square.fill" : mark == "[ ] " ? "square" : "minus.square"
              )
              .font(.system(size: 14)).foregroundStyle(mark == "[x] " ? Color.green : .secondary)
              .accessibilityLabel(mark == "[x] " ? "已完成" : mark == "[ ] " ? "待完成" : "进行中")
              inline(String(line.dropFirst(4)))
            } else {
              Text(indents.indices.contains(i) && indents[i] > 0 ? "◦" : "•").fontWeight(.semibold)
                .foregroundStyle(.secondary)
              inline(line)
            }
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
    case .frontmatter(_, let text, _):
      if exporting {
        codePanel("YAML", text)
      } else {
        DisclosureGroup("元数据") { codePanel("YAML", text) }
      }
    case .alert(_, let type, let content):
      VStack(alignment: .leading, spacing: 7) {
        Label(type.title, systemImage: type.systemImage).font(.subheadline.bold()).foregroundStyle(
          type.accentColor)
        nested(content)
      }.padding(12).background(
        type.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    case .blockquote(_, let content):
      nested(content).foregroundStyle(.secondary).padding(.leading, 13)
        .overlay(alignment: .leading) { Capsule().fill(.secondary.opacity(0.5)).frame(width: 3) }
    case .details(_, let summary, let content, let isOpen, _):
      if exporting {
        inline(summary).bold()
        nested(content)
      } else {
        DetailBlock(summary: inline(summary), initial: isOpen) { nested(content) }
      }
    case .table(_, let header, let rows, let alignments):
      let count = max(header.count, rows.map(\.count).max() ?? 0)
      if count > 0 {
        MarkdownAutoTable(columnCount: count, hasHeader: !header.isEmpty, isStreaming: streaming) {
          ForEach(Array(((header.isEmpty ? [] : [header]) + rows).enumerated()), id: \.offset) {
            index, row in
            ForEach(0..<count, id: \.self) { col in
              let isHeader = index == 0 && !header.isEmpty
              let alignment = alignments.indices.contains(col) ? alignments[col] : .leading
              inline(row.indices.contains(col) ? row[col] : "")
                .font(.system(size: 13, weight: isHeader ? .bold : .regular))
                .multilineTextAlignment(alignment.textAlignment)
                .lineSpacing(2.5).padding(.horizontal, 12).padding(.vertical, 8)
                .frame(
                  maxWidth: .infinity, maxHeight: .infinity, alignment: alignment.swiftUIAlignment
                )
                .background(
                  Color(uiColor: .tertiarySystemBackground).opacity(
                    isHeader ? 1 : index % 2 == 0 ? 0.3 : 0)
                )
                .overlay(alignment: .trailing) {
                  if col < count - 1 {
                    Rectangle().fill(.secondary.opacity(0.15)).frame(width: 0.5)
                  }
                }
                .overlay(alignment: .bottom) {
                  if index < rows.count {
                    Rectangle().fill(.secondary.opacity(isHeader ? 0.3 : 0.15)).frame(height: 0.5)
                  }
                }
            }
          }
        }.padding(.vertical, 4)
      }
    case .image(_, let alt, let path):
      if let url = URL(string: path), let ref = DocumentReference(url: url),
        let image = images[ref.path]
      {
        let picture = Image(uiImage: image).resizable().scaledToFit()
          .frame(maxHeight: exporting ? 340 : 244)
          .clipShape(RoundedRectangle(cornerRadius: 12))
          .frame(maxWidth: .infinity)
          .accessibilityLabel(alt.isEmpty ? ref.title : alt)
        if let openDocument, !exporting {
          Button {
            openDocument(ref)
          } label: {
            picture
          }
          .buttonStyle(.plain).accessibilityIdentifier("document.image")
        } else {
          picture
        }
      } else {
        Label(alt.isEmpty ? "图片 · 在电脑查看" : alt, systemImage: "photo").foregroundStyle(.secondary)
      }
    case .agentEmbed(_, let text), .pluginCard(_, let text), .automationCard(_, let text):
      Label(text, systemImage: "rectangle.on.rectangle").font(.footnote).foregroundStyle(.secondary)
    case .carousel(_, let slides):
      ForEach(slides) { slide in
        if exporting {
          inline(slide.title ?? "内容").bold()
          nested(slide.content)
        } else {
          DisclosureGroup(slide.title ?? "内容") { nested(slide.content) }
        }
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
        if !exporting {
          Button {
            UIPasteboard.general.string = code.hasSuffix("\n") ? code : code + "\n"
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            CopiedHUD.show("已复制代码")
          } label: {
            Label("复制", systemImage: "doc.on.doc").font(.system(size: 11)).foregroundStyle(
              .secondary)
          }
          .buttonStyle(.plain).accessibilityLabel("复制代码")
        }
      }.padding(.horizontal, 12).padding(.vertical, 6).background(
        Color(uiColor: .tertiarySystemBackground).opacity(0.8))
      Divider()
      ExportAwareHorizontalScroll {
        Text(
          CodeSyntaxHighlighter.highlight(
            code: code, language: lang, isDark: scheme == .dark, isStreaming: streaming)
        )
        .font(.system(size: 12.5, design: .monospaced)).fixedSize(horizontal: false, vertical: true)
        .padding(12)
      }
    }.background(Color(uiColor: .tertiarySystemBackground).opacity(0.5))
      .clipShape(RoundedRectangle(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).stroke(.secondary.opacity(0.2)))
  }
}

private struct DetailBlock<Content: View>: View {
  let summary: Text
  let content: Content
  @State private var expanded: Bool
  init(summary: Text, initial: Bool, @ViewBuilder content: () -> Content) {
    self.summary = summary
    self.content = content()
    _expanded = State(initialValue: initial)
  }
  var body: some View {
    DisclosureGroup(isExpanded: $expanded) {
      content.padding(.top, 8)
    } label: {
      summary.font(.subheadline.weight(.semibold))
    }
    .padding(12).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
  }
}
