// Native presentation, inline rich-text cache, Equatable block isolation, and
// async chunked syntax highlighting adapted from Multigravity's
// MarkdownContentView (+Blocks / +RichText). See ../../Multigravity-LICENSE.txt.
import SwiftUI
import UIKit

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

// MARK: - Inline Rich-Text Cache (Mirroring Multigravity's InlineMarkdownCache)

final class InlineMarkdownCache: @unchecked Sendable {
  struct Key: Hashable {
    let raw: String
    let isDark: Bool
    let allowDocumentLinks: Bool
  }

  struct Segment {
    let attributed: AttributedString
    let codeSpanID: Int?
  }

  struct Entry {
    let segments: [Segment]
    let hasInlineCode: Bool
  }

  static let shared = InlineMarkdownCache()

  private let lock = NSLock()
  private let maxEntries = 1200
  private let maxTotalChars = 240_000
  private let maxSingleChars = 8_000
  private var totalCachedChars = 0
  private var cache: [Key: Entry] = [:]
  private var insertionOrder: [Key] = []
  /// 1-slot buffer for active streaming frames so 20Hz deltas never evict completed history.
  private var streamingSlot: (key: Key, entry: Entry)? = nil
  private nonisolated(unsafe) var memoryWarningObserver: NSObjectProtocol?

  private init() {
    memoryWarningObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didReceiveMemoryWarningNotification,
      object: nil,
      queue: nil
    ) { [weak self] _ in
      self?.clearAll()
    }
  }

  deinit {
    if let obs = memoryWarningObserver {
      NotificationCenter.default.removeObserver(obs)
    }
  }

  func clearAll() {
    lock.lock()
    cache.removeAll(keepingCapacity: false)
    insertionOrder.removeAll(keepingCapacity: false)
    totalCachedChars = 0
    streamingSlot = nil
    lock.unlock()
  }

  func get(_ key: Key, isStreaming: Bool) -> Entry? {
    lock.lock()
    defer { lock.unlock() }
    if let hit = cache[key] { return hit }
    if isStreaming, let slot = streamingSlot, slot.key == key {
      return slot.entry
    }
    return nil
  }

  func set(_ key: Key, entry: Entry, isStreaming: Bool) {
    lock.lock()
    defer { lock.unlock() }
    if isStreaming {
      streamingSlot = (key, entry)
      return
    }
    let cost = key.raw.utf16.count
    if cost > maxSingleChars { return }
    if cache[key] == nil {
      if cache.count >= maxEntries || totalCachedChars + cost > maxTotalChars {
        let targetChars = (maxTotalChars * 4) / 5
        var evicted = 0
        while evicted < insertionOrder.count
          && (cache.count >= maxEntries || totalCachedChars + cost > targetChars)
        {
          let oldKey = insertionOrder[evicted]
          if cache.removeValue(forKey: oldKey) != nil {
            totalCachedChars = max(0, totalCachedChars - oldKey.raw.utf16.count)
          }
          evicted += 1
        }
        if evicted > 0 {
          insertionOrder.removeFirst(evicted)
        }
      }
      insertionOrder.append(key)
      totalCachedChars += cost
    }
    cache[key] = entry
  }

  private static let openingBrackets: Set<Character> = Set("([{\"'（【「『《")
  private static let closingPunct: Set<Character> = Set(")]}\"',.;:!?）】。，；：！？、」』》")

  /// Fast O(n) UTF-8 byte scan: returns `false` when a paragraph contains zero inline Markdown
  /// metacharacters (`*`, `_`, `` ` ``, `[`, `~`, `<`, `\`, `@`) or autolink markers (`://`, `www.`),
  /// letting plain prose bypass Foundation's CommonMark C parser completely (~50x faster).
  private static func mayContainInlineMarkdown(_ raw: String) -> Bool {
    for b in raw.utf8 {
      switch b {
      case 0x2A /* * */, 0x5F /* _ */, 0x60 /* ` */, 0x5B /* [ */,
        0x7E /* ~ */, 0x3C /* < */, 0x5C /* \ */, 0x40 /* @ */:
        return true
      default:
        continue
      }
    }
    return raw.contains("://") || raw.contains("www.")
  }

  static func prepare(
    _ raw: String,
    isDark: Bool,
    allowDocumentLinks: Bool,
    isStreaming: Bool
  ) -> Entry {
    let key = Key(raw: raw, isDark: isDark, allowDocumentLinks: allowDocumentLinks)
    if let cached = shared.get(key, isStreaming: isStreaming) {
      return cached
    }

    if !mayContainInlineMarkdown(raw) {
      let plain = Entry(
        segments: [Segment(attributed: AttributedString(raw), codeSpanID: nil)],
        hasInlineCode: false)
      shared.set(key, entry: plain, isStreaming: isStreaming)
      return plain
    }

    let inlineCodeColor =
      isDark
      ? Color(red: 0.96, green: 0.66, blue: 0.36)
      : Color(red: 0.78, green: 0.32, blue: 0.08)

    let markdown: String
    if raw.contains("<br") {
      markdown = raw.replacingOccurrences(of: "<br>", with: "\n")
        .replacingOccurrences(of: "<br/>", with: "\n")
    } else {
      markdown = raw
    }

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
            isDark ? Color.white.opacity(0.11) : Color.primary.opacity(0.07)
        }
      }
      if let link = run.link {
        if let reference = DocumentReference(url: link) {
          styled[run.range].link = allowDocumentLinks ? reference.localURL : nil
          styled[run.range].foregroundColor = .blue
        } else if !["https", "http"].contains(link.scheme?.lowercased() ?? "") {
          styled[run.range].link = nil
        }
      }
    }

    let entry: Entry
    let supportsPills: Bool
    if #available(iOS 18.0, *) { supportsPills = true } else { supportsPills = false }
    if !hasCode || !supportsPills {
      entry = Entry(segments: [Segment(attributed: styled, codeSpanID: nil)], hasInlineCode: false)
    } else {
      var segments: [Segment] = []
      var spanID = 0
      var plainStart = styled.startIndex
      let chars = styled.characters

      func appendSpacer(_ neighbor: Character, isLeading: Bool, into buf: inout AttributedString) {
        let str: String
        let scale: CGFloat
        if neighbor.isWhitespace {
          str = " "
          scale = 0.35
        } else if (isLeading && openingBrackets.contains(neighbor))
          || (!isLeading && closingPunct.contains(neighbor))
        {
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
          appendSpacer(
            chars[chars.index(before: run.range.lowerBound)], isLeading: true, into: &pendingPlain)
        }
        if !pendingPlain.characters.isEmpty {
          segments.append(Segment(attributed: pendingPlain, codeSpanID: nil))
          pendingPlain = AttributedString()
        }
        segments.append(
          Segment(attributed: AttributedString(styled[run.range]), codeSpanID: spanID))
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
        segments.append(Segment(attributed: pendingPlain, codeSpanID: nil))
      }
      entry = Entry(segments: segments, hasInlineCode: true)
    }

    shared.set(key, entry: entry, isStreaming: isStreaming)
    return entry
  }

  static func buildText(from entry: Entry) -> Text {
    guard !entry.segments.isEmpty else { return Text("") }
    if !entry.hasInlineCode || entry.segments.count == 1 {
      return Text(entry.segments[0].attributed)
    }
    if #available(iOS 18.0, *) {
      var texts: [Text] = []
      texts.reserveCapacity(entry.segments.count)
      for seg in entry.segments {
        if let spanID = seg.codeSpanID {
          texts.append(Text(seg.attributed).customAttribute(InlineCodePillAttribute(spanID: spanID)))
        } else {
          texts.append(Text(seg.attributed))
        }
      }
      return balancedJoin(texts)
    }
    return balancedJoin(entry.segments.map { Text($0.attributed) })
  }

  private static func balancedJoin(_ parts: [Text]) -> Text {
    guard !parts.isEmpty else { return Text("") }
    if parts.count == 1 { return parts[0] }
    var current = parts
    while current.count > 1 {
      var next: [Text] = []
      next.reserveCapacity((current.count + 1) / 2)
      var i = 0
      while i < current.count {
        if i + 1 < current.count {
          next.append(current[i] + current[i + 1])
        } else {
          next.append(current[i])
        }
        i += 2
      }
      current = next
    }
    return current[0]
  }
}

// MARK: - Equatable Block Wrapper (Skips Re-evaluating Completed Prefix Blocks During Streaming)

private struct EquatableMarkdownBlock<Content: View>: View, Equatable {
  let block: MarkdownBlock
  let isStreamingTail: Bool
  let isDark: Bool
  let exporting: Bool
  let depth: Int
  let allowDocumentLinks: Bool
  let loadingImages: Bool
  let resolvedImage: UIImage?
  @ViewBuilder let content: () -> Content

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.block == rhs.block
      && lhs.isStreamingTail == rhs.isStreamingTail
      && lhs.isDark == rhs.isDark
      && lhs.exporting == rhs.exporting
      && lhs.depth == rhs.depth
      && lhs.allowDocumentLinks == rhs.allowDocumentLinks
      && lhs.loadingImages == rhs.loadingImages
      && lhs.resolvedImage === rhs.resolvedImage
  }

  var body: some View {
    content()
  }
}

// MARK: - ChatMarkdown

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

  private func imageForBlock(_ block: MarkdownBlock) -> UIImage? {
    guard case .image(_, _, let path) = block, let ref = DocumentReference(raw: path) else {
      return nil
    }
    return images[ref.path]
  }

  var body: some View {
    let blocks =
      streaming
      ? MarkdownBlockCache.shared.streamingBlocks(for: source)
      : MarkdownBlockCache.shared.blocks(for: source)
    let isDark = scheme == .dark
    let lastBlockID = streaming ? blocks.last?.id : nil
    let allowDocs = openDocument != nil

    VStack(alignment: .leading, spacing: 10) {
      ForEach(blocks) { block in
        let isTailStreaming = (lastBlockID != nil && block.id == lastBlockID)
        let blockImage = imageForBlock(block)
        let blockLoading = (blockImage == nil) && loadingImages && {
          if case .image = block { return true }
          return false
        }()
        EquatableMarkdownBlock(
          block: block,
          isStreamingTail: isTailStreaming,
          isDark: isDark,
          exporting: exporting,
          depth: depth,
          allowDocumentLinks: allowDocs,
          loadingImages: blockLoading,
          resolvedImage: blockImage
        ) {
          render(block, isStreamingTail: isTailStreaming, resolvedImage: blockImage)
        }
        .equatable()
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
  private func inlineView(_ raw: String, isStreaming: Bool) -> some View {
    let entry = InlineMarkdownCache.prepare(
      raw,
      isDark: scheme == .dark,
      allowDocumentLinks: openDocument != nil,
      isStreaming: isStreaming
    )
    let richText = InlineMarkdownCache.buildText(from: entry)
    if entry.hasInlineCode, #available(iOS 18.0, *) {
      richText.textRenderer(InlineCodePillTextRenderer(isDark: scheme == .dark))
    } else {
      richText
    }
  }

  private func inline(_ raw: String, isStreaming: Bool) -> Text {
    let entry = InlineMarkdownCache.prepare(
      raw,
      isDark: scheme == .dark,
      allowDocumentLinks: openDocument != nil,
      isStreaming: isStreaming
    )
    return InlineMarkdownCache.buildText(from: entry)
  }

  @ViewBuilder private func nested(_ text: String, isStreaming: Bool) -> some View {
    if depth < 4 {
      ChatMarkdown(
        source: text, streaming: isStreaming, openDocument: openDocument, openImage: openImage,
        depth: depth + 1, images: images, loadingImages: loadingImages,
        onRetryImages: onRetryImages)
    } else {
      inlineView(text, isStreaming: isStreaming)
    }
  }

  @ViewBuilder private func render(
    _ block: MarkdownBlock,
    isStreamingTail: Bool,
    resolvedImage: UIImage?
  ) -> some View {
    switch block {
    case .heading(_, let level, let text):
      inlineView(text, isStreaming: isStreamingTail)
        .font(.system(size: [1: 20, 2: 18, 3: 16, 4: 15][level] ?? 14, weight: .bold))
        .padding(.top, level <= 2 ? 6 : 2).padding(.bottom, 2)
    case .divider: Divider()
    case .paragraph(_, let text):
      inlineView(text, isStreaming: isStreamingTail).fixedSize(horizontal: false, vertical: true)
    case .list(_, let items, let indents):
      VStack(alignment: .leading, spacing: 7) {
        ForEach(Array(items.enumerated()), id: \.offset) { i, line in
          let lineStreaming = isStreamingTail && i == items.count - 1
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            let mark = String(line.prefix(4)).lowercased()
            if ["[x] ", "[ ] ", "[/] ", "[-] "].contains(mark) {
              Image(
                systemName: mark == "[x] "
                  ? "checkmark.square.fill" : mark == "[ ] " ? "square" : "minus.square"
              )
              .font(.system(size: 14)).foregroundStyle(mark == "[x] " ? Color.green : .secondary)
              .accessibilityLabel(mark == "[x] " ? "已完成" : mark == "[ ] " ? "待完成" : "进行中")
              inlineView(String(line.dropFirst(4)), isStreaming: lineStreaming)
            } else {
              Text(indents.indices.contains(i) && indents[i] > 0 ? "◦" : "•").fontWeight(.semibold)
                .foregroundStyle(.secondary)
              inlineView(line, isStreaming: lineStreaming)
            }
          }.padding(.leading, CGFloat(min(5, indents.indices.contains(i) ? indents[i] : 0)) * 10)
        }
      }
    case .orderedList(_, let start, let items):
      VStack(alignment: .leading, spacing: 7) {
        ForEach(Array(items.enumerated()), id: \.offset) { i, line in
          let lineStreaming = isStreamingTail && i == items.count - 1
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(String(start &+ i) + ".").monospacedDigit().foregroundStyle(.secondary)
            inlineView(line, isStreaming: lineStreaming)
          }
        }
      }
    case .codeBlock(_, let lang, let code):
      codePanel(lang, code, isStreaming: isStreamingTail)
    case .mathBlock(_, let latex):
      codePanel("LaTeX", latex, isStreaming: isStreamingTail)
    case .frontmatter(_, let text, _):
      if exporting {
        codePanel("YAML", text, isStreaming: false)
      } else {
        DisclosureGroup("元数据") { codePanel("YAML", text, isStreaming: false) }
      }
    case .alert(_, let type, let content):
      VStack(alignment: .leading, spacing: 7) {
        Label(type.title, systemImage: type.systemImage).font(.subheadline.bold()).foregroundStyle(
          type.accentColor)
        nested(content, isStreaming: isStreamingTail)
      }.padding(12).background(
        type.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    case .blockquote(_, let content):
      nested(content, isStreaming: isStreamingTail).foregroundStyle(.secondary).padding(.leading, 13)
        .overlay(alignment: .leading) { Capsule().fill(Color.indigo.opacity(0.55)).frame(width: 3) }
    case .details(_, let summary, let content, let isOpen, _):
      if exporting {
        inlineView(summary, isStreaming: false).bold()
        nested(content, isStreaming: false)
      } else {
        DetailBlock(summary: inline(summary, isStreaming: isStreamingTail), initial: isOpen) {
          nested(content, isStreaming: isStreamingTail)
        }
      }
    case .table(_, let header, let rows, let alignments):
      let count = max(header.count, rows.map(\.count).max() ?? 0)
      if count > 0 {
        MarkdownAutoTable(
          columnCount: count, hasHeader: !header.isEmpty, isStreaming: isStreamingTail
        ) {
          ForEach(Array(((header.isEmpty ? [] : [header]) + rows).enumerated()), id: \.offset) {
            index, row in
            let isTailRow = isStreamingTail && index == (header.isEmpty ? rows.count - 1 : rows.count)
            ForEach(0..<count, id: \.self) { col in
              let isHeader = index == 0 && !header.isEmpty
              let alignment = alignments.indices.contains(col) ? alignments[col] : .leading
              inlineView(row.indices.contains(col) ? row[col] : "", isStreaming: isTailRow)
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
      if let ref = resolvedRef, let image = resolvedImage {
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
          inlineView(slide.title ?? "内容", isStreaming: false).bold()
          nested(slide.content, isStreaming: false)
        } else {
          DisclosureGroup(slide.title ?? "内容") { nested(slide.content, isStreaming: false) }
        }
      }
    }
  }

  private func codePanel(_ lang: String, _ code: String, isStreaming: Bool) -> some View {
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
      AsyncHighlightedCodeBodyView(
        code: code,
        language: lang,
        isDark: scheme == .dark,
        isStreaming: isStreaming,
        isShareExport: exporting
      )
      .fixedSize(horizontal: false, vertical: true)
    }.background(Color(uiColor: .tertiarySystemBackground).opacity(0.55))
      .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .stroke(Color.primary.opacity(scheme == .dark ? 0.12 : 0.08), lineWidth: 0.7))
  }
}

/// Ported from Multigravity's `AsyncHighlightedCodeBodyView`:
/// - Highlights short or cached code blocks synchronously for instant frame-1 colors;
/// - Highlights large uncached code blocks (>= 400 UTF-16 chars) off the main thread;
/// - Splits tall code blocks (> 36 lines) into 30-line chunks to avoid giant CoreAnimation textures.
private struct AsyncHighlightedCodeBodyView: View {
  let code: String
  let language: String
  let isDark: Bool
  let isStreaming: Bool
  let isShareExport: Bool

  @State private var asyncHighlighted: AttributedString?
  @State private var asyncHighlightKey = ""

  private var highlightIdentity: String {
    "\(language)|\(isDark ? 1 : 0)|\(code.utf16.count)|\(code.hashValue)"
  }

  private var synchronousOrCachedAttributed: AttributedString? {
    if let cached = CodeSyntaxHighlighter.cachedHighlight(
      code: code, language: language, isDark: isDark, isStreaming: isStreaming)
    {
      return cached
    }
    if isShareExport || isStreaming
      || code.utf16.count < CodeSyntaxHighlighter.asyncHighlightUTF16Threshold
    {
      return CodeSyntaxHighlighter.highlight(
        code: code, language: language, isDark: isDark, isStreaming: isStreaming)
    }
    return nil
  }

  private static func splitCodeAttributedByLines(
    _ attributed: AttributedString,
    maxLinesPerChunk: Int,
    minLinesToSplit: Int
  ) -> [AttributedString] {
    let chars = attributed.characters
    var newlineIndices: [AttributedString.Index] = []
    var idx = chars.startIndex
    while idx < chars.endIndex {
      if chars[idx] == "\n" { newlineIndices.append(idx) }
      idx = chars.index(after: idx)
    }
    guard newlineIndices.count + 1 > minLinesToSplit, maxLinesPerChunk > 0 else {
      return [attributed]
    }
    var chunks: [AttributedString] = []
    chunks.reserveCapacity((newlineIndices.count / maxLinesPerChunk) + 1)
    var chunkStart = chars.startIndex
    var nlIdx = maxLinesPerChunk - 1
    while nlIdx < newlineIndices.count {
      let cutNewline = newlineIndices[nlIdx]
      chunks.append(AttributedString(attributed[chunkStart..<cutNewline]))
      chunkStart = chars.index(after: cutNewline)
      nlIdx += maxLinesPerChunk
    }
    if chunkStart < chars.endIndex {
      chunks.append(AttributedString(attributed[chunkStart..<chars.endIndex]))
    }
    return chunks.isEmpty ? [attributed] : chunks
  }

  var body: some View {
    let syncAttr = synchronousOrCachedAttributed
    let key = highlightIdentity
    let displayed = syncAttr ?? (asyncHighlightKey == key ? asyncHighlighted : nil) ?? AttributedString(code)
    let chunks: [AttributedString] = isShareExport
      ? [displayed]
      : Self.splitCodeAttributedByLines(displayed, maxLinesPerChunk: 30, minLinesToSplit: 36)

    ExportAwareHorizontalScroll {
      if chunks.count <= 1 {
        Text(displayed)
          .font(.system(size: 12.5, design: .monospaced))
          .padding(12)
      } else {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(chunks.enumerated()), id: \.offset) { _, chunk in
            Text(chunk)
              .font(.system(size: 12.5, design: .monospaced))
          }
        }
        .padding(12)
      }
    }
    .task(id: syncAttr == nil ? key : "") {
      guard syncAttr == nil else { return }
      let src = code
      let lang = language
      let dark = isDark
      let result = await Task.detached(priority: .userInitiated) {
        CodeSyntaxHighlighter.highlight(code: src, language: lang, isDark: dark, isStreaming: false)
      }.value
      guard !Task.isCancelled else { return }
      asyncHighlightKey = key
      asyncHighlighted = result
    }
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
