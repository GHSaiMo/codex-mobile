import PDFKit
import QuickLook
import SafariServices
// Native file viewer adapted from Multigravity's QuickLookPreviewSheet.
// See ../Multigravity-LICENSE.txt.
import SwiftUI
import WebKit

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
    let result: LinkedFile
    if ref.isHTML {
      args["raw"] = "1"
      let rawData = try await API.request(
        device, path: API.path("workspace", args), timeout: 120)
      if rawData.first == UInt8(ascii: "{"),
        let decoded = try? JSONDecoder().decode(LinkedFile.self, from: rawData),
        decoded.name.caseInsensitiveCompare(ref.title) == .orderedSame
      {
        result = decoded
      } else {
        result = LinkedFile(name: ref.title, data: rawData)
      }
    } else {
      result = try await API.fetch(LinkedFile.self, device, API.path("workspace", args))
    }
    try Task.checkCancellation()
    guard !denied, canReadDocuments else { throw LinkFailure.denied }
    let maxBytes = ref.isHTML ? (64 << 20) : (ref.textDocument ? (128 << 10) : (10 << 20))
    guard result.name.caseInsensitiveCompare(ref.title) == .orderedSame,
      result.data.count <= maxBytes,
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
  func inlineImages(_ item: ChatItem, turnId explicitTurnId: String? = nil) async -> [String: UIImage] {
    guard canReadDocuments, !denied,
      item.role == "assistant" || item.role == "plan",
      item.text.contains("](")
    else { return [:] }
    let resolvedTurnId: String
    if let explicitTurnId, !explicitTurnId.isEmpty {
      resolvedTurnId = explicitTurnId
    } else if let turn = turns.last(where: { $0.items.contains(item) }) {
      resolvedTurnId = turn.id
    } else {
      return [:]
    }
    let refs = Array(DocumentLinkCache.shared.analyze(item.text).allImageRefs.prefix(16))
    guard !refs.isEmpty else { return [:] }
    let dev = device
    let tid = chat.id
    let turnId = resolvedTurnId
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
  @State private var pdfDocument: PDFDocument?
  @State private var error: String?
  @State private var attempt = 0

  var body: some View {
    if !ref.binary && !ref.isHTML {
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
            if ref.isHTML {
              HTMLDocumentWebView(url: file.url)
                .ignoresSafeArea(edges: .bottom)
            } else if ref.ext == "pdf" {
              PortableDocument(url: file.url, document: pdfDocument)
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
        pdfDocument = nil
      }
      .onChange(of: chat.canReadDocuments) { _, allowed in
        if !allowed {
          file?.remove()
          file = nil
          pdfDocument = nil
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
      if ref.ext == "pdf" {
        let rawData = result.data
        let rawName = result.name
        let (docFile, parsedDoc): (SharedDocument, PDFDocument) = try await Task.detached(
          priority: .userInitiated
        ) {
          let created = try SharedDocument(data: rawData, name: rawName)
          guard let parsed = PDFDocument(url: created.url), parsed.pageCount > 0 else {
            created.remove()
            throw LinkFailure.changed
          }
          return (created, parsed)
        }.value
        guard !Task.isCancelled else {
          docFile.remove()
          return
        }
        file?.remove()
        pdfDocument = parsedDoc
        file = docFile
      } else {
        let rawData = result.data
        let rawName = result.name
        let docFile = try await Task.detached(priority: .userInitiated) {
          try SharedDocument(data: rawData, name: rawName)
        }.value
        guard !Task.isCancelled else {
          docFile.remove()
          return
        }
        file?.remove()
        pdfDocument = nil
        file = docFile
      }
    } catch LinkFailure.gitUnavailable {
      self.error = LinkFailure.gitUnavailable.localizedDescription
    } catch LinkFailure.offline {
      self.error = LinkFailure.offline.localizedDescription
    } catch {
      if ref.isHTML {
        self.error = String(localized: "请核对原始回复和文件位置。仅支持不超过 64 MiB 的 UTF-8 HTML 文档。")
      } else {
        self.error = String(localized: "请核对原始回复和文件位置。仅支持不超过 10 MiB 的 PDF、Office 文档和常见图片。")
      }
    }
  }
}

private struct PortableDocument: View {
  let url: URL
  let document: PDFDocument?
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

      PortableDocumentPDFView(url: url, document: document, enableTextSelection: enableTextSelection)
    }
  }
}

private struct PortableDocumentPDFView: UIViewRepresentable {
  let url: URL
  let document: PDFDocument?
  let enableTextSelection: Bool
  func makeUIView(context: Context) -> PDFView {
    let view = PDFView()
    view.autoScales = true
    view.displayMode = .singlePageContinuous
    view.displayDirection = .vertical
    view.displaysPageBreaks = true
    view.backgroundColor = .systemBackground
    view.document = document ?? PDFDocument(url: url)
    view.documentView?.isUserInteractionEnabled = enableTextSelection
    return view
  }
  func updateUIView(_ uiView: PDFView, context: Context) {
    if let document {
      if uiView.document !== document {
        uiView.document = document
      }
    } else if uiView.document?.documentURL != url {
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

// Streams self-contained HTML previews (including multi-tens-of-MiB inline base64 galleries)
// from disk in 512 KiB chunks via a scoped custom WKURLSchemeHandler, avoiding loadHTMLString's
// UTF-16 NSString / XPC payload blowup while enforcing a strict CSP and non-persistent storage.
private struct HTMLDocumentWebView: UIViewRepresentable {
  let url: URL

  private static let previewScheme = "modex-preview"
  private static let strictCSP =
    "default-src 'none'; script-src 'unsafe-inline' 'wasm-unsafe-eval' blob: data:; style-src 'unsafe-inline' blob: data:; img-src data: blob:; font-src data: blob:; media-src data: blob:; connect-src 'none'; frame-src data: blob:; object-src 'none'; base-uri 'none'; form-action 'none';"

  private final class OneShotCompletion<Value> {
    private var handler: ((Value) -> Void)?
    private let fallback: Value

    init(_ handler: @escaping (Value) -> Void, fallback: Value) {
      self.handler = handler
      self.fallback = fallback
    }

    func resolve(_ value: Value) {
      guard let cb = handler else { return }
      handler = nil
      cb(value)
    }

    deinit {
      if let cb = handler {
        handler = nil
        cb(fallback)
      }
    }
  }

  @MainActor
  final class Coordinator: NSObject, WKURLSchemeHandler, WKNavigationDelegate, WKUIDelegate {
    var fileURL: URL
    let previewToken = UUID().uuidString.lowercased()
    var activeTasks: Set<ObjectIdentifier> = []
    var streamTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    var loadedFileURL: URL?
    var crashRecoveryCount = 0

    init(fileURL: URL) {
      self.fileURL = fileURL
    }

    var previewPath: String { "/\(previewToken)/index.html" }

    var previewURL: URL {
      URL(string: "\(HTMLDocumentWebView.previewScheme)://local\(previewPath)")!
    }

    func cancelAllStreams() {
      activeTasks.removeAll()
      for task in streamTasks.values {
        task.cancel()
      }
      streamTasks.removeAll()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
      guard let reqURL = urlSchemeTask.request.url,
        reqURL.scheme?.lowercased() == HTMLDocumentWebView.previewScheme,
        reqURL.host?.lowercased() == "local",
        reqURL.path == previewPath
      else {
        urlSchemeTask.didFailWithError(URLError(.noPermissionsToReadFile))
        return
      }
      let targetFile = fileURL
      let taskID = ObjectIdentifier(urlSchemeTask)
      let fileSize =
        (try? targetFile.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
      var headers: [String: String] = [
        "Content-Type": "text/html; charset=utf-8",
        "Cache-Control": "no-store",
        "Content-Security-Policy": HTMLDocumentWebView.strictCSP,
      ]
      if fileSize > 0 {
        headers["Content-Length"] = String(fileSize)
      }
      guard
        let response = HTTPURLResponse(
          url: reqURL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)
      else {
        urlSchemeTask.didFailWithError(URLError(.cannotOpenFile))
        return
      }
      activeTasks.insert(taskID)
      urlSchemeTask.didReceive(response)

      let worker = Task.detached(priority: .userInitiated) { [weak self] in
        do {
          let handle = try FileHandle(forReadingFrom: targetFile)
          defer { try? handle.close() }
          let chunkSize = 512 * 1024
          while !Task.isCancelled {
            let chunk = try handle.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            let stillActive = await MainActor.run { [weak self] () -> Bool in
              guard let self, self.activeTasks.contains(taskID) else { return false }
              urlSchemeTask.didReceive(chunk)
              return true
            }
            if !stillActive { return }
          }
          await MainActor.run { [weak self] in
            guard let self else { return }
            self.streamTasks.removeValue(forKey: taskID)
            guard self.activeTasks.remove(taskID) != nil else { return }
            urlSchemeTask.didFinish()
          }
        } catch {
          await MainActor.run { [weak self] in
            guard let self else { return }
            self.streamTasks.removeValue(forKey: taskID)
            guard self.activeTasks.remove(taskID) != nil else { return }
            urlSchemeTask.didFailWithError(error)
          }
        }
      }
      streamTasks[taskID] = worker
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
      let taskID = ObjectIdentifier(urlSchemeTask)
      activeTasks.remove(taskID)
      streamTasks.removeValue(forKey: taskID)?.cancel()
    }

    func webView(
      _ webView: WKWebView,
      decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
      guard let targetURL = navigationAction.request.url else { return .cancel }
      let scheme = targetURL.scheme?.lowercased() ?? ""
      let lower = targetURL.absoluteString.lowercased()
      if lower == "about:blank" || lower == "about:srcdoc" {
        return .allow
      }
      if scheme == HTMLDocumentWebView.previewScheme,
        targetURL.host?.lowercased() == "local",
        targetURL.path == previewPath
      {
        return .allow
      }
      if scheme == "file" || targetURL.isFileURL {
        return .cancel
      }
      let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
      if isMainFrame {
        if navigationAction.navigationType == .linkActivated,
          scheme == "http" || scheme == "https",
          let host = targetURL.host, !host.isEmpty
        {
          presentSafari(from: webView, url: targetURL)
        }
        return .cancel
      }
      if scheme == "data" || scheme == "blob" {
        return .allow
      }
      return .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
      guard crashRecoveryCount < 2 else { return }
      crashRecoveryCount += 1
      webView.load(URLRequest(url: previewURL))
    }

    private func safePresenter(for webView: WKWebView) -> UIViewController? {
      guard webView.window != nil else { return nil }
      let root =
        webView.window?.rootViewController
        ?? UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .flatMap(\.windows)
        .first(where: \.isKeyWindow)?.rootViewController
      guard var top = root else { return nil }
      while let presented = top.presentedViewController, !presented.isBeingDismissed {
        top = presented
      }
      guard top.presentedViewController == nil, !top.isBeingPresented, !top.isBeingDismissed else {
        return nil
      }
      return top
    }

    private func presentSafari(from webView: WKWebView, url: URL) {
      guard let presenter = safePresenter(for: webView) else { return }
      let cfg = SFSafariViewController.Configuration()
      cfg.entersReaderIfAvailable = false
      cfg.barCollapsingEnabled = true
      let vc = SFSafariViewController(url: url, configuration: cfg)
      vc.preferredControlTintColor = .systemIndigo
      vc.dismissButtonStyle = .done
      presenter.present(vc, animated: true)
    }

    func webView(
      _ webView: WKWebView,
      runJavaScriptAlertPanelWithMessage message: String,
      initiatedByFrame frame: WKFrameInfo,
      completionHandler: @escaping @MainActor () -> Void
    ) {
      let once = OneShotCompletion(completionHandler, fallback: ())
      guard let presenter = safePresenter(for: webView) else {
        once.resolve(())
        return
      }
      let alert = UIAlertController(
        title: String(localized: "网页内容提示"), message: message, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: String(localized: "确定"), style: .default) { _ in once.resolve(()) })
      presenter.present(alert, animated: true)
    }

    func webView(
      _ webView: WKWebView,
      runJavaScriptConfirmPanelWithMessage message: String,
      initiatedByFrame frame: WKFrameInfo,
      completionHandler: @escaping @MainActor (Bool) -> Void
    ) {
      let once = OneShotCompletion(completionHandler, fallback: false)
      guard let presenter = safePresenter(for: webView) else {
        once.resolve(false)
        return
      }
      let alert = UIAlertController(
        title: String(localized: "网页内容提示"), message: message, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel) { _ in once.resolve(false) })
      alert.addAction(UIAlertAction(title: String(localized: "确定"), style: .default) { _ in once.resolve(true) })
      presenter.present(alert, animated: true)
    }

    func webView(
      _ webView: WKWebView,
      runJavaScriptTextInputPanelWithPrompt prompt: String,
      defaultText: String?,
      initiatedByFrame frame: WKFrameInfo,
      completionHandler: @escaping @MainActor (String?) -> Void
    ) {
      let once = OneShotCompletion(completionHandler, fallback: nil)
      guard let presenter = safePresenter(for: webView) else {
        once.resolve(nil)
        return
      }
      let alert = UIAlertController(
        title: String(localized: "网页内容提示"), message: prompt, preferredStyle: .alert)
      alert.addTextField { $0.text = defaultText }
      alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel) { _ in once.resolve(nil) })
      alert.addAction(
        UIAlertAction(title: String(localized: "确定"), style: .default) { [weak alert] _ in
          once.resolve(alert?.textFields?.first?.text ?? "")
        })
      presenter.present(alert, animated: true)
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator(fileURL: url) }

  func makeUIView(context: Context) -> WKWebView {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.allowsInlineMediaPlayback = true
    config.preferences.setValue(false, forKey: "allowFileAccessFromFileURLs")
    let prefs = WKWebpagePreferences()
    prefs.allowsContentJavaScript = true
    config.defaultWebpagePreferences = prefs
    config.setURLSchemeHandler(context.coordinator, forURLScheme: Self.previewScheme)

    let webView = WKWebView(frame: .zero, configuration: config)
    webView.allowsBackForwardNavigationGestures = false
    webView.isOpaque = false
    webView.backgroundColor = .systemBackground
    webView.scrollView.backgroundColor = .systemBackground
    webView.scrollView.contentInsetAdjustmentBehavior = .automatic
    webView.navigationDelegate = context.coordinator
    webView.uiDelegate = context.coordinator

    context.coordinator.loadedFileURL = url
    webView.load(URLRequest(url: context.coordinator.previewURL))
    return webView
  }

  func updateUIView(_ uiView: WKWebView, context: Context) {
    guard context.coordinator.loadedFileURL != url else { return }
    context.coordinator.cancelAllStreams()
    context.coordinator.fileURL = url
    context.coordinator.loadedFileURL = url
    context.coordinator.crashRecoveryCount = 0
    uiView.load(URLRequest(url: context.coordinator.previewURL))
  }

  static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
    coordinator.cancelAllStreams()
    uiView.stopLoading()
    uiView.navigationDelegate = nil
    uiView.uiDelegate = nil
  }
}
