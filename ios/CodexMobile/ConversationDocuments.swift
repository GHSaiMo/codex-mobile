// Adapted from Multigravity's ArtifactPreviewCardView, MarkdownViewerSheet and
// MessageShareCardSheet. See ../Multigravity-LICENSE.txt.
import SwiftUI

// The gateway verifies attachment links against saved Codex replies. Browsing
// project source is a separate capability.
struct DocumentReference: Identifiable, Hashable {
  let path: String
  let line: Int?
  var id: String { path + "#" + String(line ?? 0) }
  var title: String { (path as NSString).lastPathComponent }
  var ext: String { (title as NSString).pathExtension.lowercased() }
  var isImage: Bool { ["jpg", "jpeg", "png", "gif", "webp"].contains(ext) }
  var isHTML: Bool { ["htm", "html"].contains(ext) }
  var binary: Bool { ["pdf", "docx", "pptx", "xlsx", "jpg", "jpeg", "png", "gif", "webp"].contains(ext) }
  var textDocument: Bool {
    ["md", "mdx", "markdown", "rmd", "rst", "txt", "csv", "tsv"].contains(ext)
  }

  func canPreview(documents: Bool, workspace: Bool) -> Bool {
    if binary || isHTML { return documents }
    return workspace || (textDocument && documents)
  }

  var icon: String {
    switch ext {
    case "jpg", "jpeg", "png", "gif", "webp": return "photo"
    case "xlsx", "csv", "tsv": return "tablecells"
    case "pdf": return "doc.richtext"
    case "pptx": return "rectangle.on.rectangle"
    case "htm", "html": return "globe"
    default: return "doc.text"
    }
  }
  var localURL: URL? {
    var c = URLComponents()
    c.scheme = "modex-document"
    c.host = "preview"
    c.queryItems = [URLQueryItem(name: "path", value: path)]
    if let line { c.fragment = "L\(line)" }
    return c.url
  }
  init?(url: URL) {
    guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
    var raw: String
    switch c.scheme?.lowercased() {
    case "modex-document":
      guard c.host == "preview",
        let value = c.queryItems?.first(where: { $0.name == "path" })?.value
      else { return nil }
      raw = value
    case nil, "file", "sandbox":
      let host = c.host ?? ""
      let validHost = host.isEmpty || (c.scheme?.lowercased() == "file" && host.lowercased() == "localhost")
      guard validHost, c.query == nil else { return nil }
      raw = c.path
    case let drive? where drive.utf8.count == 1:
      // Foundation parses a Windows drive letter as the URL scheme.
      guard c.host == nil, c.query == nil, let letter = c.scheme,
        c.path.hasPrefix("/") || c.path.hasPrefix("\\")
      else { return nil }
      raw = letter + ":" + c.path
    default: return nil
    }
    self.init(normalizedPath: raw, fragment: c.fragment)
  }

  init?(raw: String) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if let url = URL(string: trimmed), let parsed = Self(url: url) {
      self = parsed
      return
    }
    let lower = trimmed.lowercased()
    if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:")
      || lower.hasPrefix("data:") || trimmed.hasPrefix("//")
    {
      return nil
    }
    var candidate = trimmed
    var fragment: String? = nil
    if let hash = candidate.lastIndex(of: "#") {
      let frag = String(candidate[candidate.index(after: hash)...])
      if frag.hasPrefix("L") {
        fragment = frag
        candidate = String(candidate[..<hash])
      }
    }
    guard !candidate.contains("?") else { return nil }
    if lower.hasPrefix("file:///") {
      candidate = String(candidate.dropFirst(7))
    } else if lower.hasPrefix("sandbox:") {
      candidate = String(candidate.dropFirst(8))
    } else if lower.hasPrefix("file:") {
      return nil
    }
    if let decoded = candidate.removingPercentEncoding {
      candidate = decoded
    }
    self.init(normalizedPath: candidate, fragment: fragment)
  }

  private init?(normalizedPath input: String, fragment: String?) {
    var raw = input
    if raw.hasPrefix("./") { raw.removeFirst(2) }
    var pathPart = raw[...]
    if raw.range(of: #"^/?[A-Za-z]:[/\\]"#, options: .regularExpression) != nil {
      if raw.hasPrefix("/") { raw.removeFirst() }
      raw = raw.replacingOccurrences(of: "\\", with: "/")
      pathPart = raw.dropFirst(2)
    }
    let segments = raw.split(separator: "/")
    let hasBlockedDotSegment = segments.enumerated().contains { idx, seg in
      guard seg.hasPrefix(".") else { return false }
      if idx == segments.count - 1 { return true }
      let lower = seg.lowercased()
      return lower != ".codex" && lower != ".gemini" && lower != ".claude"
    }
    guard !raw.isEmpty, raw.utf8.count <= 1024, !raw.hasSuffix("/"),
      !raw.contains("\\"), !pathPart.contains(":"), !raw.contains("//"),
      !hasBlockedDotSegment,
      raw.rangeOfCharacter(from: .controlCharacters) == nil,
      !(raw as NSString).pathExtension.isEmpty
    else { return nil }
    path = raw
    if let fragment, fragment.hasPrefix("L"),
      let n = Int(fragment.dropFirst().prefix(while: { $0.isNumber })), (1...3000).contains(n)
    {
      line = n
    } else {
      line = nil
    }
  }

  static func imageBlocks(in text: String) -> [(ref: Self, alt: String)] {
    guard text.contains("![") && text.utf8.count <= 128 * 1024 else { return [] }
    var seen = Set<String>()
    return MarkdownImageScanner.findImages(in: text).compactMap { match in
      guard let ref = Self(raw: match.url), ref.isImage, seen.insert(ref.path).inserted else {
        return nil
      }
      return (ref: ref, alt: match.alt)
    }
  }

  static func links(in text: String, imagesOnly: Bool = false, includeImageLinks: Bool = false) -> [Self] {
    guard (text.contains("](") || text.contains("][")), text.utf8.count <= 128 * 1024 else {
      return []
    }
    var out: [Self] = []
    var seen = Set<String>()
    // 1. Scan explicit Markdown images first (supports spaces and CJK paths cleanly).
    if text.contains("![") {
      for match in MarkdownImageScanner.findImages(in: text) {
        if let ref = Self(raw: match.url), (!imagesOnly || ref.isImage), seen.insert(ref.id).inserted {
          out.append(ref)
        }
      }
    }
    // 2. Scan Foundation Markdown runs for links (and any reference-style images).
    if let rich = try? AttributedString(markdown: text) {
      for run in rich.runs {
        guard let url = (imagesOnly && !includeImageLinks) ? run.imageURL : (run.link ?? run.imageURL),
          let ref = Self(url: url),
          !imagesOnly || ref.isImage,
          seen.insert(ref.id).inserted
        else { continue }
        out.append(ref)
      }
    }
    return out
  }
}

struct ArtifactPreviewCard: View {
  let reference: DocumentReference
  let canRead: Bool
  var thumbnail: UIImage? = nil
  let action: () -> Void
  var body: some View {
    Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      action()
    } label: {
      VStack(alignment: .leading, spacing: 0) {
        if let thumbnail {
          Image(uiImage: thumbnail)
            .resizable()
            .scaledToFill()
            .frame(maxWidth: .infinity)
            .frame(height: 156)
            .clipped()
          Divider().opacity(0.3)
        }
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 7) {
            Image(systemName: reference.icon).font(.system(size: 13.5, weight: .medium))
              .foregroundStyle(
                reference.ext == "pdf" ? Color.red : Color.indigo)
            Text(verbatim: reference.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
              .truncationMode(.middle)
            Spacer(minLength: 3)
            Image(systemName: canRead ? "chevron.right" : "lock").font(.caption2).foregroundStyle(
              .secondary)
          }
          Text(
            canRead
              ? "预览并分享原件"
              : (reference.binary || reference.isHTML || reference.textDocument
                ? "请更新电脑上的 Modex 网关" : "需在电脑上开启项目内容预览")
          )
          .font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        Color(uiColor: .tertiarySystemBackground).opacity(0.95),
        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
      )
      .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .stroke(Color.primary.opacity(0.08), lineWidth: 0.7))
    }.buttonStyle(.plain).accessibilityIdentifier("document.card")
  }
}

enum ReadingTarget: Identifiable {
  case link(DocumentReference)
  case reply(ChatItem)
  case image(ChatItem, turnId: String? = nil)
  var id: String {
    switch self {
    case .link(let r): return "file:" + r.id
    case .reply(let i): return "reply:" + i.id
    case .image(let i, let turnId): return "image:" + (turnId ?? "") + ":" + i.id
    }
  }
}

struct SharedDocument: Identifiable, Sendable {
  let id = UUID()
  let url: URL
  init(data: Data, name: String) throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "Modex-" + id.uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    let clean = AttachmentRules.sanitizedPreviewFilename(name, fallback: "Modex.md")
    let candidate = dir.appendingPathComponent(clean, isDirectory: false)
    guard ShareExtensionHandoff.isPathContained(candidate, inside: dir, resolveSymlinks: false) else {
      try? FileManager.default.removeItem(at: dir)
      throw CocoaError(.fileWriteInvalidFileName)
    }
    url = candidate
    do { try data.write(to: url, options: [.atomic, .completeFileProtection]) } catch {
      try? FileManager.default.removeItem(at: dir)
      throw error
    }
  }
  func remove() { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
}

struct ShareDocumentButton: View {
  let name: String
  var warnAboutPaths = false
  let data: () -> Data?
  @State private var confirm = false
  @State private var file: SharedDocument?
  @State private var failed = false
  private func share() {
    guard file == nil else { return }
    guard let bytes = data(), let result = try? SharedDocument(data: bytes, name: name) else {
      failed = true
      return
    }
    file = result
  }
  var body: some View {
    Button {
      if warnAboutPaths { confirm = true } else { share() }
    } label: {
      Label("分享", systemImage: "square.and.arrow.up")
    }
    .accessibilityIdentifier("document.share")
    .sheet(item: $file) { item in
      ShareActivity(file: item).ignoresSafeArea().onDisappear { item.remove() }
    }
    .confirmationDialog(
      "Markdown 原文含本机文件路径，请检查后再分享。", isPresented: $confirm, titleVisibility: .visible
    ) {
      Button("分享原文") { share() }
      Button("取消", role: .cancel) {}
    }
    .alert("无法准备分享文件", isPresented: $failed) { Button("好", role: .cancel) {} }
  }
}

private struct ShareActivity: UIViewControllerRepresentable {
  let file: SharedDocument
  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: [file.url], applicationActivities: nil)
  }
  func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

enum ShareCardPreset: String, CaseIterable, Identifiable {
  case light = "浅色"
  case dark = "深色"
  case warmPaper = "暖纸"
  case slate = "岩灰"

  var id: Self { self }

  var displayName: String {
    switch self {
    case .light: return String(localized: "浅色")
    case .dark: return String(localized: "深色")
    case .warmPaper: return String(localized: "暖纸")
    case .slate: return String(localized: "岩灰")
    }
  }

  var colorScheme: ColorScheme {
    switch self {
    case .light, .warmPaper: return .light
    case .dark, .slate: return .dark
    }
  }

  var backgroundGradient: LinearGradient {
    switch self {
    case .light:
      return LinearGradient(
        colors: [Color(red: 0.99, green: 0.99, blue: 0.985), Color(red: 0.955, green: 0.96, blue: 0.975)],
        startPoint: .topLeading, endPoint: .bottomTrailing
      )
    case .dark:
      return LinearGradient(
        colors: [Color(red: 0.06, green: 0.075, blue: 0.12), Color(red: 0.10, green: 0.12, blue: 0.19)],
        startPoint: .topLeading, endPoint: .bottomTrailing
      )
    case .warmPaper:
      return LinearGradient(
        colors: [Color(red: 0.975, green: 0.953, blue: 0.914), Color(red: 0.942, green: 0.910, blue: 0.855)],
        startPoint: .topLeading, endPoint: .bottomTrailing
      )
    case .slate:
      return LinearGradient(
        colors: [Color(red: 0.125, green: 0.155, blue: 0.200), Color(red: 0.165, green: 0.200, blue: 0.255)],
        startPoint: .topLeading, endPoint: .bottomTrailing
      )
    }
  }

  var primaryText: Color {
    switch self {
    case .light: return Color(red: 0.11, green: 0.12, blue: 0.16)
    case .dark: return Color(red: 0.95, green: 0.96, blue: 0.98)
    case .warmPaper: return Color(red: 0.18, green: 0.145, blue: 0.11)
    case .slate: return Color(red: 0.91, green: 0.94, blue: 0.97)
    }
  }

  var secondaryText: Color {
    switch self {
    case .light: return Color(red: 0.42, green: 0.45, blue: 0.52)
    case .dark: return Color(red: 0.62, green: 0.66, blue: 0.74)
    case .warmPaper: return Color(red: 0.46, green: 0.39, blue: 0.31)
    case .slate: return Color(red: 0.63, green: 0.70, blue: 0.78)
    }
  }

  var accentColor: Color {
    switch self {
    case .light, .dark: return .indigo
    case .warmPaper: return Color(red: 0.72, green: 0.42, blue: 0.12)
    case .slate: return Color(red: 0.22, green: 0.68, blue: 0.86)
    }
  }

  var questionFill: Color {
    switch self {
    case .light: return Color.black.opacity(0.05)
    case .dark: return Color.white.opacity(0.09)
    case .warmPaper: return Color(red: 0.45, green: 0.34, blue: 0.20).opacity(0.10)
    case .slate: return Color.white.opacity(0.09)
    }
  }

  var replyBubbleFill: Color {
    switch self {
    case .light: return Color.white.opacity(0.72)
    case .dark: return Color.white.opacity(0.045)
    case .warmPaper: return Color.white.opacity(0.46)
    case .slate: return Color.white.opacity(0.055)
    }
  }

  var bubbleBorder: Color {
    switch self {
    case .light: return Color.black.opacity(0.08)
    case .dark: return Color.white.opacity(0.10)
    case .warmPaper: return Color(red: 0.45, green: 0.34, blue: 0.20).opacity(0.14)
    case .slate: return Color.white.opacity(0.11)
    }
  }
}

struct MessageShareCard: View {
  @ObservedObject var chat: Conversation
  let item: ChatItem
  let turnId: String?
  @Environment(\.colorScheme) private var scheme
  @Environment(\.displayScale) private var displayScale
  @State private var image: UIImage?
  @State private var isRendering = false
  @State private var renderNote: String?
  @State private var failed = false
  @State private var preset: ShareCardPreset = .light
  @State private var includeQuestion = true
  @State private var initializedTheme = false
  @State private var savingPhoto = false

  init(chat: Conversation, item: ChatItem, turnId: String? = nil) {
    self.chat = chat
    self.item = item
    self.turnId = turnId
  }

  private struct ResolvedBubble: Equatable {
    let turnId: String
    let item: ChatItem

    var key: String { "\(turnId)|\(item.id)" }
  }

  private struct ResolvedContent {
    let turnStartedAt: Int?
    let question: ResolvedBubble?
    let replies: [ResolvedBubble]
    let signature: String
  }

  private var resolvedContent: ResolvedContent {
    var flat: [(turn: ChatTurn, item: ChatItem)] = []
    var entries: [ShareCardSliceEntry] = []
    for turn in chat.turns {
      for entryItem in turn.items {
        flat.append((turn, entryItem))
        entries.append(
          ShareCardSliceEntry(
            turnId: turn.id,
            turnStatus: turn.status,
            turnStartedAt: turn.startedAt,
            itemId: entryItem.id,
            role: entryItem.role,
            text: entryItem.text,
            hasImages: !(entryItem.images ?? []).isEmpty,
            activityFailed: entryItem.activityFailed
          ))
      }
    }

    var pendingQuestionsByTurn: [String: Set<String>] = [:]
    for review in chat.reviews where review.kind == "questions" {
      if let src = review.sourceItem {
        pendingQuestionsByTurn[review.turn, default: []].insert(src)
      }
    }

    let resolved = ShareCardSliceResolver.resolve(
      entries: entries,
      targetTurnId: turnId,
      targetItemId: item.id,
      targetRole: item.role,
      pendingQuestionItemIDsByTurn: pendingQuestionsByTurn
    )

    let startedAt: Int? = {
      guard let idx = resolved.targetIndex, flat[idx].turn.startedAt > 0 else { return nil }
      return flat[idx].turn.startedAt
    }()

    let question: ResolvedBubble? = resolved.questionIndex.map { idx in
      ResolvedBubble(turnId: flat[idx].turn.id, item: flat[idx].item)
    }

    let replies: [ResolvedBubble] = {
      if !resolved.replyIndices.isEmpty {
        return resolved.replyIndices.map { idx in
          ResolvedBubble(turnId: flat[idx].turn.id, item: flat[idx].item)
        }
      }
      return [ResolvedBubble(turnId: turnId ?? "", item: item)]
    }()

    var parts: [String] = []
    if let q = question {
      parts.append("q:\(q.turnId):\(q.item.id):\(q.item.text.utf8.count):\(q.item.images?.count ?? 0)")
    }
    for r in replies {
      parts.append("r:\(r.turnId):\(r.item.id):\(r.item.role):\(r.item.text.utf8.count):\(r.item.images?.count ?? 0)")
    }

    return ResolvedContent(
      turnStartedAt: startedAt,
      question: question,
      replies: replies,
      signature: parts.joined(separator: ",")
    )
  }

  private func timestampText(for startedAt: Int?) -> String? {
    guard let startedAt, startedAt > 0 else { return nil }
    let date = Date(timeIntervalSince1970: Double(startedAt))
    return date.formatted(date: .abbreviated, time: .shortened)
  }

  private var modelBadgeText: String {
    let raw = chat.settings?.model.isEmpty == false
      ? chat.settings!.model
      : (chat.chat.model ?? "")
    let formatted = ModelChoice.formatModelName(raw)
    return formatted.isEmpty ? "Codex" : formatted
  }

  private func loadChatImages(_ refs: [ChatImageRef]?) async -> [UIImage] {
    guard let refs, !refs.isEmpty, !chat.denied else { return [] }
    var out: [UIImage] = []
    out.reserveCapacity(min(refs.count, 12))
    for ref in refs.prefix(12) {
      if Task.isCancelled { return [] }
      if let img = try? await ModexImageLoader.loadImage(
        device: chat.device, threadId: chat.chat.id, source: .chatImage(ref), tier: .preview)
      {
        out.append(img)
      }
    }
    return out
  }

  var body: some View {
    let content = resolvedContent
    let hasQuestion = content.question != nil
    let renderKey =
      "\(preset.rawValue)|\(includeQuestion ? 1 : 0)|\(chat.canReadDocuments ? 1 : 0)|\(content.signature)"

    NavigationStack {
      ScrollView {
        if let image {
          VStack(spacing: 8) {
            Image(uiImage: image).resizable().scaledToFit().clipShape(
              RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
            .opacity(isRendering ? 0.5 : 1)
            if let renderNote {
              Text(renderNote)
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
          }
          .padding()
        } else if failed {
          ContentUnavailableView(
            "内容过长", systemImage: "doc.richtext", description: Text("请从消息菜单打开文档，分享完整 Markdown。"))
        } else {
          ProgressView("正在生成长图").padding(.top, 48)
        }
      }.background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("分享长图").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .topBarLeading) {
            Button {
              guard let image, !savingPhoto else { return }
              savingPhoto = true
              Task {
                defer { savingPhoto = false }
                await ModexImageActions.saveWithFeedback(data: image.pngData(), fallbackImage: image)
              }
            } label: {
              if savingPhoto {
                ProgressView().controlSize(.small)
              } else {
                Image(systemName: "square.and.arrow.down")
              }
            }
            .accessibilityLabel("保存到相册")
            .accessibilityIdentifier("shareCard.save")
            .disabled(image == nil || savingPhoto || isRendering)
          }
          ToolbarItem(placement: .topBarTrailing) {
            ShareDocumentButton(name: "Modex.png") { image?.pngData() }
              .disabled(image == nil || savingPhoto || isRendering)
          }
        }
        .safeAreaInset(edge: .bottom) {
          VStack(spacing: 10) {
            if hasQuestion {
              Toggle(isOn: $includeQuestion) {
                Label("包含上一条提问", systemImage: "bubble.left.and.bubble.right")
                  .font(.system(size: 13.5, weight: .medium))
              }
              .tint(.indigo)
              .padding(.horizontal, 16)
              .padding(.top, 8)
            }
            Picker("卡片主题", selection: $preset) {
              ForEach(ShareCardPreset.allCases) { p in
                Text(p.displayName).tag(p)
              }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.top, hasQuestion ? 0 : 12)
            .padding(.bottom, 12)
          }
          .background(.regularMaterial)
        }
    }.presentationDragIndicator(.visible)
      .onAppear {
        if !initializedTheme {
          initializedTheme = true
          preset = scheme == .dark ? .dark : .light
        }
      }
      .task(id: renderKey) {
        isRendering = true
        failed = false
        defer { isRendering = false }
        await Task.yield()
        guard !Task.isCancelled else { return }

        let snapshot = content
        let questionBubble = includeQuestion ? snapshot.question : nil
        let replies = snapshot.replies
        let totalUTF8Bytes =
          (questionBubble?.item.text.utf8.count ?? 0)
          + replies.reduce(0) { $0 + $1.item.text.utf8.count }
        guard totalUTF8Bytes < 128_000 else {
          image = nil
          renderNote = nil
          failed = true
          return
        }

        let questionImages = await loadChatImages(questionBubble?.item.images)
        guard !Task.isCancelled, !chat.denied else { return }

        var inlineImagesByKey: [String: [String: UIImage]] = [:]
        var attachedImagesByKey: [String: [UIImage]] = [:]
        for reply in replies {
          if Task.isCancelled || chat.denied { return }
          if (reply.item.role == "assistant" || reply.item.role == "plan")
            && reply.item.text.contains("](")
          {
            let loaded = await chat.inlineImages(reply.item, turnId: reply.turnId)
            if !loaded.isEmpty {
              inlineImagesByKey[reply.key] = loaded
            }
          }
          if !(reply.item.images ?? []).isEmpty {
            let imgs = await loadChatImages(reply.item.images)
            if !imgs.isEmpty {
              attachedImagesByKey[reply.key] = imgs
            }
          }
        }
        guard !Task.isCancelled, !chat.denied else { return }

        let activePreset = preset
        let titleText = chat.liveTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelText = modelBadgeText
        let timestamp = timestampText(for: snapshot.turnStartedAt)
        let isUserMsg = item.role == "user"
        let singlePlanHeader = !isUserMsg && replies.count == 1 && replies.first?.item.role == "plan"
        let cardWidth: CGFloat = 420
        let contentWidth: CGFloat = cardWidth - 44

        let card = VStack(alignment: .leading, spacing: 16) {
          // Header: conversation title + model badge + timestamp
          VStack(alignment: .leading, spacing: 8) {
            if !titleText.isEmpty {
              Text(verbatim: titleText)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(activePreset.primaryText)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
              HStack(spacing: 4) {
                Image(systemName: "cpu")
                  .font(.system(size: 10, weight: .semibold))
                Text(verbatim: modelText)
                  .font(.system(size: 11, weight: .semibold))
              }
              .foregroundStyle(activePreset.accentColor)
              .padding(.horizontal, 8)
              .padding(.vertical, 3)
              .background(activePreset.accentColor.opacity(0.14), in: Capsule())

              if singlePlanHeader {
                HStack(spacing: 4) {
                  Image(systemName: "checklist")
                    .font(.system(size: 10, weight: .semibold))
                  Text("执行计划")
                    .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(activePreset.accentColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(activePreset.accentColor.opacity(0.14), in: Capsule())
              }

              Spacer(minLength: 4)
              if let timestamp {
                Text(timestamp)
                  .font(.system(size: 11))
                  .foregroundStyle(activePreset.secondaryText)
              }
            }
          }

          Divider().overlay(activePreset.secondaryText.opacity(0.3))

          if let questionBubble {
            VStack(alignment: .leading, spacing: 8) {
              HStack(spacing: 5) {
                Image(systemName: "person.fill")
                  .font(.system(size: 10, weight: .semibold))
                Text("提问")
                  .font(.system(size: 11, weight: .semibold))
              }
              .foregroundStyle(activePreset.accentColor)
              ShareCardUserContent(
                rawText: questionBubble.item.text,
                photos: questionImages,
                preset: activePreset,
                bodyFontSize: 14.5,
                lineSpacing: 3
              )
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
              activePreset.questionFill,
              in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
              RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(activePreset.bubbleBorder, lineWidth: 0.7)
            )
          }

          if isUserMsg {
            let userPhotos = replies.first.flatMap { attachedImagesByKey[$0.key] } ?? []
            ShareCardUserContent(
              rawText: item.text,
              photos: userPhotos,
              preset: activePreset,
              bodyFontSize: 15.5,
              lineSpacing: 3.5
            )
          } else if replies.count == 1, let single = replies.first {
            ShareCardReplyBody(
              item: single.item,
              inlineImages: inlineImagesByKey[single.key] ?? [:],
              attachedImages: attachedImagesByKey[single.key] ?? [],
              preset: activePreset,
              showPlanBadge: false
            )
            .environment(\.markdownAvailableWidth, contentWidth)
          } else {
            VStack(alignment: .leading, spacing: 12) {
              ForEach(Array(replies.enumerated()), id: \.offset) { _, reply in
                ShareCardReplyBody(
                  item: reply.item,
                  inlineImages: inlineImagesByKey[reply.key] ?? [:],
                  attachedImages: attachedImagesByKey[reply.key] ?? [],
                  preset: activePreset,
                  showPlanBadge: reply.item.role == "plan"
                )
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                  activePreset.replyBubbleFill,
                  in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
                .overlay(
                  RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(activePreset.bubbleBorder, lineWidth: 0.7)
                )
                .environment(\.markdownAvailableWidth, max(contentWidth - 28, 220))
              }
            }
          }

          Divider().overlay(activePreset.secondaryText.opacity(0.3))

          HStack(spacing: 8) {
            Image("AppLogo").resizable().frame(width: 22, height: 22).clipShape(
              RoundedRectangle(cornerRadius: 6))
            Text("Modex").font(.system(size: 14, weight: .bold))
              .foregroundStyle(activePreset.primaryText)
            Spacer()
            Text("Codex Mobile")
              .font(.system(size: 11, weight: .medium))
              .foregroundStyle(activePreset.secondaryText)
          }
        }
        .padding(.horizontal, 22)
        .padding(.top, 26)
        .padding(.bottom, 22)
        .frame(width: cardWidth, alignment: .leading)
        .background(activePreset.backgroundGradient)
        .environment(\.isShareExport, true)
        .environment(\.colorScheme, activePreset.colorScheme)

        let renderer = ImageRenderer(content: card)
        renderer.isOpaque = true
        var measuredSize: CGSize = .zero
        renderer.render { size, _ in
          measuredSize = size
        }
        guard measuredSize.height > 0, measuredSize.height <= 24000, measuredSize.width <= 440 else {
          image = nil
          renderNote = nil
          failed = true
          return
        }
        let maxPixelHeight: CGFloat = 12000
        let idealScale = min(max(displayScale, 2), 3)
        let scale = max(1, min(idealScale, maxPixelHeight / max(1, measuredSize.height)))
        renderer.scale = scale
        if let rendered = renderer.uiImage {
          image = rendered
          failed = false
          renderNote =
            measuredSize.height * idealScale > maxPixelHeight
            ? String(localized: "内容较长，已适当降低清晰度") : nil
        } else {
          image = nil
          renderNote = nil
          failed = true
        }
      }
  }
}

private struct ShareCardUserContent: View {
  let rawText: String
  let photos: [UIImage]
  let preset: ShareCardPreset
  let bodyFontSize: CGFloat
  let lineSpacing: CGFloat

  private static func fittedSize(of image: UIImage, maxWidth: CGFloat, maxHeight: CGFloat) -> CGSize {
    let w = max(image.size.width, 1)
    let h = max(image.size.height, 1)
    let scale = min(maxWidth / w, maxHeight / h, 1)
    return CGSize(width: w * scale, height: h * scale)
  }

  var body: some View {
    let block = AttachmentRules.parseBlock(rawText)
    let parsed = QuotedText.extractLeadingQuotes(from: block.body)

    VStack(alignment: .leading, spacing: 8) {
      if photos.count == 1, let single = photos.first {
        let size = Self.fittedSize(of: single, maxWidth: 260, maxHeight: 220)
        Image(uiImage: single)
          .resizable()
          .frame(width: size.width, height: size.height)
          .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
              .stroke(preset.bubbleBorder, lineWidth: 0.8)
          )
      } else if photos.count > 1 {
        let columns = [GridItem(.adaptive(minimum: 72, maximum: 84), spacing: 6)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
          ForEach(Array(photos.enumerated()), id: \.offset) { _, photo in
            Image(uiImage: photo)
              .resizable()
              .scaledToFill()
              .frame(width: 72, height: 72)
              .clipped()
              .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
              .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                  .stroke(preset.bubbleBorder, lineWidth: 0.8)
              )
          }
        }
      }

      if !block.files.isEmpty {
        ForEach(block.files) { file in
          MessageFileCardView(file: file, onTap: nil)
        }
      }

      if !parsed.quotes.isEmpty {
        ForEach(Array(parsed.quotes.enumerated()), id: \.offset) { _, quote in
          HStack(alignment: .top, spacing: 7) {
            Capsule(style: .continuous)
              .fill(preset.accentColor.opacity(0.65))
              .frame(width: 2.5)
            VStack(alignment: .leading, spacing: 2) {
              Text("引用")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(preset.secondaryText)
              Text(verbatim: quote)
                .font(.system(size: 13))
                .foregroundStyle(preset.primaryText.opacity(0.88))
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          .padding(.horizontal, 9)
          .padding(.vertical, 6)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(
            preset.primaryText.opacity(0.05),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
          )
        }
      }

      if !parsed.body.isEmpty {
        Text(verbatim: parsed.body)
          .font(.system(size: bodyFontSize))
          .foregroundStyle(preset.primaryText)
          .lineSpacing(lineSpacing)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

private struct ShareCardReplyBody: View {
  let item: ChatItem
  let inlineImages: [String: UIImage]
  let attachedImages: [UIImage]
  let preset: ShareCardPreset
  let showPlanBadge: Bool

  var body: some View {
    let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
    let isGeneratedImage = item.role == "activity" && item.text == "生成图像"
    let linkedRefs: [DocumentReference] =
      (!isGeneratedImage && !inlineImages.isEmpty && item.text.contains("]("))
      ? DocumentLinkCache.shared.analyze(item.text).linkedImages.filter { inlineImages[$0.path] != nil }
      : []

    VStack(alignment: .leading, spacing: 10) {
      if showPlanBadge {
        HStack(spacing: 4) {
          Image(systemName: "checklist")
            .font(.system(size: 10, weight: .semibold))
          Text("执行计划")
            .font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(preset.accentColor)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(preset.accentColor.opacity(0.14), in: Capsule())
      }

      if !attachedImages.isEmpty {
        ForEach(Array(attachedImages.enumerated()), id: \.offset) { _, photo in
          Image(uiImage: photo)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: 320, alignment: .leading)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
              RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(preset.bubbleBorder, lineWidth: 0.7)
            )
        }
      }

      if !isGeneratedImage && !trimmed.isEmpty {
        ChatMarkdown(source: item.text, streaming: false, images: inlineImages)
          .foregroundStyle(preset.primaryText)
      }

      if !linkedRefs.isEmpty {
        ForEach(linkedRefs) { ref in
          if let photo = inlineImages[ref.path] {
            Image(uiImage: photo)
              .resizable()
              .scaledToFit()
              .frame(maxWidth: .infinity, maxHeight: 320, alignment: .leading)
              .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
              .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                  .stroke(preset.bubbleBorder, lineWidth: 0.7)
              )
          }
        }
      }
    }
  }
}
