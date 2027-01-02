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
    let sizeCenti: Int
    let baseWeight: Font.Weight
    let isDark: Bool
    let allowDocumentLinks: Bool
  }

  private struct MathKey: Hashable {
    let raw: String
    let sizeCenti: Int
    let baseWeight: Font.Weight
    let isDark: Bool
    let allowDocumentLinks: Bool
    let widthBucket: Int
    let isShareExport: Bool
    let formulaSignature: String
  }

  enum Segment {
    case text(AttributedString, codeSpanID: Int?)
    case math(RenderedMathFormula)
  }

  struct Entry {
    let segments: [Segment]
    let hasInlineCode: Bool

    var hasVisibleContent: Bool {
      segments.contains { seg in
        switch seg {
        case .math:
          return true
        case .text(let attr, _):
          return !String(attr.characters).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
      }
    }
  }

  static let shared = InlineMarkdownCache()

  /// Multigravity amber inline code colors (zero magenta)
  private static let darkInlineCodeColor = Color(red: 229 / 255, green: 192 / 255, blue: 123 / 255)
  private static let lightInlineCodeColor = Color(red: 217 / 255, green: 119 / 255, blue: 6 / 255)
  /// Soft amber highlight background for `==highlight==` and `<mark>`
  private static let darkHighlightBg = Color(red: 1.0, green: 0.84, blue: 0.04).opacity(0.24)
  private static let lightHighlightBg = Color(red: 1.0, green: 0.84, blue: 0.04).opacity(0.32)

  private static let highlightStartMarker: Character = "\u{E016}"
  private static let highlightEndMarker: Character = "\u{E017}"
  private static let highlightStartString = "\u{E016}"
  private static let highlightEndString = "\u{E017}"
  private static let cjkDelimiterMarker = "\u{FE50}"
  private static let codeSpanPlaceholder: Character = "\u{E000}"
  private static let protectedSpanPlaceholder: Character = "\u{E001}"
  private static let bareURLPlaceholder: Character = "\u{E002}"

  private static let htmlCommentRegex = try? NSRegularExpression(pattern: #"<!--[\s\S]*?-->"#)
  private static let htmlBreakRegex = try? NSRegularExpression(
    pattern: #"[ \t]*<(?:\/br|br\b[^>]*\/?)>[ \t]*\n?"#, options: [.caseInsensitive])
  private static let htmlAnchorRegex = try? NSRegularExpression(
    pattern: #"<a\b[^>]*?\bhref\s*=\s*(?:"([^"]*)"|'([^']*)')[^>]*>([\s\S]*?)<\/a>"#,
    options: [.caseInsensitive])
  private static let htmlImgRegex = try? NSRegularExpression(
    pattern: #"<img\b([^>]*?)\/?>"#, options: [.caseInsensitive])
  private static let htmlAltAttrRegex = try? NSRegularExpression(
    pattern: #"\balt\s*=\s*(?:"([^"]*)"|'([^']*)')"#, options: [.caseInsensitive])
  private static let htmlBoldRegex = try? NSRegularExpression(
    pattern: #"<(b|strong)\b[^>]*>([\s\S]*?)<\/\1>"#, options: [.caseInsensitive])
  private static let htmlItalicRegex = try? NSRegularExpression(
    pattern: #"<(i|em)\b[^>]*>([\s\S]*?)<\/\1>"#, options: [.caseInsensitive])
  private static let htmlStrikeRegex = try? NSRegularExpression(
    pattern: #"<(s|del|strike)\b[^>]*>([\s\S]*?)<\/\1>"#, options: [.caseInsensitive])
  private static let htmlCodeRegex = try? NSRegularExpression(
    pattern: #"<(code|kbd)\b[^>]*>([\s\S]*?)<\/\1>"#, options: [.caseInsensitive])
  private static let htmlMarkRegex = try? NSRegularExpression(
    pattern: #"<mark\b[^>]*>([\s\S]*?)<\/mark>"#, options: [.caseInsensitive])
  private static let htmlUnderlineRegex = try? NSRegularExpression(
    pattern: #"<(u|ins)\b[^>]*>([\s\S]*?)<\/\1>"#, options: [.caseInsensitive])
  private static let htmlSupRegex = try? NSRegularExpression(
    pattern: #"<sup\b[^>]*>([\s\S]*?)<\/sup>"#, options: [.caseInsensitive])
  private static let htmlSubRegex = try? NSRegularExpression(
    pattern: #"<sub\b[^>]*>([\s\S]*?)<\/sub>"#, options: [.caseInsensitive])
  private static let htmlSummaryRegex = try? NSRegularExpression(
    pattern: #"<summary\b[^>]*>([\s\S]*?)<\/summary>"#, options: [.caseInsensitive])
  private static let htmlBenignTagRegex = try? NSRegularExpression(
    pattern:
      #"<\/?(?:p|div|center|span|small|font|u|ins|sub|sup|summary|details|section|article|header|footer|figure|figcaption|picture|source|table|thead|tbody|tfoot|tr|td|th|a)\b[^>]*>"#,
    options: [.caseInsensitive])
  private static let markdownHighlightRegex = try? NSRegularExpression(
    pattern: #"(?<!=)==([^=\n]+)==(?!=)"#)
  private static let boldPairRegex = try? NSRegularExpression(
    pattern: #"(?<!\*)(\*{2,3})((?:[^\*]|\*(?!\*))+?)\1(?!\*)"#)
  private static let cjkDelimiterPatterns: [NSRegularExpression] = {
    let patternStrings = [
      (#"(?<!\*)\*\*\*(?!\*)"#, #"(?:[^\*]|\*(?!\*\*))+?"#, #"(?<!\*)\*\*\*(?!\*)"#),
      (#"(?<!\*)\*\*(?!\*)"#, #"(?:[^\*]|\*(?!\*))+?"#, #"(?<!\*)\*\*(?!\*)"#),
      (#"(?<!~)~~(?!~)"#, #"(?:[^~]|~(?!~))+?"#, #"(?<!~)~~(?!~)"#),
      (#"(?<![A-Za-z0-9_])__(?!_)"#, #"(?:[^_]|_(?!_))+?"#, #"(?<!_)__(?![A-Za-z0-9_])"#),
      (#"(?<!\*)\*(?!\*)"#, #"[^\*\n]+?"#, #"(?<!\*)\*(?!\*)"#),
      (#"(?<![A-Za-z0-9_\\\{\}])_(?![_\{])"#, #"[^_\n\{\}]+?"#, #"(?<![_\\\{\}])_(?![A-Za-z0-9_\{])"#),
    ]
    return patternStrings.compactMap { openPat, innerPat, closePat in
      try? NSRegularExpression(pattern: "(\(openPat))(\(innerPat))(\(closePat))")
    }
  }()
  private static let superscriptMap: [Character: Character] = [
    "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
    "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
    "+": "⁺", "-": "⁻", "=": "⁼", "(": "⁽", ")": "⁾", "n": "ⁿ", "i": "ⁱ",
  ]
  private static let subscriptMap: [Character: Character] = [
    "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄",
    "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
    "+": "₊", "-": "₋", "=": "₌", "(": "₍", ")": "₎",
  ]

  private let lock = NSLock()
  private let maxEntries = 1200
  private let maxTotalChars = 240_000
  private let maxSingleChars = 8_000
  private var totalCachedChars = 0
  private var cache: [Key: Entry] = [:]
  private var insertionOrder: [Key] = []
  /// 1-slot buffer for active streaming frames so 20Hz deltas never evict completed history.
  private var streamingSlot: (key: Key, entry: Entry)? = nil
  private let maxMathEntries = 256
  private var mathCache: [MathKey: Entry] = [:]
  private var mathInsertionOrder: [MathKey] = []
  private var mathStreamingSlot: (key: MathKey, entry: Entry)? = nil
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
    mathCache.removeAll(keepingCapacity: false)
    mathInsertionOrder.removeAll(keepingCapacity: false)
    mathStreamingSlot = nil
    lock.unlock()
  }

  private func getMath(_ key: MathKey, isStreaming: Bool) -> Entry? {
    lock.lock()
    defer { lock.unlock() }
    if let hit = mathCache[key] { return hit }
    if isStreaming, let slot = mathStreamingSlot, slot.key == key {
      return slot.entry
    }
    return nil
  }

  private func setMath(_ key: MathKey, entry: Entry, isStreaming: Bool) {
    guard key.raw.count <= maxSingleChars else { return }
    lock.lock()
    defer { lock.unlock() }
    if isStreaming {
      mathStreamingSlot = (key, entry)
      return
    }
    if mathCache[key] != nil {
      mathCache[key] = entry
      return
    }
    while mathInsertionOrder.count >= maxMathEntries, !mathInsertionOrder.isEmpty {
      let oldest = mathInsertionOrder.removeFirst()
      mathCache.removeValue(forKey: oldest)
    }
    mathCache[key] = entry
    mathInsertionOrder.append(key)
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

  /// Fast O(n) UTF-8 byte scan: returns `false` when a paragraph contains zero inline Markdown,
  /// HTML, entity, or highlight metacharacters, letting plain prose bypass CommonMark parsing (~50x faster).
  private static func mayContainInlineMarkdown(_ raw: String) -> Bool {
    for b in raw.utf8 {
      switch b {
      case 0x2A /* * */, 0x5F /* _ */, 0x60 /* ` */, 0x5B /* [ */,
        0x7E /* ~ */, 0x3C /* < */, 0x5C /* \ */, 0x40 /* @ */,
        0x26 /* & */, 0x3D /* = */, 0x24 /* $ */:
        return true
      default:
        continue
      }
    }
    return raw.contains("://") || raw.contains("www.")
  }

  private static func wrapHighlightMatches(in input: String, using regex: NSRegularExpression) -> String {
    let ns = input as NSString
    let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
    guard !matches.isEmpty else { return input }
    var out = input
    for m in matches.reversed() {
      let inner = ns.substring(with: m.range(at: 1))
      let replacement =
        inner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? inner : "\(highlightStartString)\(inner)\(highlightEndString)"
      out = (out as NSString).replacingCharacters(in: m.range, with: replacement)
    }
    return out
  }

  private static func replaceHtmlImgTags(in input: String) -> String {
    guard input.range(of: "<img", options: .caseInsensitive) != nil, let regex = htmlImgRegex else {
      return input
    }
    let ns = input as NSString
    let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
    guard !matches.isEmpty else { return input }
    var out = input
    for m in matches.reversed() {
      let attrs = ns.substring(with: m.range(at: 1))
      let attrsNS = attrs as NSString
      var alt = ""
      if let altRegex = htmlAltAttrRegex,
        let altMatch = altRegex.firstMatch(
          in: attrs, options: [], range: NSRange(location: 0, length: attrsNS.length))
      {
        if altMatch.range(at: 1).location != NSNotFound {
          alt = attrsNS.substring(with: altMatch.range(at: 1))
        } else if altMatch.range(at: 2).location != NSNotFound {
          alt = attrsNS.substring(with: altMatch.range(at: 2))
        }
      }
      out = (out as NSString).replacingCharacters(in: m.range, with: alt)
    }
    return out
  }

  private static func replaceHtmlAnchors(in input: String) -> String {
    guard input.range(of: "<a", options: .caseInsensitive) != nil, let regex = htmlAnchorRegex else {
      return input
    }
    let ns = input as NSString
    let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
    guard !matches.isEmpty else { return input }
    var out = input
    for m in matches.reversed() {
      let href: String
      if m.range(at: 1).location != NSNotFound {
        href = ns.substring(with: m.range(at: 1))
      } else if m.range(at: 2).location != NSNotFound {
        href = ns.substring(with: m.range(at: 2))
      } else {
        continue
      }
      var label = ns.substring(with: m.range(at: 3))
      label = replaceHtmlImgTags(in: label)
      if let b = htmlBoldRegex {
        label = b.stringByReplacingMatches(
          in: label, options: [], range: NSRange(location: 0, length: (label as NSString).length),
          withTemplate: "**$2**")
      }
      if let it = htmlItalicRegex {
        label = it.stringByReplacingMatches(
          in: label, options: [], range: NSRange(location: 0, length: (label as NSString).length),
          withTemplate: "*$2*")
      }
      if let code = htmlCodeRegex {
        label = code.stringByReplacingMatches(
          in: label, options: [], range: NSRange(location: 0, length: (label as NSString).length),
          withTemplate: "`$2`")
      }
      if let benign = htmlBenignTagRegex {
        label = benign.stringByReplacingMatches(
          in: label, options: [], range: NSRange(location: 0, length: (label as NSString).length),
          withTemplate: "")
      }
      label = label.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let cleanHref = href.trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: " ", with: "%20")
      let replacement: String
      if label.isEmpty {
        replacement = ""
      } else if cleanHref.isEmpty {
        replacement = label
      } else {
        let safeLabel = label.replacingOccurrences(of: "[", with: "\\[")
          .replacingOccurrences(of: "]", with: "\\]")
        replacement = "[\(safeLabel)](\(cleanHref))"
      }
      out = (out as NSString).replacingCharacters(in: m.range, with: replacement)
    }
    return out
  }

  private static func convertSimpleScript(_ inner: String, map: [Character: Character]) -> String? {
    let trimmed = inner.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 8 else { return nil }
    var converted = ""
    for ch in trimmed {
      guard let mapped = map[ch] else { return nil }
      converted.append(mapped)
    }
    return converted
  }

  /// Replaces HTML tags, `<a href>`, `<br>`, `==highlight==`, and HTML entities while protecting inline code spans.
  static func replaceHtmlAndEntities(in text: String) -> String {
    guard text.contains("<") || text.contains("&") || text.contains("==") else {
      return text
    }
    let transform: (String) -> String = { s in
      var out = s
      if out.contains("<") {
        if let regex = htmlCommentRegex {
          out = regex.stringByReplacingMatches(
            in: out, options: [], range: NSRange(location: 0, length: (out as NSString).length),
            withTemplate: "")
        }
        if let regex = htmlBreakRegex {
          out = regex.stringByReplacingMatches(
            in: out, options: [], range: NSRange(location: 0, length: (out as NSString).length),
            withTemplate: "\n")
        }
        out = replaceHtmlAnchors(in: out)
        out = replaceHtmlImgTags(in: out)
        if let regex = htmlBoldRegex {
          out = regex.stringByReplacingMatches(
            in: out, options: [], range: NSRange(location: 0, length: (out as NSString).length),
            withTemplate: "**$2**")
        }
        if let regex = htmlItalicRegex {
          out = regex.stringByReplacingMatches(
            in: out, options: [], range: NSRange(location: 0, length: (out as NSString).length),
            withTemplate: "*$2*")
        }
        if let regex = htmlStrikeRegex {
          out = regex.stringByReplacingMatches(
            in: out, options: [], range: NSRange(location: 0, length: (out as NSString).length),
            withTemplate: "~~$2~~")
        }
        if let regex = htmlCodeRegex {
          out = regex.stringByReplacingMatches(
            in: out, options: [], range: NSRange(location: 0, length: (out as NSString).length),
            withTemplate: "`$2`")
        }
        if let regex = htmlMarkRegex {
          out = wrapHighlightMatches(in: out, using: regex)
        }
        if let regex = htmlUnderlineRegex {
          out = regex.stringByReplacingMatches(
            in: out, options: [], range: NSRange(location: 0, length: (out as NSString).length),
            withTemplate: "$2")
        }
        if let regex = htmlSupRegex {
          let ns = out as NSString
          let matches = regex.matches(in: out, range: NSRange(location: 0, length: ns.length))
          for m in matches.reversed() {
            let inner = ns.substring(with: m.range(at: 1))
            let rep = convertSimpleScript(inner, map: superscriptMap) ?? inner
            out = (out as NSString).replacingCharacters(in: m.range, with: rep)
          }
        }
        if let regex = htmlSubRegex {
          let ns = out as NSString
          let matches = regex.matches(in: out, range: NSRange(location: 0, length: ns.length))
          for m in matches.reversed() {
            let inner = ns.substring(with: m.range(at: 1))
            let rep = convertSimpleScript(inner, map: subscriptMap) ?? inner
            out = (out as NSString).replacingCharacters(in: m.range, with: rep)
          }
        }
        if let regex = htmlSummaryRegex {
          out = regex.stringByReplacingMatches(
            in: out, options: [], range: NSRange(location: 0, length: (out as NSString).length),
            withTemplate: "**▸ $1**\n")
        }
        if let regex = htmlBenignTagRegex {
          out = regex.stringByReplacingMatches(
            in: out, options: [], range: NSRange(location: 0, length: (out as NSString).length),
            withTemplate: "")
        }
      }
      if out.contains("=="), let regex = markdownHighlightRegex {
        out = wrapHighlightMatches(in: out, using: regex)
      }
      if out.contains("&") {
        out = out
          .replacingOccurrences(of: "&nbsp;", with: "\u{00A0}", options: .caseInsensitive)
          .replacingOccurrences(of: "&#160;", with: "\u{00A0}")
          .replacingOccurrences(of: "&mdash;", with: "—")
          .replacingOccurrences(of: "&ndash;", with: "–")
          .replacingOccurrences(of: "&hellip;", with: "…")
          .replacingOccurrences(of: "&rarr;", with: "→")
          .replacingOccurrences(of: "&larr;", with: "←")
          .replacingOccurrences(of: "&harr;", with: "↔")
          .replacingOccurrences(of: "&rArr;", with: "⇒")
          .replacingOccurrences(of: "&lArr;", with: "⇐")
          .replacingOccurrences(of: "&hArr;", with: "⇔")
          .replacingOccurrences(of: "&times;", with: "×")
          .replacingOccurrences(of: "&divide;", with: "÷")
          .replacingOccurrences(of: "&plusmn;", with: "±")
          .replacingOccurrences(of: "&le;", with: "≤")
          .replacingOccurrences(of: "&ge;", with: "≥")
          .replacingOccurrences(of: "&ne;", with: "≠")
          .replacingOccurrences(of: "&approx;", with: "≈")
          .replacingOccurrences(of: "&equiv;", with: "≡")
          .replacingOccurrences(of: "&infin;", with: "∞")
          .replacingOccurrences(of: "&bull;", with: "•")
          .replacingOccurrences(of: "&middot;", with: "·")
          .replacingOccurrences(of: "&deg;", with: "°")
          .replacingOccurrences(of: "&copy;", with: "©")
          .replacingOccurrences(of: "&reg;", with: "®")
          .replacingOccurrences(of: "&trade;", with: "™")
          .replacingOccurrences(of: "&lt;", with: "<")
          .replacingOccurrences(of: "&gt;", with: ">")
          .replacingOccurrences(of: "&quot;", with: "\"")
          .replacingOccurrences(of: "&#39;", with: "'")
          .replacingOccurrences(of: "&#039;", with: "'")
          .replacingOccurrences(of: "&apos;", with: "'")
          .replacingOccurrences(of: "&amp;", with: "&")
      }
      return out
    }
    guard text.contains("`") else { return transform(text) }
    return MarkdownContentView.splitCodeSpans(in: text).map {
      $0.isCode ? $0.content : transform($0.content)
    }.joined()
  }

  /// Unwraps bold text mistakenly wrapped in backticks (`** text **` -> **text**).
  private static func unwrapBacktickBold(in text: String) -> String {
    guard text.contains("`") && text.contains("**") else { return text }
    return MarkdownContentView.splitCodeSpans(in: text).map { segment in
      guard segment.isCode else { return segment.content }
      var trimmed = segment.content
      while trimmed.hasPrefix("`") { trimmed.removeFirst() }
      while trimmed.hasSuffix("`") { trimmed.removeLast() }
      let innerTrimmed = trimmed.trimmingCharacters(in: .whitespaces)
      if innerTrimmed.hasPrefix("***") && innerTrimmed.hasSuffix("***") && innerTrimmed.count >= 6 {
        let body = innerTrimmed.dropFirst(3).dropLast(3).trimmingCharacters(in: .whitespaces)
        return "***\(body)***"
      } else if innerTrimmed.hasPrefix("**") && innerTrimmed.hasSuffix("**")
        && innerTrimmed.count >= 4
      {
        let body = innerTrimmed.dropFirst(2).dropLast(2).trimmingCharacters(in: .whitespaces)
        return "**\(body)**"
      }
      return segment.content
    }.joined()
  }

  /// Normalizes inner whitespace in bold markdown (`** text **` -> ` **text** `).
  private static func normalizeBoldSpaces(in text: String) -> String {
    guard text.contains("**"), let regex = boldPairRegex else { return text }
    let nsText = text as NSString
    let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
    guard !matches.isEmpty else { return text }
    var result = ""
    var lastEnd = 0
    for match in matches {
      let fullRange = match.range
      if fullRange.location > lastEnd {
        result += nsText.substring(
          with: NSRange(location: lastEnd, length: fullRange.location - lastEnd))
      }
      let stars = nsText.substring(with: match.range(at: 1))
      let inner = nsText.substring(with: match.range(at: 2))
      var leadingSpaces = ""
      var trailingSpaces = ""
      var trimmed = inner
      while let first = trimmed.first, first == " " || first == "\t" {
        leadingSpaces.append(first)
        trimmed.removeFirst()
      }
      while let last = trimmed.last, last == " " || last == "\t" {
        trailingSpaces.append(last)
        trimmed.removeLast()
      }
      if trimmed.isEmpty {
        result += nsText.substring(with: fullRange)
      } else {
        result += leadingSpaces + stars + trimmed + stars + trailingSpaces
      }
      lastEnd = fullRange.location + fullRange.length
    }
    if lastEnd < nsText.length {
      result += nsText.substring(with: NSRange(location: lastEnd, length: nsText.length - lastEnd))
    }
    return result
  }

  /// Fixes CommonMark 0.30 flanking rules for CJK emphasis (`**“中文”**`, `**(说明)**文本`) and range tildes (`1.5~2`).
  private static func fixCJKDelimiters(in text: String) -> (fixed: String, hasMarkers: Bool) {
    guard text.contains("*") || text.contains("_") || text.contains("~") else {
      return (text, false)
    }
    guard
      !text.contains(codeSpanPlaceholder) && !text.contains(protectedSpanPlaceholder)
        && !text.contains(bareURLPlaceholder)
    else { return (text, false) }

    let segments = MarkdownContentView.splitCodeSpans(in: text)
    var codeSpans: [String] = []
    var masked = ""
    for segment in segments {
      if segment.isCode {
        codeSpans.append(segment.content)
        masked.append(codeSpanPlaceholder)
      } else {
        masked += segment.content
      }
    }
    let (processed, hasMarkers) = processProtectedAndDelimiters(in: masked)
    var result = ""
    var idx = 0
    for ch in processed {
      if ch == codeSpanPlaceholder, idx < codeSpans.count {
        result += codeSpans[idx]
        idx += 1
      } else {
        result.append(ch)
      }
    }
    return (result, hasMarkers)
  }

  private static func processProtectedAndDelimiters(in text: String) -> (String, Bool) {
    let chars = Array(text)
    var protectedSpans: [String] = []
    var masked = ""
    var anyInnerMarkers = false
    var i = 0
    while i < chars.count {
      if chars[i] == "\\", i + 1 < chars.count {
        masked.append(chars[i])
        masked.append(chars[i + 1])
        i += 2
        continue
      }
      if chars[i] == "[", let linkMatch = scanMarkdownLink(in: chars, from: i) {
        let (fixedLabel, labelMarkers) = processProtectedAndDelimiters(in: linkMatch.label)
        if labelMarkers { anyInnerMarkers = true }
        protectedSpans.append("[\(fixedLabel)]\(linkMatch.destinationWithParens)")
        masked.append(protectedSpanPlaceholder)
        i = linkMatch.nextIndex
        continue
      }
      if chars[i] == "<", let autoEnd = scanAngleURL(in: chars, from: i) {
        protectedSpans.append(String(chars[i..<autoEnd]))
        masked.append(protectedSpanPlaceholder)
        i = autoEnd
        continue
      }
      if let bareEnd = scanBareURL(in: chars, from: i) {
        protectedSpans.append(String(chars[i..<bareEnd]))
        masked.append(bareURLPlaceholder)
        i = bareEnd
        continue
      }
      if chars[i] == "~" {
        var j = i
        while j < chars.count && chars[j] == "~" { j += 1 }
        if j - i == 1 {
          masked.append("\\")
          masked.append("~")
        } else {
          masked.append(contentsOf: chars[i..<j])
        }
        i = j
        continue
      }
      masked.append(chars[i])
      i += 1
    }
    let normalized = normalizeBoldSpaces(in: masked)
    let (processed, outerMarkers) = processDelimitersInSegment(normalized)
    if protectedSpans.isEmpty { return (processed, outerMarkers || anyInnerMarkers) }
    var restored = ""
    var spanIdx = 0
    for ch in processed {
      if (ch == protectedSpanPlaceholder || ch == bareURLPlaceholder),
        spanIdx < protectedSpans.count
      {
        restored += protectedSpans[spanIdx]
        spanIdx += 1
      } else {
        restored.append(ch)
      }
    }
    return (restored, outerMarkers || anyInnerMarkers)
  }

  private static func scanMarkdownLink(
    in chars: [Character], from start: Int
  ) -> (label: String, destinationWithParens: String, nextIndex: Int)? {
    guard start < chars.count, chars[start] == "[" else { return nil }
    var i = start + 1
    var bracketDepth = 1
    while i < chars.count {
      let ch = chars[i]
      if ch == "\\", i + 1 < chars.count {
        i += 2
        continue
      }
      if ch == "[" {
        bracketDepth += 1
      } else if ch == "]" {
        bracketDepth -= 1
        if bracketDepth == 0 { break }
      }
      i += 1
    }
    guard bracketDepth == 0, i + 1 < chars.count, chars[i + 1] == "(" else { return nil }
    let label = String(chars[(start + 1)..<i])
    let destOpenIdx = i + 1
    var j = destOpenIdx + 1
    var parenDepth = 1
    while j < chars.count {
      let ch = chars[j]
      if ch == "\\", j + 1 < chars.count {
        j += 2
        continue
      }
      if ch == "\n" || ch == "\r" { return nil }
      if ch == "(" {
        parenDepth += 1
      } else if ch == ")" {
        parenDepth -= 1
        if parenDepth == 0 {
          return (label, String(chars[destOpenIdx...j]), j + 1)
        }
      }
      j += 1
    }
    return nil
  }

  private static func scanAngleURL(in chars: [Character], from start: Int) -> Int? {
    guard start < chars.count, chars[start] == "<" else { return nil }
    let rest = String(chars[(start + 1)..<min(chars.count, start + 16)]).lowercased()
    guard
      rest.hasPrefix("https://") || rest.hasPrefix("http://") || rest.hasPrefix("file://")
        || rest.hasPrefix("modex-document://")
    else { return nil }
    var i = start + 1
    while i < chars.count {
      let ch = chars[i]
      if ch.isWhitespace || ch == "<" { return nil }
      if ch == ">" { return i + 1 }
      i += 1
    }
    return nil
  }

  private static func scanBareURL(in chars: [Character], from start: Int) -> Int? {
    if start > 0 {
      let prev = chars[start - 1]
      if prev.isLetter || prev.isNumber || prev == "_" { return nil }
    }
    let prefix = String(chars[start..<min(chars.count, start + 10)]).lowercased()
    let schemeLen: Int
    if prefix.hasPrefix("https://") {
      schemeLen = 8
    } else if prefix.hasPrefix("http://") || prefix.hasPrefix("file://") {
      schemeLen = 7
    } else {
      return nil
    }
    var i = start + schemeLen
    var parenDepth = 0
    var bracketDepth = 0
    while i < chars.count {
      let ch = chars[i]
      if ch.isWhitespace || ch == "<" || ch == ">" { break }
      if ch == "(" {
        parenDepth += 1
      } else if ch == ")" {
        if parenDepth == 0 { break }
        parenDepth -= 1
      } else if ch == "[" {
        bracketDepth += 1
      } else if ch == "]" {
        if bracketDepth == 0 { break }
        bracketDepth -= 1
      }
      i += 1
    }
    return i > start + schemeLen ? i : nil
  }

  private static func processDelimitersInSegment(_ text: String) -> (String, Bool) {
    var hasMarkers = false
    var result = text
    func isPunctOrSymbol(_ c: Character) -> Bool {
      c.isPunctuation || (c.isASCII && c.isSymbol) || c == codeSpanPlaceholder
        || c == protectedSpanPlaceholder
    }
    for regex in cjkDelimiterPatterns {
      let nsText = result as NSString
      let matches = regex.matches(in: result, range: NSRange(location: 0, length: nsText.length))
      guard !matches.isEmpty else { continue }
      var modified = ""
      var lastEnd = 0
      for match in matches {
        let fullRange = match.range
        if fullRange.location > lastEnd {
          modified += nsText.substring(
            with: NSRange(location: lastEnd, length: fullRange.location - lastEnd))
        }
        let openDelim = nsText.substring(with: match.range(at: 1))
        let innerText = nsText.substring(with: match.range(at: 2))
        let closeDelim = nsText.substring(with: match.range(at: 3))
        let prevChar: Character? =
          fullRange.location > 0
          ? nsText.substring(
            with: nsText.rangeOfComposedCharacterSequence(at: fullRange.location - 1)
          ).first : nil
        let nextCharIndex = fullRange.location + fullRange.length
        let nextChar: Character? =
          nextCharIndex < nsText.length
          ? nsText.substring(with: nsText.rangeOfComposedCharacterSequence(at: nextCharIndex)).first
          : nil
        var prefixMarker = ""
        var openMarker = ""
        var closeMarker = ""
        var suffixMarker = ""
        if let fi = innerText.first {
          if isPunctOrSymbol(fi) {
            if let p = prevChar, !p.isWhitespace && !isPunctOrSymbol(p) {
              prefixMarker = cjkDelimiterMarker
              hasMarkers = true
            }
          } else if !fi.isWhitespace {
            if let p = prevChar, isPunctOrSymbol(p) {
              openMarker = cjkDelimiterMarker
              hasMarkers = true
            }
          }
        }
        if let li = innerText.last {
          if isPunctOrSymbol(li) {
            if let n = nextChar, !n.isWhitespace && !isPunctOrSymbol(n) {
              suffixMarker = cjkDelimiterMarker
              hasMarkers = true
            }
          } else if !li.isWhitespace {
            if let n = nextChar, isPunctOrSymbol(n) {
              closeMarker = cjkDelimiterMarker
              hasMarkers = true
            }
          }
        }
        modified +=
          prefixMarker + openDelim + openMarker + innerText + closeMarker + closeDelim
          + suffixMarker
        lastEnd = fullRange.location + fullRange.length
      }
      if lastEnd < nsText.length {
        modified += nsText.substring(
          with: NSRange(location: lastEnd, length: nsText.length - lastEnd))
      }
      result = modified
    }
    return (result, hasMarkers)
  }

  private static func processBareLatexPreservingCodeSpans(in text: String) -> String {
    guard text.contains("\\") else { return text }
    guard text.contains("`") else { return MathSymbolProcessor.processBareLatex(text) }
    return MarkdownContentView.splitCodeSpans(in: text).map {
      $0.isCode ? $0.content : MathSymbolProcessor.processBareLatex($0.content)
    }.joined()
  }

  private static func buildStyledAttributedString(
    _ text: String,
    fontSize: CGFloat,
    baseWeight: Font.Weight,
    isDark: Bool,
    allowDocumentLinks: Bool
  ) -> (attributed: AttributedString, hasCode: Bool) {
    let inlineCodeColor = isDark ? darkInlineCodeColor : lightInlineCodeColor
    let highlightBgColor = isDark ? darkHighlightBg : lightHighlightBg

    let cleanedHtml = replaceHtmlAndEntities(in: text)
    let unwrapped = unwrapBacktickBold(in: cleanedHtml)
    let (preprocessed, hasMarkers) = fixCJKDelimiters(in: unwrapped)

    var styled =
      (try? AttributedString(
        markdown: preprocessed,
        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(
        unwrapped
          .replacingOccurrences(of: highlightStartString, with: "")
          .replacingOccurrences(of: highlightEndString, with: "")
      )

    if hasMarkers {
      while let range = styled.range(of: cjkDelimiterMarker) {
        styled.removeSubrange(range)
      }
    }

    // Upgrade `==highlight==` / `<mark>` sentinel ranges to soft amber highlights.
    if unwrapped.contains(highlightStartMarker) || unwrapped.contains(highlightEndMarker) {
      while let startRange = styled.range(of: highlightStartString) {
        let tail = styled[startRange.upperBound..<styled.endIndex]
        guard let endRange = tail.range(of: highlightEndString) else {
          styled.removeSubrange(startRange)
          continue
        }
        let innerRange = startRange.upperBound..<endRange.lowerBound
        if styled[innerRange].range(of: highlightStartString) != nil {
          styled.removeSubrange(startRange)
          continue
        }
        let subRuns = styled[innerRange].runs.map { run in
          (
            range: run.range,
            isCode: run.inlinePresentationIntent?.contains(.code) == true,
            isBold: (run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
              || baseWeight == .bold,
            isItalic: run.inlinePresentationIntent?.contains(.emphasized) == true
          )
        }
        for sub in subRuns where !sub.isCode {
          styled[sub.range].backgroundColor = highlightBgColor
          let w: Font.Weight = sub.isBold ? .bold : (baseWeight == .regular ? .medium : baseWeight)
          var f = Font.system(size: fontSize, weight: w)
          if sub.isItalic { f = f.italic() }
          styled[sub.range].font = f
        }
        if let freshStart = styled.range(of: highlightStartString) {
          if let freshEnd = styled[freshStart.upperBound..<styled.endIndex].range(
            of: highlightEndString)
          {
            styled.removeSubrange(freshEnd)
          }
          if let startToRemove = styled.range(of: highlightStartString) {
            styled.removeSubrange(startToRemove)
          }
        }
      }
      while let strayEnd = styled.range(of: highlightEndString) {
        styled.removeSubrange(strayEnd)
      }
    }

    var hasCode = false
    let runsSnapshot = styled.runs.map { run in
      (range: run.range, link: run.link, intent: run.inlinePresentationIntent)
    }
    for run in runsSnapshot {
      let intent = run.intent
      let isCode = intent?.contains(.code) == true
      let isBold = (intent?.contains(.stronglyEmphasized) == true) || baseWeight == .bold
      let isItalic = intent?.contains(.emphasized) == true
      let isStrike = intent?.contains(.strikethrough) == true

      if let link = run.link {
        let linkWeight: Font.Weight =
          isBold ? .bold : (baseWeight == .regular ? .medium : baseWeight)
        var linkFont: Font =
          isCode
          ? .system(size: fontSize * 0.88, weight: linkWeight, design: .monospaced)
          : .system(size: fontSize, weight: linkWeight)
        if isItalic { linkFont = linkFont.italic() }

        if let reference = DocumentReference(url: link) {
          if allowDocumentLinks {
            styled[run.range].link = reference.localURL
            styled[run.range].foregroundColor = .blue
            styled[run.range].font = linkFont
          } else {
            styled[run.range].link = nil
            if isBold || isItalic || baseWeight != .regular {
              var plainFont = Font.system(size: fontSize, weight: isBold ? .bold : baseWeight)
              if isItalic { plainFont = plainFont.italic() }
              styled[run.range].font = plainFont
            }
          }
        } else if ["https", "http"].contains(link.scheme?.lowercased() ?? "") {
          styled[run.range].foregroundColor = .blue
          styled[run.range].font = linkFont
        } else {
          styled[run.range].link = nil
          if isBold || isItalic || baseWeight != .regular {
            var plainFont = Font.system(size: fontSize, weight: isBold ? .bold : baseWeight)
            if isItalic { plainFont = plainFont.italic() }
            styled[run.range].font = plainFont
          }
        }
        if isStrike { styled[run.range].strikethroughStyle = .single }
      } else if isCode {
        hasCode = true
        let codeWeight: Font.Weight = isBold ? .bold : .medium
        styled[run.range].font = .system(
          size: fontSize * 0.88, weight: codeWeight, design: .monospaced)
        styled[run.range].foregroundColor = inlineCodeColor
        if isStrike { styled[run.range].strikethroughStyle = .single }
        if #unavailable(iOS 18.0) {
          styled[run.range].backgroundColor =
            isDark ? Color.white.opacity(0.11) : Color.primary.opacity(0.068)
        }
      } else {
        if isBold || isItalic || baseWeight != .regular {
          var runFont = Font.system(size: fontSize, weight: isBold ? .bold : baseWeight)
          if isItalic { runFont = runFont.italic() }
          styled[run.range].font = runFont
        }
        if isStrike {
          styled[run.range].strikethroughStyle = .single
          styled[run.range].foregroundColor = .secondary
        }
      }
    }

    return (styled, hasCode)
  }

  private static func appendCodePillSegments(
    for range: Range<AttributedString.Index>,
    in styled: AttributedString,
    fontSize: CGFloat,
    supportsPills: Bool,
    into segments: inout [Segment],
    nextSpanID: inout Int,
    hasInlineCodeOut: inout Bool
  ) {
    guard range.lowerBound < range.upperBound else { return }
    let slice = styled[range]
    guard supportsPills else {
      segments.append(.text(AttributedString(slice), codeSpanID: nil))
      return
    }
    let sliceHasCode = slice.runs.contains {
      $0.link == nil && $0.inlinePresentationIntent?.contains(.code) == true
    }
    guard sliceHasCode else {
      segments.append(.text(AttributedString(slice), codeSpanID: nil))
      return
    }

    hasInlineCodeOut = true
    let chars = styled.characters
    var plainStart = range.lowerBound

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
      s.font = .system(size: fontSize * scale, design: .monospaced)
      buf.append(s)
    }

    var pendingPlain = AttributedString()
    for run in slice.runs
    where run.link == nil && run.inlinePresentationIntent?.contains(.code) == true {
      if plainStart < run.range.lowerBound {
        pendingPlain.append(AttributedString(styled[plainStart..<run.range.lowerBound]))
      }
      if run.range.lowerBound > chars.startIndex {
        appendSpacer(
          chars[chars.index(before: run.range.lowerBound)], isLeading: true, into: &pendingPlain)
      }
      if !pendingPlain.characters.isEmpty {
        segments.append(.text(pendingPlain, codeSpanID: nil))
        pendingPlain = AttributedString()
      }
      segments.append(.text(AttributedString(styled[run.range]), codeSpanID: nextSpanID))
      nextSpanID += 1
      if run.range.upperBound < chars.endIndex {
        appendSpacer(chars[run.range.upperBound], isLeading: false, into: &pendingPlain)
      }
      plainStart = run.range.upperBound
    }
    if plainStart < range.upperBound {
      pendingPlain.append(AttributedString(styled[plainStart..<range.upperBound]))
    }
    if !pendingPlain.characters.isEmpty {
      segments.append(.text(pendingPlain, codeSpanID: nil))
    }
  }

  static func prepare(
    _ raw: String,
    fontSize: CGFloat = 15.5,
    baseWeight: Font.Weight = .regular,
    isDark: Bool,
    allowDocumentLinks: Bool,
    isStreaming: Bool
  ) -> Entry {
    let key = Key(
      raw: raw,
      sizeCenti: Int(fontSize * 100),
      baseWeight: baseWeight,
      isDark: isDark,
      allowDocumentLinks: allowDocumentLinks
    )
    if let cached = shared.get(key, isStreaming: isStreaming) {
      return cached
    }

    if !mayContainInlineMarkdown(raw) {
      var plainAttr = AttributedString(raw)
      if baseWeight != .regular {
        plainAttr.font = .system(size: fontSize, weight: baseWeight)
      }
      let plain = Entry(
        segments: [.text(plainAttr, codeSpanID: nil)],
        hasInlineCode: false)
      shared.set(key, entry: plain, isStreaming: isStreaming)
      return plain
    }

    let bareProcessed = processBareLatexPreservingCodeSpans(in: raw)
    let (styled, hasCode) = buildStyledAttributedString(
      bareProcessed,
      fontSize: fontSize,
      baseWeight: baseWeight,
      isDark: isDark,
      allowDocumentLinks: allowDocumentLinks
    )

    let entry: Entry
    let supportsPills: Bool
    if #available(iOS 18.0, *) { supportsPills = true } else { supportsPills = false }
    if !hasCode || !supportsPills {
      entry = Entry(segments: [.text(styled, codeSpanID: nil)], hasInlineCode: false)
    } else {
      var segments: [Segment] = []
      var nextSpanID = 0
      var hasInlineCodeOut = false
      appendCodePillSegments(
        for: styled.startIndex..<styled.endIndex,
        in: styled,
        fontSize: fontSize,
        supportsPills: true,
        into: &segments,
        nextSpanID: &nextSpanID,
        hasInlineCodeOut: &hasInlineCodeOut
      )
      entry = Entry(segments: segments, hasInlineCode: hasInlineCodeOut)
    }

    shared.set(key, entry: entry, isStreaming: isStreaming)
    return entry
  }

  @MainActor
  static func prepareWithInlineMath(
    _ raw: String,
    fontSize: CGFloat = 15.5,
    baseWeight: Font.Weight = .regular,
    isDark: Bool,
    allowDocumentLinks: Bool,
    isStreaming: Bool,
    inlineMathImages: [String: RenderedMathFormula],
    maxInlineWidth: CGFloat?,
    isShareExport: Bool = false,
    formulaSignature: String? = nil
  ) -> Entry {
    let widthBucket = maxInlineWidth.map { Int(($0 / 4.0).rounded()) * 4 } ?? -1
    let cacheKey: MathKey? = formulaSignature.map { sig in
      MathKey(
        raw: raw,
        sizeCenti: Int(fontSize * 100),
        baseWeight: baseWeight,
        isDark: isDark,
        allowDocumentLinks: allowDocumentLinks,
        widthBucket: widthBucket,
        isShareExport: isShareExport,
        formulaSignature: sig
      )
    }
    if let cacheKey, let cached = shared.getMath(cacheKey, isStreaming: isStreaming) {
      return cached
    }

    struct ExtractedInlineMath {
      let token: String
      let latex: String
      let isDisplay: Bool
      let fallback: String
    }

    let rawSegments = MathSymbolProcessor.splitInlineMathPreservingCodeSpans(in: raw)
    var extractedMath: [ExtractedInlineMath] = []
    var rebuilt = ""
    rebuilt.reserveCapacity(raw.count)

    for seg in rawSegments {
      switch seg {
      case .text(let s):
        rebuilt.append(processBareLatexPreservingCodeSpans(in: s))
      case .math(let latex, let isDisplay):
        let chunks = MathSymbolProcessor.inlineKaTeXChunks(latex, isDisplay: isDisplay)
        for (chunkIdx, chunk) in chunks.enumerated() {
          if chunkIdx > 0 {
            rebuilt.append("\u{200B}")
          }
          let token = "\u{E020}M\(extractedMath.count)\u{E021}"
          extractedMath.append(
            ExtractedInlineMath(
              token: token,
              latex: chunk.renderLatex,
              isDisplay: chunk.isDisplay,
              fallback: chunk.fallbackText
            )
          )
          rebuilt.append(token)
        }
      }
    }

    guard !extractedMath.isEmpty else {
      return prepare(
        raw,
        fontSize: fontSize,
        baseWeight: baseWeight,
        isDark: isDark,
        allowDocumentLinks: allowDocumentLinks,
        isStreaming: isStreaming
      )
    }

    var (styled, hasCode) = buildStyledAttributedString(
      rebuilt,
      fontSize: fontSize,
      baseWeight: baseWeight,
      isDark: isDark,
      allowDocumentLinks: allowDocumentLinks
    )

    func resolveFormula(for item: ExtractedInlineMath) -> RenderedMathFormula? {
      guard item.isDisplay || MathSymbolProcessor.shouldRenderInlineKaTeX(item.latex) else {
        return nil
      }
      let key = KaTeXRenderEngine.cacheKey(
        latex: item.latex,
        displayMode: item.isDisplay,
        fontSize: fontSize,
        isDark: isDark
      )
      if let hit = inlineMathImages[key] {
        return hit
      }
      return KaTeXRenderEngine.shared.cached(
        latex: item.latex,
        displayMode: item.isDisplay,
        fontSize: fontSize,
        isDark: isDark,
        includeDisk: isShareExport
      )
    }

    // Pass 1: replace uncached/fallback formulas in-place while preserving surrounding Markdown styling.
    var hasRenderedFormula = false
    for item in extractedMath {
      guard let tokenRange = styled.range(of: item.token) else { continue }
      if resolveFormula(for: item) != nil {
        hasRenderedFormula = true
        continue
      }
      let existingAttrs = styled[tokenRange].runs.first?.attributes ?? AttributeContainer()
      let replacement = AttributedString(item.fallback, attributes: existingAttrs)
      styled.replaceSubrange(tokenRange, with: replacement)
    }

    let supportsPills: Bool
    if #available(iOS 18.0, *) { supportsPills = true } else { supportsPills = false }

    if !hasRenderedFormula {
      let entry: Entry
      if !hasCode || !supportsPills {
        entry = Entry(segments: [.text(styled, codeSpanID: nil)], hasInlineCode: false)
      } else {
        var segments: [Segment] = []
        var nextSpanID = 0
        var hasInlineCodeOut = false
        appendCodePillSegments(
          for: styled.startIndex..<styled.endIndex,
          in: styled,
          fontSize: fontSize,
          supportsPills: true,
          into: &segments,
          nextSpanID: &nextSpanID,
          hasInlineCodeOut: &hasInlineCodeOut
        )
        entry = Entry(segments: segments, hasInlineCode: hasInlineCodeOut)
      }
      if let cacheKey {
        shared.setMath(cacheKey, entry: entry, isStreaming: isStreaming)
      }
      return entry
    }

    // Pass 2: locate stable token ranges after fallback text replacements and splice KaTeX images.
    var mathOverlays: [(range: Range<AttributedString.Index>, formula: RenderedMathFormula)] = []
    mathOverlays.reserveCapacity(extractedMath.count)
    for item in extractedMath {
      guard let tokenRange = styled.range(of: item.token),
        let formula = resolveFormula(for: item)
      else { continue }
      mathOverlays.append((range: tokenRange, formula: formula.fitted(maxWidth: maxInlineWidth)))
    }
    mathOverlays.sort { $0.range.lowerBound < $1.range.lowerBound }

    var segments: [Segment] = []
    segments.reserveCapacity(mathOverlays.count * 2 + 1)
    var nextSpanID = 0
    var hasInlineCodeOut = false
    var currentIndex = styled.startIndex

    for overlay in mathOverlays {
      guard overlay.range.lowerBound >= currentIndex else { continue }
      if overlay.range.lowerBound > currentIndex {
        appendCodePillSegments(
          for: currentIndex..<overlay.range.lowerBound,
          in: styled,
          fontSize: fontSize,
          supportsPills: supportsPills,
          into: &segments,
          nextSpanID: &nextSpanID,
          hasInlineCodeOut: &hasInlineCodeOut
        )
      }
      segments.append(.math(overlay.formula))
      currentIndex = overlay.range.upperBound
    }

    if currentIndex < styled.endIndex {
      appendCodePillSegments(
        for: currentIndex..<styled.endIndex,
        in: styled,
        fontSize: fontSize,
        supportsPills: supportsPills,
        into: &segments,
        nextSpanID: &nextSpanID,
        hasInlineCodeOut: &hasInlineCodeOut
      )
    }

    let entry = Entry(segments: segments, hasInlineCode: hasInlineCodeOut)
    if let cacheKey {
      shared.setMath(cacheKey, entry: entry, isStreaming: isStreaming)
    }
    return entry
  }

  static func buildText(from entry: Entry) -> Text {
    guard !entry.segments.isEmpty else { return Text("") }
    if entry.segments.count == 1, case .text(let attr, nil) = entry.segments[0] {
      return Text(attr)
    }
    var texts: [Text] = []
    texts.reserveCapacity(entry.segments.count)
    for seg in entry.segments {
      switch seg {
      case .text(let attr, let spanID):
        if let spanID, #available(iOS 18.0, *) {
          texts.append(Text(attr).customAttribute(InlineCodePillAttribute(spanID: spanID)))
        } else {
          texts.append(Text(attr))
        }
      case .math(let formula):
        texts.append(
          Text(Image(uiImage: formula.image))
            .baselineOffset(-formula.baselineFromBottom)
        )
      }
    }
    return balancedJoin(texts)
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

private struct MathAwareInlineText: View {
  let raw: String
  let fontSize: CGFloat
  let baseWeight: Font.Weight
  let isDark: Bool
  let allowDocumentLinks: Bool
  let isStreaming: Bool

  var body: some View {
    let complexFormulas = MathSymbolProcessor.complexInlineFormulas(in: raw)
    if complexFormulas.isEmpty {
      let entry = InlineMarkdownCache.prepare(
        raw,
        fontSize: fontSize,
        baseWeight: baseWeight,
        isDark: isDark,
        allowDocumentLinks: allowDocumentLinks,
        isStreaming: isStreaming
      )
      let richText = InlineMarkdownCache.buildText(from: entry)
      if entry.hasInlineCode, #available(iOS 18.0, *) {
        richText.textRenderer(InlineCodePillTextRenderer(isDark: isDark))
      } else {
        richText
      }
    } else {
      MathHydratedInlineText(
        raw: raw,
        complexFormulas: complexFormulas,
        fontSize: fontSize,
        baseWeight: baseWeight,
        isDark: isDark,
        allowDocumentLinks: allowDocumentLinks,
        isStreaming: isStreaming
      )
    }
  }
}

private struct MathHydratedInlineText: View {
  let raw: String
  let complexFormulas: [(latex: String, isDisplay: Bool)]
  let fontSize: CGFloat
  let baseWeight: Font.Weight
  let isDark: Bool
  let allowDocumentLinks: Bool
  let isStreaming: Bool

  @Environment(\.isShareExport) private var isShareExport
  @Environment(\.markdownAvailableWidth) private var markdownAvailableWidth
  @State private var inlineMathImages: [String: RenderedMathFormula] = [:]

  var body: some View {
    let formulaSignature: String = {
      var sig = String()
      sig.reserveCapacity(complexFormulas.count + 4)
      for item in complexFormulas {
        let key = KaTeXRenderEngine.cacheKey(
          latex: item.latex,
          displayMode: item.isDisplay,
          fontSize: fontSize,
          isDark: isDark
        )
        let available =
          inlineMathImages[key] != nil
          || KaTeXRenderEngine.shared.cached(
            latex: item.latex,
            displayMode: item.isDisplay,
            fontSize: fontSize,
            isDark: isDark,
            includeDisk: isShareExport
          ) != nil
        sig.append(available ? "1" : "0")
      }
      return sig
    }()
    let entry = InlineMarkdownCache.prepareWithInlineMath(
      raw,
      fontSize: fontSize,
      baseWeight: baseWeight,
      isDark: isDark,
      allowDocumentLinks: allowDocumentLinks,
      isStreaming: isStreaming,
      inlineMathImages: inlineMathImages,
      maxInlineWidth: markdownAvailableWidth,
      isShareExport: isShareExport,
      formulaSignature: formulaSignature
    )
    let richText = InlineMarkdownCache.buildText(from: entry)
    let taskKey = "\(raw)|\(Int((fontSize * 2).rounded()))|\(isDark)|\(isStreaming)"
    Group {
      if entry.hasInlineCode, #available(iOS 18.0, *) {
        richText.textRenderer(InlineCodePillTextRenderer(isDark: isDark))
      } else {
        richText
      }
    }
    .task(id: taskKey) {
      if isShareExport { return }
      var updated = inlineMathImages
      var changed = false
      var uncached: [(key: String, latex: String, isDisplay: Bool)] = []
      var seenUncachedKeys = Set<String>()
      for item in complexFormulas {
        let key = KaTeXRenderEngine.cacheKey(
          latex: item.latex,
          displayMode: item.isDisplay,
          fontSize: fontSize,
          isDark: isDark
        )
        if updated[key] != nil { continue }
        if let hit = KaTeXRenderEngine.shared.cached(
          latex: item.latex,
          displayMode: item.isDisplay,
          fontSize: fontSize,
          isDark: isDark
        ) {
          updated[key] = hit
          changed = true
        } else if seenUncachedKeys.insert(key).inserted {
          uncached.append((key: key, latex: item.latex, isDisplay: item.isDisplay))
        }
      }
      if changed {
        inlineMathImages = updated
      }
      guard !uncached.isEmpty else { return }
      if isStreaming {
        try? await Task.sleep(nanoseconds: 200_000_000)
        guard !Task.isCancelled else { return }
      }
      let targetSize = fontSize
      let targetDark = isDark
      let renderedBatch: [(String, RenderedMathFormula)] = await withTaskGroup(
        of: (String, RenderedMathFormula?).self
      ) { group in
        for item in uncached {
          group.addTask {
            let rendered = await KaTeXRenderEngine.shared.render(
              latex: item.latex,
              displayMode: item.isDisplay,
              fontSize: targetSize,
              isDark: targetDark
            )
            return (item.key, rendered)
          }
        }
        var results: [(String, RenderedMathFormula)] = []
        results.reserveCapacity(uncached.count)
        for await (key, rendered) in group {
          if let rendered {
            results.append((key, rendered))
          }
        }
        return results
      }
      guard !Task.isCancelled, !renderedBatch.isEmpty else { return }
      for (key, rendered) in renderedBatch {
        updated[key] = rendered
      }
      inlineMathImages = updated
    }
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
  let fontScale: CGFloat
  let availableWidth: CGFloat?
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
      && abs(lhs.fontScale - rhs.fontScale) < 0.001
      && lhs.availableWidth == rhs.availableWidth
  }

  var body: some View {
    content()
  }
}

// MARK: - Per-Language Code Block Resolver (Zero Magenta/Purple/Pink)

struct CodeLanguageStyle {
  let displayName: String
  let icon: String
  let accent: Color

  static func resolve(_ raw: String) -> CodeLanguageStyle {
    let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    switch key {
    case "swift":
      return .init(displayName: "Swift", icon: "swift", accent: Color(red: 0.94, green: 0.35, blue: 0.16))
    case "python", "py", "python3":
      return .init(displayName: "Python", icon: "chevron.left.forwardslash.chevron.right", accent: Color(red: 0.22, green: 0.50, blue: 0.78))
    case "typescript", "ts", "tsx":
      return .init(displayName: key == "tsx" ? "TSX" : "TypeScript", icon: "t.square.fill", accent: Color(red: 0.19, green: 0.47, blue: 0.78))
    case "javascript", "js", "jsx", "mjs", "cjs":
      return .init(displayName: key == "jsx" ? "JSX" : "JavaScript", icon: "curlybraces", accent: Color(red: 0.85, green: 0.65, blue: 0.08))
    case "go", "golang":
      return .init(displayName: "Go", icon: "bolt.horizontal.fill", accent: Color(red: 0.00, green: 0.68, blue: 0.84))
    case "rust", "rs":
      return .init(displayName: "Rust", icon: "gearshape.2.fill", accent: Color(red: 0.82, green: 0.39, blue: 0.18))
    case "bash", "sh", "zsh", "shell", "console", "terminal":
      return .init(displayName: key == "zsh" ? "Zsh" : "Shell", icon: "terminal.fill", accent: Color(red: 0.18, green: 0.66, blue: 0.44))
    case "json", "jsonc", "jsonl":
      return .init(displayName: "JSON", icon: "curlybraces.square", accent: Color(red: 0.86, green: 0.58, blue: 0.10))
    case "yaml", "yml":
      return .init(displayName: "YAML", icon: "list.bullet.indent", accent: Color(red: 0.16, green: 0.62, blue: 0.64))
    case "toml", "ini", "conf", "env":
      return .init(displayName: key.uppercased(), icon: "slider.horizontal.3", accent: Color(red: 0.44, green: 0.50, blue: 0.58))
    case "sql", "sqlite", "postgres", "postgresql", "mysql":
      return .init(displayName: "SQL", icon: "cylinder.split.1x2.fill", accent: Color(red: 0.12, green: 0.56, blue: 0.76))
    case "html", "htm", "xml", "svg":
      return .init(displayName: key.uppercased(), icon: "chevron.left.slash.chevron.right", accent: Color(red: 0.88, green: 0.36, blue: 0.18))
    case "css", "scss", "sass", "less":
      return .init(displayName: key.uppercased(), icon: "paintbrush.fill", accent: Color(red: 0.18, green: 0.52, blue: 0.90))
    case "markdown", "md", "mdx":
      return .init(displayName: "Markdown", icon: "doc.richtext", accent: .indigo)
    case "c", "h":
      return .init(displayName: "C", icon: "cpu", accent: Color(red: 0.34, green: 0.48, blue: 0.70))
    case "cpp", "c++", "cc", "cxx", "hpp", "objc", "objective-c":
      return .init(displayName: key.hasPrefix("obj") ? "Obj-C" : "C++", icon: "cpu.fill", accent: Color(red: 0.24, green: 0.44, blue: 0.78))
    case "java", "kotlin", "kt":
      return .init(displayName: key.hasPrefix("k") ? "Kotlin" : "Java", icon: "cup.and.saucer.fill", accent: Color(red: 0.84, green: 0.46, blue: 0.16))
    case "docker", "dockerfile":
      return .init(displayName: "Dockerfile", icon: "shippingbox.fill", accent: Color(red: 0.14, green: 0.58, blue: 0.88))
    case "diff", "patch":
      return .init(displayName: "Diff", icon: "plus.forwardslash.minus", accent: Color(red: 0.20, green: 0.66, blue: 0.42))
    case "latex", "tex":
      return .init(displayName: "LaTeX", icon: "function", accent: .teal)
    case "math", "katex":
      return .init(displayName: key == "katex" ? "KaTeX" : "Math", icon: "function", accent: .teal)
    case "mermaid":
      return .init(displayName: "Mermaid", icon: "point.3.connected.trianglepath.dotted", accent: .teal)
    case "ruby", "rb":
      return .init(displayName: "Ruby", icon: "diamond.fill", accent: Color(red: 0.80, green: 0.22, blue: 0.20))
    case "":
      return .init(displayName: String(localized: "代码"), icon: "doc.plaintext", accent: .indigo)
    default:
      return .init(displayName: raw, icon: "chevron.left.forwardslash.chevron.right", accent: .indigo)
    }
  }
}

// MARK: - Frontmatter Collapse & Swipeable Carousel

private struct FrontmatterCollapseView: View {
  let content: String
  let lineCount: Int
  let fontScale: CGFloat
  @State private var isExpanded = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.92)) {
          isExpanded.toggle()
        }
      } label: {
        HStack(spacing: 7) {
          Image(systemName: "slider.horizontal.3")
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(.secondary)
          Text("已自动隐藏文档配置与排版样式 (\(lineCount)行)")
            .font(.system(size: 12 * min(1.1, fontScale), weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
          Spacer(minLength: 4)
          Image(systemName: "chevron.down")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary.opacity(0.8))
            .rotationEffect(.degrees(isExpanded ? 180 : 0))
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(
          Color(uiColor: .tertiarySystemFill),
          in: RoundedRectangle(cornerRadius: 9, style: .continuous))
      }
      .buttonStyle(.plain)

      if isExpanded {
        ScrollView(.horizontal, showsIndicators: false) {
          Text(verbatim: content)
            .font(.system(size: 11.5 * fontScale, design: .monospaced))
            .foregroundStyle(.primary.opacity(0.85))
            .padding(10)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(
          Color(uiColor: .tertiarySystemBackground),
          in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(Color.secondary.opacity(0.2), lineWidth: 0.7)
        )
        .transition(.opacity.combined(with: .move(edge: .top)))
      }
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
  }
}

private struct MarkdownCarouselView<SlideContent: View>: View {
  let slides: [MarkdownCarouselSlide]
  let renderSlide: (String) -> SlideContent
  @State private var currentIndex = 0
  @State private var slideDirection: CGFloat = 1

  private var safeIndex: Int {
    guard !slides.isEmpty else { return 0 }
    return min(max(0, currentIndex), slides.count - 1)
  }

  private func goToPrevious() {
    guard safeIndex > 0 else { return }
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    slideDirection = -1
    withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
      currentIndex = safeIndex - 1
    }
  }

  private func goToNext() {
    guard safeIndex < slides.count - 1 else { return }
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    slideDirection = 1
    withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
      currentIndex = safeIndex + 1
    }
  }

  var body: some View {
    if slides.isEmpty {
      EmptyView()
    } else {
      let currentSlide = slides[safeIndex]
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 8) {
          HStack(spacing: 6) {
            Image(systemName: "photo.stack.fill")
              .font(.system(size: 12.5, weight: .semibold))
              .foregroundStyle(.blue)
            Text(currentSlide.title ?? String(localized: "轮播内容"))
              .font(.system(size: 12.5, weight: .semibold))
              .foregroundStyle(.primary)
              .lineLimit(1)
            Text("\(safeIndex + 1) / \(slides.count)")
              .font(.system(size: 11, weight: .bold, design: .monospaced))
              .foregroundStyle(.secondary)
              .padding(.horizontal, 7)
              .padding(.vertical, 2)
              .background(Color.secondary.opacity(0.12), in: Capsule())
              .fixedSize()
          }
          Spacer(minLength: 4)
          HStack(spacing: 6) {
            Button(action: goToPrevious) {
              Image(systemName: "chevron.left")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(safeIndex > 0 ? Color.primary : Color.secondary.opacity(0.35))
                .frame(width: 28, height: 26)
                .background(
                  Color(uiColor: .tertiarySystemFill).opacity(safeIndex > 0 ? 1 : 0.4),
                  in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(safeIndex == 0)
            .accessibilityLabel("上一页")

            Button(action: goToNext) {
              Image(systemName: "chevron.right")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(
                  safeIndex < slides.count - 1 ? Color.primary : Color.secondary.opacity(0.35)
                )
                .frame(width: 28, height: 26)
                .background(
                  Color(uiColor: .tertiarySystemFill).opacity(safeIndex < slides.count - 1 ? 1 : 0.4),
                  in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(safeIndex >= slides.count - 1)
            .accessibilityLabel("下一页")
          }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(uiColor: .tertiarySystemBackground).opacity(0.85))

        Divider().opacity(0.35)

        VStack(alignment: .leading, spacing: 8) {
          renderSlide(currentSlide.content)
            .id(currentSlide.id)
            .transition(
              .asymmetric(
                insertion: .opacity.combined(with: .offset(x: slideDirection * 18)),
                removal: .opacity.combined(with: .offset(x: -slideDirection * 18))
              )
            )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 20).onEnded { value in
            let horizontal = value.translation.width
            let vertical = value.translation.height
            if abs(horizontal) > abs(vertical) * 1.4 {
              if horizontal < -35 {
                goToNext()
              } else if horizontal > 35 {
                goToPrevious()
              }
            }
          }
        )

        if slides.count > 1 {
          HStack(spacing: 5) {
            ForEach(0..<slides.count, id: \.self) { idx in
              Capsule()
                .fill(idx == safeIndex ? Color.blue : Color.secondary.opacity(0.26))
                .frame(width: idx == safeIndex ? 18 : 6, height: 6)
                .onTapGesture {
                  guard idx != safeIndex else { return }
                  UIImpactFeedbackGenerator(style: .light).impactOccurred()
                  slideDirection = idx > safeIndex ? 1 : -1
                  withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
                    currentIndex = idx
                  }
                }
            }
          }
          .frame(maxWidth: .infinity, alignment: .center)
          .padding(.top, 2)
          .padding(.bottom, 10)
        }
      }
      .background(Color(uiColor: .secondarySystemGroupedBackground))
      .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .stroke(Color.secondary.opacity(0.20), lineWidth: 0.9)
      )
    }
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
  @Environment(\.markdownAvailableWidth) private var markdownAvailableWidth
  @AppStorage("ui.fontSizeScale") private var fontSizeScaleKey = "standard"

  private var fontScale: CGFloat {
    exporting ? 1.0 : ModexFontScale.multiplier(for: fontSizeScaleKey)
  }

  private static func primaryCodeLanguage(_ lang: String) -> String {
    lang
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .split(whereSeparator: { $0.isWhitespace })
      .first
      .map { String($0).lowercased() } ?? ""
  }

  private func mayContainMath(in blocks: [MarkdownBlock]) -> Bool {
    if source.contains("$") || source.contains(#"\["#) || source.contains(#"\("#)
      || source.contains(#"\begin{"#)
    {
      return true
    }
    return blocks.contains { block in
      switch block {
      case .mathBlock:
        return true
      case .codeBlock(_, let lang, _):
        let primary = Self.primaryCodeLanguage(lang)
        return primary == "math" || primary == "katex" || primary == "latex" || primary == "tex"
      default:
        return false
      }
    }
  }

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
    let scale = fontScale
    let hasMath = mayContainMath(in: blocks)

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
          resolvedImage: blockImage,
          fontScale: scale,
          availableWidth: markdownAvailableWidth
        ) {
          render(block, isStreamingTail: isTailStreaming, resolvedImage: blockImage, scale: scale)
        }
        .equatable()
      }
    }
    .font(.system(size: 15.5 * scale)).lineSpacing(3 * scale)
    .onAppear {
      if !exporting && hasMath {
        KaTeXRenderEngine.shared.prewarmIfNeeded()
      }
    }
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
  private func inlineView(
    _ raw: String,
    fontSize: CGFloat? = nil,
    baseWeight: Font.Weight = .regular,
    isStreaming: Bool
  ) -> some View {
    let resolvedSize = fontSize ?? (15.5 * fontScale)
    MathAwareInlineText(
      raw: raw,
      fontSize: resolvedSize,
      baseWeight: baseWeight,
      isDark: scheme == .dark,
      allowDocumentLinks: openDocument != nil,
      isStreaming: isStreaming
    )
  }

  @ViewBuilder private func nested(_ text: String, isStreaming: Bool) -> some View {
    if depth < 4 {
      ChatMarkdown(
        source: text, streaming: isStreaming, openDocument: openDocument, openImage: openImage,
        depth: depth + 1, images: images, loadingImages: loadingImages,
        onRetryImages: onRetryImages
      )
      .environment(\.markdownAvailableWidth, markdownAvailableWidth.map { max($0 - 24, 140) })
    } else {
      inlineView(text, isStreaming: isStreaming)
    }
  }

  @ViewBuilder private func render(
    _ block: MarkdownBlock,
    isStreamingTail: Bool,
    resolvedImage: UIImage?,
    scale: CGFloat
  ) -> some View {
    switch block {
    case .heading(_, let level, let text):
      let hSize: CGFloat = ([1: 20, 2: 18, 3: 16, 4: 15][level] ?? 14) * scale
      inlineView(text, fontSize: hSize, baseWeight: .bold, isStreaming: isStreamingTail)
        .font(.system(size: hSize, weight: .bold))
        .padding(.top, level <= 2 ? 6 : 2).padding(.bottom, 2)
    case .divider: Divider()
    case .paragraph(_, let text):
      let complexFormulas = MathSymbolProcessor.complexInlineFormulas(in: text)
      if !complexFormulas.isEmpty {
        MathHydratedInlineText(
          raw: text,
          complexFormulas: complexFormulas,
          fontSize: 15.5 * scale,
          baseWeight: .regular,
          isDark: scheme == .dark,
          allowDocumentLinks: openDocument != nil,
          isStreaming: isStreamingTail
        )
        .fixedSize(horizontal: false, vertical: true)
      } else {
        let entry = InlineMarkdownCache.prepare(
          text,
          fontSize: 15.5 * scale,
          baseWeight: .regular,
          isDark: scheme == .dark,
          allowDocumentLinks: openDocument != nil,
          isStreaming: isStreamingTail
        )
        if entry.hasVisibleContent {
          let richText = InlineMarkdownCache.buildText(from: entry)
          if entry.hasInlineCode, #available(iOS 18.0, *) {
            richText
              .textRenderer(InlineCodePillTextRenderer(isDark: scheme == .dark))
              .fixedSize(horizontal: false, vertical: true)
          } else {
            richText.fixedSize(horizontal: false, vertical: true)
          }
        }
      }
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
              .font(.system(size: 14 * scale)).foregroundStyle(mark == "[x] " ? Color.green : .secondary)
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
      let primaryLang = Self.primaryCodeLanguage(lang)
      if primaryLang == "mermaid" {
        if exporting {
          shareExportPlaceholder(
            String(localized: "Mermaid 图表，请在 App 中查看"),
            icon: "point.3.connected.trianglepath.dotted",
            scale: scale
          )
        } else {
          MermaidDiagramView(code: code, isStreaming: isStreamingTail, fontScale: scale)
        }
      } else if primaryLang == "math" || primaryLang == "katex" {
        switch LaTeXDocumentConverter.classifyLatexCodeBlock(code) {
        case .pureFormula(let latex):
          MathBlockView(latex: latex, bodyScale: scale, isStreaming: isStreamingTail)
        case .documentWithMath:
          if exporting {
            codePanel(lang, code, isStreaming: false, scale: scale)
          } else {
            LatexCodeBlockView(
              lang: primaryLang,
              code: code,
              kind: .documentWithMath,
              bodyScale: scale,
              codeScale: scale,
              isStreaming: isStreamingTail,
              openDocument: openDocument,
              openImage: openImage,
              depth: depth
            )
          }
        case .plainCode:
          codePanel(lang, code, isStreaming: isStreamingTail, scale: scale)
        }
      } else if primaryLang == "latex" || primaryLang == "tex" {
        switch LaTeXDocumentConverter.classifyLatexCodeBlock(code) {
        case .pureFormula(let latex):
          if exporting {
            MathBlockView(latex: latex, bodyScale: scale, isStreaming: false)
          } else {
            LatexCodeBlockView(
              lang: primaryLang,
              code: code,
              kind: .pureFormula(latex: latex),
              bodyScale: scale,
              codeScale: scale,
              isStreaming: isStreamingTail,
              openDocument: openDocument,
              openImage: openImage,
              depth: depth
            )
          }
        case .documentWithMath:
          if exporting {
            codePanel(lang, code, isStreaming: false, scale: scale)
          } else {
            LatexCodeBlockView(
              lang: primaryLang,
              code: code,
              kind: .documentWithMath,
              bodyScale: scale,
              codeScale: scale,
              isStreaming: isStreamingTail,
              openDocument: openDocument,
              openImage: openImage,
              depth: depth
            )
          }
        case .plainCode:
          codePanel(lang, code, isStreaming: isStreamingTail, scale: scale)
        }
      } else {
        codePanel(lang, code, isStreaming: isStreamingTail, scale: scale)
      }
    case .mathBlock(_, let latex):
      MathBlockView(latex: latex, bodyScale: scale, isStreaming: isStreamingTail)
    case .frontmatter(_, let text, let lineCount):
      if exporting {
        codePanel("YAML", text, isStreaming: false, scale: scale)
      } else {
        FrontmatterCollapseView(content: text, lineCount: lineCount, fontScale: scale)
      }
    case .alert(_, let type, let content):
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 6) {
          Image(systemName: type.systemImage).font(.system(size: 13 * scale, weight: .semibold))
          Text(type.title).font(.system(size: 12.5 * scale, weight: .bold))
        }
        .foregroundStyle(type.accentColor)
        if !content.isEmpty {
          nested(content, isStreaming: isStreamingTail)
        }
      }
      .padding(.leading, 12)
      .padding(.trailing, 10)
      .padding(.vertical, 9)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(type.accentColor.opacity(0.08))
      .overlay(alignment: .leading) {
        Rectangle().fill(type.accentColor).frame(width: 3.5)
      }
      .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    case .blockquote(_, let content):
      VStack(alignment: .leading, spacing: 0) {
        if !content.isEmpty {
          nested(content, isStreaming: isStreamingTail)
        }
      }
      .padding(.leading, 12)
      .padding(.trailing, 10)
      .padding(.vertical, 8)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.secondary.opacity(0.06))
      .overlay(alignment: .leading) {
        Rectangle().fill(Color.secondary.opacity(0.4)).frame(width: 3.5)
      }
      .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    case .details(_, let summary, let content, let isOpen, _):
      if exporting {
        inlineView(summary, isStreaming: false).bold()
        nested(content, isStreaming: false)
      } else {
        DetailBlock(initial: isOpen) {
          inlineView(summary, fontSize: 15 * scale, baseWeight: .semibold, isStreaming: isStreamingTail)
        } content: {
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
              inlineView(
                row.indices.contains(col) ? row[col] : "",
                fontSize: 13 * scale,
                baseWeight: isHeader ? .bold : .regular,
                isStreaming: isTailRow
              )
                .font(.system(size: 13 * scale, weight: isHeader ? .bold : .regular))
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
              CopiedHUD.show(String(localized: "已拷贝图片"))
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
      } else if let remoteURL = URL(string: path),
        ["http", "https"].contains(remoteURL.scheme?.lowercased() ?? "")
      {
        let labelText = alt.isEmpty ? (remoteURL.host ?? String(localized: "打开链接")) : alt
        Link(destination: remoteURL) {
          HStack(spacing: 5) {
            Image(systemName: "arrow.up.right.square")
              .font(.system(size: 11.5, weight: .medium))
            Text(verbatim: labelText)
              .font(.system(size: 12.5, weight: .medium))
              .lineLimit(1)
          }
          .foregroundStyle(.blue)
          .padding(.horizontal, 10)
          .padding(.vertical, 5)
          .background(Color.blue.opacity(scheme == .dark ? 0.14 : 0.08), in: Capsule())
        }
      } else {
        Label(alt.isEmpty ? String(localized: "图片 · 在电脑查看") : alt, systemImage: "photo")
          .foregroundStyle(.secondary)
      }
    case .agentEmbed(_, let text), .pluginCard(_, let text), .automationCard(_, let text):
      Label(text, systemImage: "rectangle.on.rectangle").font(.footnote).foregroundStyle(.secondary)
    case .carousel(_, let slides):
      if exporting {
        ForEach(slides) { slide in
          inlineView(slide.title ?? String(localized: "内容"), isStreaming: false).bold()
          nested(slide.content, isStreaming: false)
        }
      } else {
        MarkdownCarouselView(slides: slides) { content in
          nested(content, isStreaming: false)
        }
      }
    }
  }

  private func shareExportPlaceholder(_ text: String, icon: String, scale: CGFloat) -> some View {
    HStack(spacing: 8) {
      Image(systemName: icon)
        .font(.system(size: 13 * scale, weight: .semibold))
        .foregroundStyle(.teal)
      Text(text)
        .font(.system(size: 13 * scale, weight: .medium))
        .foregroundStyle(.secondary)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .background(Color(uiColor: .tertiarySystemBackground).opacity(0.65))
    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .stroke(Color.primary.opacity(scheme == .dark ? 0.12 : 0.08), lineWidth: 0.7)
    )
  }

  private func codePanel(_ lang: String, _ code: String, isStreaming: Bool, scale: CGFloat) -> some View {
    let style = CodeLanguageStyle.resolve(lang)
    return VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 7) {
        Image(systemName: style.icon)
          .font(.system(size: 11.5, weight: .semibold))
          .foregroundStyle(style.accent)
        Text(style.displayName)
          .font(.system(size: 11, weight: .bold, design: .monospaced))
          .foregroundStyle(.secondary)
          .lineLimit(1)
        Spacer()
        if !exporting {
          Button {
            UIPasteboard.general.string = code.hasSuffix("\n") ? code : code + "\n"
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            CopiedHUD.show(String(localized: "已复制代码"))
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
        isShareExport: exporting,
        fontSize: 12.5 * scale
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
  let fontSize: CGFloat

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
          .font(.system(size: fontSize, design: .monospaced))
          .padding(12)
      } else {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(chunks.enumerated()), id: \.offset) { _, chunk in
            Text(chunk)
              .font(.system(size: fontSize, design: .monospaced))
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

private struct DetailBlock<Summary: View, Content: View>: View {
  let summary: Summary
  let content: Content
  @State private var expanded: Bool
  init(initial: Bool, @ViewBuilder summary: () -> Summary, @ViewBuilder content: () -> Content) {
    self.summary = summary()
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
