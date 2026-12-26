import PDFKit
import QuickLook
// Native file viewer adapted from Multigravity's QuickLookPreviewSheet.
// See ../Multigravity-LICENSE.txt.
import SwiftUI

struct LinkedFile: Decodable {
  let name: String
  let data: Data
}

extension Conversation {
  // Send the saved turn and assistant item along with the link. The gateway
  // checks all three against this conversation before it looks up a file.
  func linkedFile(_ ref: DocumentReference) async throws -> LinkedFile {
    for turn in turns.reversed() {
      for item in turn.items.reversed()
      where (item.role == "assistant" || item.role == "plan")
        && (item.text.contains("](") || item.text.contains("]["))
      {
        if DocumentLinkCache.shared.analyze(item.text).allLinks.contains(where: {
          $0.path == ref.path
        }) {
          return try await linkedFile(ref, turn: turn.id, item: item.id)
        }
      }
    }
    throw LinkFailure.rejected
  }

  private func linkedFile(
    _ ref: DocumentReference, turn: String, item: String, size: String? = nil
  ) async throws -> LinkedFile {
    guard !denied, canReadDocuments else { throw LinkFailure.denied }
    var args = [
      "thread": chat.id, "kind": "document", "q": ref.path, "turn": turn, "item": item,
    ]
    if let size, !size.isEmpty { args["size"] = size }
    let result = try await API.fetch(LinkedFile.self, device, API.path("workspace", args))
    try Task.checkCancellation()
    guard !denied, canReadDocuments else { throw LinkFailure.denied }
    guard result.name.caseInsensitiveCompare(ref.title) == .orderedSame,
      result.data.count <= (ref.textDocument ? 128 << 10 : 10 << 20),
      ref.textDocument || !result.data.isEmpty
    else {
      throw LinkFailure.changed
    }
    return result
  }

  func cachedInlineImages(_ item: ChatItem, turnId: String) -> [String: UIImage] {
    guard canReadDocuments, !denied,
      item.role == "assistant" || item.role == "plan",
      item.text.contains("](")
    else {
      return [:]
    }
    let refs = DocumentLinkCache.shared.analyze(item.text).allImageRefs.prefix(16)
    var images: [String: UIImage] = [:]
    for ref in refs {
      let src = GalleryImageSource.document(ref, turnId: turnId, itemId: item.id)
      if let hit = ModexImageLoader.cachedBestImage(device: device, threadId: chat.id, source: src) {
        images[ref.path] = hit
      }
    }
    return images
  }

  // Load verified local Markdown images or image links at mobile preview resolution
  // with bounded concurrency, persistent disk cache, and request deduplication.
  func inlineImages(_ item: ChatItem) async -> [String: UIImage] {
    guard canReadDocuments, !denied,
      item.role == "assistant" || item.role == "plan",
      item.text.contains("]("),
      let turn = turns.last(where: { $0.items.contains(item) })
    else { return [:] }
    let refs = Array(DocumentLinkCache.shared.analyze(item.text).allImageRefs.prefix(16))
    guard !refs.isEmpty else { return [:] }
    let dev = device
    let tid = chat.id
    let turnId = turn.id
    let itemId = item.id
    var images: [String: UIImage] = [:]
    var pending: [DocumentReference] = []
    for ref in refs {
      let src = GalleryImageSource.document(ref, turnId: turnId, itemId: itemId)
      if let hit = ModexImageLoader.cachedBestImage(device: dev, threadId: tid, source: src) {
        images[ref.path] = hit
      } else {
        pending.append(ref)
      }
    }
    guard !pending.isEmpty else { return images }
    await withTaskGroup(of: (String, UIImage?).self) { group in
      var next = 0
      let maxConcurrent = 3
      func enqueue(_ ref: DocumentReference) {
        group.addTask {
          let src = GalleryImageSource.document(ref, turnId: turnId, itemId: itemId)
          let img = try? await ModexImageLoader.loadImage(
            device: dev, threadId: tid, source: src, tier: .preview)
          return (ref.path, img)
        }
      }
      while next < min(maxConcurrent, pending.count) {
        enqueue(pending[next])
        next += 1
      }
      for await (path, img) in group {
        if let img { images[path] = img }
        if next < pending.count && !Task.isCancelled {
          enqueue(pending[next])
          next += 1
        }
      }
    }
    return !Task.isCancelled && canReadDocuments && !denied ? images : [:]
  }
}

struct LinkedDocumentSheet: View {
  @ObservedObject var chat: Conversation
  let ref: DocumentReference
  @State private var file: SharedDocument?
  @State private var error: String?
  @State private var attempt = 0

  var body: some View {
    if !ref.binary {
      WorkspaceFilePreviewSheet(chat: chat, link: ref)
    } else {
      NavigationStack {
        Group {
          if !chat.canReadDocuments || chat.denied {
            ContentUnavailableView(
              "暂时无法预览", systemImage: "doc",
              description: Text(chat.denied ? "当前对话已不可用，请返回列表刷新。" : "请更新电脑上的 Modex 网关，再重新打开此对话。")
            )
          } else if let file {
            if ref.ext == "pdf" {
              PortableDocument(url: file.url)
            } else if QLPreviewController.canPreview(file.url as NSURL) {
              QuickLookContent(url: file.url)
            } else {
              ContentUnavailableView(
                "此设备不支持预览", systemImage: "doc", description: Text("可以分享原件或存储到「文件」后打开。"))
            }
          } else if let error {
            ContentUnavailableView {
              Label("无法打开文档", systemImage: "doc.badge.ellipsis")
            } description: {
              Text(error)
            } actions: {
              Button("重新加载") { attempt += 1 }
            }
          } else {
            ProgressView("正在从电脑读取…")
          }
        }
        .navigationTitle(ref.title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
          if let file, chat.canReadDocuments, !chat.denied {
            ToolbarItem(placement: .topBarTrailing) {
              ShareLink(item: file.url, preview: SharePreview(ref.title)) {
                Label("分享", systemImage: "square.and.arrow.up")
              }.accessibilityIdentifier("document.share")
            }
          }
        }
      }
      .task(id: attempt) { await fetch() }
      .onDisappear {
        file?.remove()
        file = nil
      }
      .onChange(of: chat.canReadDocuments) { _, allowed in
        if !allowed {
          file?.remove()
          file = nil
        }
      }
      .presentationDragIndicator(.visible)
    }
  }

  private func fetch() async {
    guard !chat.denied, chat.canReadDocuments else { return }
    error = nil
    do {
      let result = try await chat.linkedFile(ref)
      if ref.ext == "pdf", (PDFDocument(data: result.data)?.pageCount ?? 0) == 0 {
        throw LinkFailure.changed
      }
      file = try SharedDocument(data: result.data, name: result.name)
    } catch LinkFailure.gitUnavailable {
      self.error = LinkFailure.gitUnavailable.localizedDescription
    } catch LinkFailure.offline {
      self.error = LinkFailure.offline.localizedDescription
    } catch {
      self.error = String(localized: "请核对原始回复和文件位置。仅支持不超过 10 MiB 的 PDF、Office 文档和常见图片。")
    }
  }
}

private struct PortableDocument: View {
  let url: URL
  @State private var enableTextSelection = false

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Toggle(isOn: $enableTextSelection) {
          Label("文本选择", systemImage: "character.cursor.ibeam")
            .font(.system(size: 12.5, weight: .medium))
        }
        .toggleStyle(.button)
        .controlSize(.small)
        .tint(.indigo)
        Text(enableTextSelection ? "长按可选中 PDF 文字" : "关闭文本选择以流畅滚动")
          .font(.system(size: 11.5))
          .foregroundStyle(.secondary)
          .lineLimit(1)
        Spacer()
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      .background(Color(uiColor: .secondarySystemBackground))

      Divider()

      PortableDocumentPDFView(url: url, enableTextSelection: enableTextSelection)
    }
  }
}

private struct PortableDocumentPDFView: UIViewRepresentable {
  let url: URL
  let enableTextSelection: Bool
  func makeUIView(context: Context) -> PDFView {
    let view = PDFView()
    view.autoScales = true
    view.displayMode = .singlePageContinuous
    view.displayDirection = .vertical
    view.displaysPageBreaks = true
    view.backgroundColor = .systemBackground
    view.document = PDFDocument(url: url)
    view.documentView?.isUserInteractionEnabled = enableTextSelection
    return view
  }
  func updateUIView(_ uiView: PDFView, context: Context) {
    if uiView.document?.documentURL != url {
      uiView.document = PDFDocument(url: url)
    }
    uiView.documentView?.isUserInteractionEnabled = enableTextSelection
  }
}

private struct QuickLookContent: UIViewControllerRepresentable {
  let url: URL
  class Coordinator: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
    let url: URL
    init(url: URL) { self.url = url }
    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
    func previewController(_ controller: QLPreviewController, previewItemAt index: Int)
      -> QLPreviewItem
    { url as NSURL }
    func previewController(
      _ controller: QLPreviewController, shouldOpen url: URL, for item: QLPreviewItem
    ) -> Bool { false }
  }
  func makeCoordinator() -> Coordinator { Coordinator(url: url) }
  func makeUIViewController(context: Context) -> QLPreviewController {
    let controller = QLPreviewController()
    controller.dataSource = context.coordinator
    controller.delegate = context.coordinator
    return controller
  }
  func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {}
}
