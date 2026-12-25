// Native presentation adapted from Multigravity's MarkdownContentView+Blocks.
// See ../../Multigravity-LICENSE.txt.
import SwiftUI

@available(iOS 18.0, *)
private struct InlineCodePillAttribute: TextAttribute {
  let spanID: Int
}

/// Renders Multigravity's soft neutral rounded capsules behind inline code spans on iOS 18+.
@available(iOS 18.0, *)
private struct InlineCodePillTextRenderer: TextRenderer {
  let isDark: Bool

  func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
    let fillColor = isDark ? Color.white.opacity(0.11) : Color.primary.opacity(0.068)
    let borderColor = isDark ? Color.white.opacity(0.09) : Color.primary.opacity(0.075)
    let hPad: CGFloat = 3.5
    let wrapContPad: CGFloat = 2.5
    let maxCornerRadius: CGFloat = 4.8

    var spanLineBounds: [Int: (firstLine: Int, lastLine: Int)] = [:]
    for (lineIdx, line) in layout.enumerated() {
      for run in line {
        if let attr = run[InlineCodePillAttribute.self] {
          if let existing = spanLineBounds[attr.spanID] {
            spanLineBounds[attr.spanID] = (
              min(existing.firstLine, lineIdx),
              max(existing.lastLine, lineIdx)
            )
          } else {
            spanLineBounds[attr.spanID] = (lineIdx, lineIdx)
          }
        }
      }
    }

    for (lineIdx, line) in layout.enumerated() {
      var activeSpanID: Int? = nil
      var groupMinX: CGFloat = 0
      var groupMaxX: CGFloat = 0
      var groupMinY: CGFloat = 0
      var groupMaxY: CGFloat = 0

      func flushPill() {
        guard let spanID = activeSpanID else { return }
        defer { activeSpanID = nil }
        guard groupMaxX > groupMinX, groupMaxY > groupMinY else { return }
        let bounds = spanLineBounds[spanID] ?? (lineIdx, lineIdx)
        let isFirstSeg = (lineIdx == bounds.firstLine)
        let isLastSeg = (lineIdx == bounds.lastLine)
        let left = groupMinX - (isFirstSeg ? hPad : wrapContPad)
        let right = groupMaxX + (isLastSeg ? hPad : wrapContPad)
        let lineRect = line.typographicBounds.rect
        let pillTop = max(lineRect.minY - 0.3, groupMinY - 1.2)
        let pillBottom = min(lineRect.maxY + 0.3, groupMaxY + 1.2)
        let pillHeight = pillBottom - pillTop
        guard pillHeight > 1 else { return }
        let r = min(maxCornerRadius, pillHeight * 0.28)
        let leftR = isFirstSeg ? r : r * 0.35
        let rightR = isLastSeg ? r : r * 0.35
        let rect = CGRect(x: left, y: pillTop, width: right - left, height: pillHeight)
        let radii = RectangleCornerRadii(
          topLeading: leftR, bottomLeading: leftR, bottomTrailing: rightR, topTrailing: rightR)
        let path = UnevenRoundedRectangle(cornerRadii: radii, style: .continuous).path(in: rect)
        ctx.fill(path, with: .color(fillColor))
        ctx.stroke(path, with: .color(borderColor), lineWidth: 0.5)
      }

      for run in line {
        if let attr = run[InlineCodePillAttribute.self] {
          let r = run.typographicBounds.rect
          if activeSpanID == attr.spanID {
            groupMinX = min(groupMinX, r.minX)
            groupMaxX = max(groupMaxX, r.maxX)
            groupMinY = min(groupMinY, r.minY)
            groupMaxY = max(groupMaxY, r.maxY)
          } else {
            flushPill()
            activeSpanID = attr.spanID
            groupMinX = r.minX
            groupMaxX = r.maxX
            groupMinY = r.minY
            groupMaxY = r.maxY
          }
        } else {
          flushPill()
        }
      }
      flushPill()
      ctx.draw(line)
    }
  }
}

struct ChatMarkdown: View {
  let source: String
  let streaming: Bool
  var openDocument: ((DocumentReference) -> Void)? = nil
  var openImage: ((DocumentReference) -> Void)? = nil
  var depth = 0
  var images: [String: UIImage] = [:]
  var loadingImages = false
  var onRetryImages: (() -> Void)? = nil
  @Environment(\.isShareExport) private var exporting
  @Environment(\.colorScheme) private var scheme

  private var inlineCodeColor: Color {
    scheme == .dark
      ? Color(red: 0.96, green: 0.66, blue: 0.36)
      : Color(red: 0.78, green: 0.32, blue: 0.08)
  }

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
        if let ref = DocumentReference(url: url) {
          if ref.isImage, let openImage {
            openImage(ref)
            return .handled
          }
          if let openDocument {
            openDocument(ref)
            return .handled
          }
        }
        return .discarded
      })
  }
  @ViewBuilder
  private func inlineView(_ raw: String) -> some View {
    let (richText, hasInlineCode) = buildInlineText(raw)
    if hasInlineCode, #available(iOS 18.0, *) {
      richText.textRenderer(InlineCodePillTextRenderer(isDark: scheme == .dark))
    } else {
      richText
    }
  }
  private func inline(_ raw: String) -> Text {
    buildInlineText(raw).0
  }
  private func buildInlineText(_ raw: String) -> (Text, Bool) {
    let markdown = raw.replacingOccurrences(of: "<br>", with: "\n").replacingOccurrences(
      of: "<br/>", with: "\n")
    var styled =
      (try? AttributedString(
        markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(raw)
    var hasCode = false
    for run in styled.runs {
      if run.inlinePresentationIntent?.contains(.code) == true {
        hasCode = true
        styled[run.range].font = .system(size: 13.5, weight: .medium, design: .monospaced)
        styled[run.range].foregroundColor = inlineCodeColor
        if #unavailable(iOS 18.0) {
          styled[run.range].backgroundColor =
            scheme == .dark ? Color.white.opacity(0.11) : Color.primary.opacity(0.07)
        }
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
    guard hasCode, #available(iOS 18.0, *) else {
      return (Text(styled), false)
    }
    var segments: [Text] = []
    var spanID = 0
    var plainStart = styled.startIndex
    let chars = styled.characters

    func appendSpacer(_ neighbor: Character, isLeading: Bool, into buf: inout AttributedString) {
      let opening: Set<Character> = Set("([{\"'（【「『《")
      let closing: Set<Character> = Set(")]}\"',.;:!?）】。，；：！？、」』》")
      let str: String
      let scale: CGFloat
      if neighbor.isWhitespace {
        str = " "
        scale = 0.35
      } else if (isLeading && opening.contains(neighbor)) || (!isLeading && closing.contains(neighbor)) {
        str = "\u{00A0}"
        scale = 0.60
      } else {
        str = " "
        scale = 0.68
      }
      var s = AttributedString(str)
      s.font = .system(size: 15.5 * scale, design: .monospaced)
      buf.append(s)
    }

    var pendingPlain = AttributedString()
    for run in styled.runs where run.inlinePresentationIntent?.contains(.code) == true {
      if plainStart < run.range.lowerBound {
        pendingPlain.append(AttributedString(styled[plainStart..<run.range.lowerBound]))
      }
      if run.range.lowerBound > chars.startIndex {
        appendSpacer(chars[chars.index(before: run.range.lowerBound)], isLeading: true, into: &pendingPlain)
      }
      if !pendingPlain.characters.isEmpty {
        segments.append(Text(pendingPlain))
        pendingPlain = AttributedString()
      }
      segments.append(
        Text(AttributedString(styled[run.range]))
          .customAttribute(InlineCodePillAttribute(spanID: spanID))
      )
      spanID += 1
      if run.range.upperBound < chars.endIndex {
        appendSpacer(chars[run.range.upperBound], isLeading: false, into: &pendingPlain)
      }
      plainStart = run.range.upperBound
    }
    if plainStart < styled.endIndex {
      pendingPlain.append(AttributedString(styled[plainStart..<styled.endIndex]))
    }
    if !pendingPlain.characters.isEmpty {
      segments.append(Text(pendingPlain))
    }
    let combined = segments.dropFirst().reduce(segments.first ?? Text("")) { $0 + $1 }
    return (combined, true)
  }
  @ViewBuilder private func nested(_ text: String) -> some View {
    if depth < 4 {
      ChatMarkdown(
        source: text, streaming: streaming, openDocument: openDocument, openImage: openImage,
        depth: depth + 1, images: images, loadingImages: loadingImages,
        onRetryImages: onRetryImages)
    } else {
      inlineView(text)
    }
  }
  @ViewBuilder private func render(_ block: MarkdownBlock) -> some View {
    switch block {
    case .heading(_, let level, let text):
      inlineView(text).font(.system(size: [1: 20, 2: 18, 3: 16, 4: 15][level] ?? 14, weight: .bold))
        .padding(.top, level <= 2 ? 6 : 2).padding(.bottom, 2)
    case .divider: Divider()
    case .paragraph(_, let text): inlineView(text).fixedSize(horizontal: false, vertical: true)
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
              inlineView(String(line.dropFirst(4)))
            } else {
              Text(indents.indices.contains(i) && indents[i] > 0 ? "◦" : "•").fontWeight(.semibold)
                .foregroundStyle(.secondary)
              inlineView(line)
            }
          }.padding(.leading, CGFloat(min(5, indents.indices.contains(i) ? indents[i] : 0)) * 10)
        }
      }
    case .orderedList(_, let start, let items):
      VStack(alignment: .leading, spacing: 7) {
        ForEach(Array(items.enumerated()), id: \.offset) { i, line in
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(String(start &+ i) + ".").monospacedDigit().foregroundStyle(.secondary)
            inlineView(line)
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
        .overlay(alignment: .leading) { Capsule().fill(Color.indigo.opacity(0.55)).frame(width: 3) }
    case .details(_, let summary, let content, let isOpen, _):
      if exporting {
        inlineView(summary).bold()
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
              inlineView(row.indices.contains(col) ? row[col] : "")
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
      let resolvedRef = DocumentReference(raw: path)
      if let ref = resolvedRef, let image = images[ref.path] {
        let picture = VStack(alignment: .leading, spacing: 5) {
          Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: exporting ? 340 : 280)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
              RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(scheme == .dark ? 0.14 : 0.08), lineWidth: 0.6)
            )
            .accessibilityLabel(alt.isEmpty ? ref.title : alt)
          if !alt.isEmpty {
            Text(verbatim: alt)
              .font(.system(size: 12))
              .foregroundStyle(.secondary)
              .lineLimit(2)
          }
        }
        if !exporting, let tapHandler = openImage ?? openDocument {
          Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            tapHandler(ref)
          } label: {
            picture
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("document.image")
          .contextMenu {
            Button("查看大图", systemImage: "arrow.up.left.and.arrow.down.right") {
              tapHandler(ref)
            }
            Button("保存到相册", systemImage: "square.and.arrow.down") {
              Task { await ModexImageActions.saveWithFeedback(data: nil, fallbackImage: image) }
            }
            Button("拷贝图片", systemImage: "doc.on.doc") {
              UIPasteboard.general.image = image
              UINotificationFeedbackGenerator().notificationOccurred(.success)
              CopiedHUD.show("已拷贝图片")
            }
          }
        } else {
          picture
        }
      } else if resolvedRef != nil && loadingImages && !exporting {
        VStack(alignment: .leading, spacing: 5) {
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color(uiColor: .tertiarySystemBackground).opacity(0.85))
            .frame(maxWidth: .infinity)
            .frame(height: 156)
            .overlay {
              ProgressView().controlSize(.small)
            }
            .overlay(
              RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 0.6)
            )
          if !alt.isEmpty {
            Text(verbatim: alt)
              .font(.system(size: 12))
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
      } else if let ref = resolvedRef, !exporting {
        Button {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
          if let onRetryImages {
            onRetryImages()
          } else if let tapHandler = openImage ?? openDocument {
            tapHandler(ref)
          }
        } label: {
          HStack(spacing: 8) {
            Image(systemName: "photo")
              .font(.system(size: 14, weight: .medium))
              .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
              Text(verbatim: alt.isEmpty ? ref.title : alt)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
              Text(onRetryImages != nil ? "轻点重新加载图片" : "图片暂时无法读取")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Image(systemName: onRetryImages != nil ? "arrow.clockwise" : "chevron.right")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          .padding(.horizontal, 12)
          .padding(.vertical, 10)
          .background(
            Color(uiColor: .tertiarySystemBackground).opacity(0.9),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
          )
          .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
              .stroke(Color.primary.opacity(0.08), lineWidth: 0.6)
          )
        }
        .buttonStyle(.plain)
      } else {
        Label(alt.isEmpty ? "图片 · 在电脑查看" : alt, systemImage: "photo").foregroundStyle(.secondary)
      }
    case .agentEmbed(_, let text), .pluginCard(_, let text), .automationCard(_, let text):
      Label(text, systemImage: "rectangle.on.rectangle").font(.footnote).foregroundStyle(.secondary)
    case .carousel(_, let slides):
      ForEach(slides) { slide in
        if exporting {
          inlineView(slide.title ?? "内容").bold()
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
          .foregroundStyle(.secondary)
          .lineLimit(1)
        Spacer()
        if !exporting {
          Button {
            UIPasteboard.general.string = code.hasSuffix("\n") ? code : code + "\n"
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            CopiedHUD.show("已复制代码")
          } label: {
            Label("复制", systemImage: "doc.on.doc").font(.system(size: 11, weight: .medium)).foregroundStyle(
              .secondary)
          }
          .buttonStyle(.plain).accessibilityLabel("复制代码")
        }
      }.padding(.horizontal, 12).padding(.vertical, 7).background(
        Color(uiColor: .tertiarySystemBackground).opacity(0.85))
      Divider().opacity(0.4)
      ExportAwareHorizontalScroll {
        Text(
          CodeSyntaxHighlighter.highlight(
            code: code, language: lang, isDark: scheme == .dark, isStreaming: streaming)
        )
        .font(.system(size: 12.5, design: .monospaced)).fixedSize(horizontal: false, vertical: true)
        .padding(12)
      }
    }.background(Color(uiColor: .tertiarySystemBackground).opacity(0.55))
      .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .stroke(Color.primary.opacity(scheme == .dark ? 0.12 : 0.08), lineWidth: 0.7))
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
