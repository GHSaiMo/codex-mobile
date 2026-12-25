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
  var binary: Bool { ["pdf", "docx", "pptx", "xlsx", "jpg", "jpeg", "png", "gif", "webp"].contains(ext) }
  var textDocument: Bool {
    ["md", "mdx", "markdown", "rmd", "rst", "txt", "csv", "tsv", "htm", "html"].contains(ext)
  }

  func canPreview(documents: Bool, workspace: Bool) -> Bool {
    if binary { return documents }
    return workspace || (textDocument && documents)
  }

  var icon: String {
    switch ext {
    case "jpg", "jpeg", "png", "gif", "webp": return "photo"
    case "xlsx", "csv", "tsv": return "tablecells"
    case "pdf": return "doc.richtext"
    case "pptx": return "rectangle.on.rectangle"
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
              : (reference.binary || reference.textDocument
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
  case image(ChatItem)
  var id: String {
    switch self {
    case .link(let r): return "file:" + r.id
    case .reply(let i): return "reply:" + i.id
    case .image(let i): return "image:" + i.id
    }
  }
}

struct SharedDocument: Identifiable {
  let id = UUID()
  let url: URL
  init(data: Data, name: String) throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "Modex-" + id.uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    let clean = (name as NSString).lastPathComponent
    url = dir.appendingPathComponent(["", ".", ".."].contains(clean) ? "Modex.md" : clean)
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

// Only the selected message is rendered. No account, project path, adjacent
// prompts, or permission state are added to the image.
struct MessageShareCard: View {
  @ObservedObject var chat: Conversation
  let item: ChatItem
  @Environment(\.colorScheme) private var scheme
  @State private var image: UIImage?
  @State private var failed = false
  @State private var dark = false
  var body: some View {
    NavigationStack {
      ScrollView {
        if let image {
          Image(uiImage: image).resizable().scaledToFit().clipShape(
            RoundedRectangle(cornerRadius: 16)
          )
          .shadow(color: .black.opacity(0.10), radius: 8, y: 3).padding()
        } else if failed {
          ContentUnavailableView(
            "内容过长", systemImage: "doc.richtext", description: Text("请从消息菜单打开文档，分享完整 Markdown。"))
        } else {
          ProgressView("正在生成长图").padding()
        }
      }.background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("分享长图").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .topBarTrailing) {
            if let image { ShareDocumentButton(name: "Modex.png") { image.pngData() } }
          }
        }
        .safeAreaInset(edge: .bottom) {
          Picker("图片外观", selection: $dark) {
            Text("浅色").tag(false)
            Text("深色").tag(true)
          }.pickerStyle(.segmented).padding().background(.regularMaterial)
        }
    }.presentationDragIndicator(.visible)
      .onAppear { dark = scheme == .dark }
      .task(id: [dark, chat.canReadDocuments]) {
        image = nil
        failed = false
        await Task.yield()
        guard !Task.isCancelled else { return }
        guard item.text.utf8.count < 64000 else {
          failed = true
          return
        }
        let images = await chat.inlineImages(item)
        guard !Task.isCancelled, !chat.denied else { return }
        let card = VStack(alignment: .leading, spacing: 20) {
          ChatMarkdown(source: item.text, streaming: false, images: images)
          Divider()
          HStack(spacing: 7) {
            Image("AppLogo").resizable().frame(width: 22, height: 22).clipShape(
              RoundedRectangle(cornerRadius: 6))
            Text("Modex").font(.headline)
            Spacer()
          }
        }.padding(24).frame(width: 420, alignment: .leading)
          .background(Color(uiColor: .systemBackground))
          .environment(\.isShareExport, true)
          .environment(\.colorScheme, dark ? .dark : .light)
        let renderer = ImageRenderer(content: card)
        var height: CGFloat = 0
        renderer.render { size, _ in
          height = size.height
          guard size.height > 0, size.height <= 12000, size.width <= 440 else {
            failed = true
            return
          }
        }
        guard !failed else { return }
        renderer.scale = min(3, 12000 / max(1, height))
        image = renderer.uiImage
        failed = image == nil
      }
  }
}
