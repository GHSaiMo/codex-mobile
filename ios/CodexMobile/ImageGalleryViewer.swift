// Adapted from Multigravity's FullScreenGalleryViewController, SingleImagePreviewController,
// MarkdownImageCache and ImageActions. See ../Multigravity-LICENSE.txt.
import ImageIO
import Photos
import SwiftUI
import UIKit

// MARK: - Memory Cache

final class ModexImageCache: @unchecked Sendable {
  static let shared = ModexImageCache()
  private let cache = NSCache<NSString, UIImage>()
  private nonisolated(unsafe) var memoryWarningObserver: NSObjectProtocol?

  private init() {
    cache.countLimit = 180
    cache.totalCostLimit = 60 * 1024 * 1024
    memoryWarningObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didReceiveMemoryWarningNotification,
      object: nil,
      queue: nil
    ) { [weak self] _ in
      self?.cache.removeAllObjects()
    }
  }

  deinit {
    if let observer = memoryWarningObserver {
      NotificationCenter.default.removeObserver(observer)
    }
  }

  func clearAll() {
    cache.removeAllObjects()
  }

  func image(forKey key: String) -> UIImage? {
    cache.object(forKey: key as NSString)
  }

  func insert(_ image: UIImage, forKey key: String) {
    let cost: Int
    if let cg = image.cgImage {
      cost = max(1, cg.bytesPerRow * cg.height)
    } else {
      let scale = max(image.scale, 1.0)
      cost = max(1, Int(image.size.width * scale * image.size.height * scale * 4))
    }
    cache.setObject(image, forKey: key as NSString, cost: cost)
  }

  nonisolated static func downsampleSync(data: Data, maxPixelSize: Int) -> UIImage? {
    guard !data.isEmpty, data.count <= 40 * 1024 * 1024 else { return nil }
    let opts: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize),
      kCGImageSourceShouldCacheImmediately: true,
    ]
    if let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
      let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary)
    {
      return UIImage(cgImage: cg)
    }
    guard let img = UIImage(data: data) else { return nil }
    return img.preparingForDisplay() ?? img
  }
}

// MARK: - Gallery Models & Loader

enum GalleryImageSource: Hashable {
  case chatImage(ChatImageRef)
  case document(DocumentReference, turnId: String, itemId: String)

  var cacheIdentifier: String {
    switch self {
    case .chatImage(let ref):
      return "img|\(ref.turnId)|\(ref.itemId)|\(ref.index)|\(ref.sourceKey ?? "")"
    case .document(let ref, let turnId, let itemId):
      return "doc|\(turnId)|\(itemId)|\(ref.path)"
    }
  }

  var defaultFilename: String {
    switch self {
    case .chatImage: return "Modex.jpg"
    case .document(let ref, _, _): return ref.title
    }
  }
}

struct GalleryImageItem: Identifiable, Hashable {
  let id: String
  let title: String
  let source: GalleryImageSource

  init(title: String = "", source: GalleryImageSource) {
    self.id = source.cacheIdentifier
    self.title = title
    self.source = source
  }
}

struct GalleryPresentation: Identifiable {
  let id = UUID()
  let items: [GalleryImageItem]
  let initialIndex: Int
  let device: Device
  let threadId: String

  init(items: [GalleryImageItem], initialIndex: Int = 0, device: Device, threadId: String) {
    self.items = items
    self.initialIndex = max(0, min(initialIndex, max(0, items.count - 1)))
    self.device = device
    self.threadId = threadId
  }
}

enum ModexImageLoader {
  private struct ImageReply: Decodable {
    let image: Data
    let name: String?
  }

  enum Tier: String {
    case thumb
    case preview
    case full

    var querySize: String? {
      switch self {
      case .thumb: return "thumb"
      case .preview: return "preview"
      case .full: return nil
      }
    }

    var maxPixelSize: Int {
      switch self {
      case .thumb: return 480
      case .preview: return 1280
      case .full: return 3200
      }
    }
  }

  static func cacheKey(device: Device, threadId: String, source: GalleryImageSource, tier: Tier) -> String {
    "\(device.id)|\(threadId)|\(source.cacheIdentifier)|\(tier.rawValue)"
  }

  static func cachedImage(device: Device, threadId: String, source: GalleryImageSource, tier: Tier) -> UIImage? {
    ModexImageCache.shared.image(forKey: cacheKey(device: device, threadId: threadId, source: source, tier: tier))
  }

  static func cachedBestImage(device: Device, threadId: String, source: GalleryImageSource) -> UIImage? {
    cachedImage(device: device, threadId: threadId, source: source, tier: .full)
      ?? cachedImage(device: device, threadId: threadId, source: source, tier: .preview)
      ?? cachedImage(device: device, threadId: threadId, source: source, tier: .thumb)
  }

  static func fetchBytes(
    device: Device,
    threadId: String,
    source: GalleryImageSource,
    tier: Tier
  ) async throws -> (data: Data, name: String) {
    let key = cacheKey(device: device, threadId: threadId, source: source, tier: tier)
    let devID = device.id
    let fallbackDefaultName = source.defaultFilename
    if let diskData = await Task.detached(priority: .userInitiated, operation: {
      ModexMediaDiskCache.shared.readDataSync(deviceID: devID, cacheKey: key)
    }).value {
      let inferredName: String
      if case .document(let ref, _, _) = source {
        inferredName = ref.title
      } else {
        inferredName = diskData.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "Modex.png" : fallbackDefaultName
      }
      return (diskData, inferredName)
    }

    let fetched: (data: Data, name: String)
    switch source {
    case .chatImage(let ref):
      var args = [
        "thread": threadId,
        "turn": ref.turnId,
        "item": ref.itemId,
        "source": ref.sourceKey ?? "",
        "index": String(ref.index),
      ]
      if let size = tier.querySize { args["size"] = size }
      let reply = try await API.fetch(ImageReply.self, device, API.path("image", args))
      guard !reply.image.isEmpty, reply.image.count <= 10 << 20 else {
        throw LinkFailure.changed
      }
      let fallbackName = reply.image.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "Modex.png" : "Modex.jpg"
      fetched = (reply.image, reply.name ?? fallbackName)

    case .document(let ref, let turnId, let itemId):
      var args = [
        "thread": threadId,
        "kind": "document",
        "q": ref.path,
        "turn": turnId,
        "item": itemId,
      ]
      if let size = tier.querySize { args["size"] = size }
      let file = try await API.fetch(LinkedFile.self, device, API.path("workspace", args))
      guard file.name == ref.title, !file.data.isEmpty, file.data.count <= 10 << 20 else {
        throw LinkFailure.changed
      }
      fetched = (file.data, file.name)
    }
    ModexMediaDiskCache.shared.store(fetched.data, deviceID: devID, cacheKey: key)
    return fetched
  }

  static func loadImage(
    device: Device,
    threadId: String,
    source: GalleryImageSource,
    tier: Tier
  ) async throws -> UIImage {
    if let cached = cachedImage(device: device, threadId: threadId, source: source, tier: tier) {
      return cached
    }
    if tier != .full,
      let higher = cachedImage(device: device, threadId: threadId, source: source, tier: .full)
        ?? (tier == .thumb
          ? cachedImage(device: device, threadId: threadId, source: source, tier: .preview) : nil)
    {
      return higher
    }
    let key = cacheKey(device: device, threadId: threadId, source: source, tier: tier)
    let devID = device.id
    let fullKey = cacheKey(device: device, threadId: threadId, source: source, tier: .full)
    let previewKey = cacheKey(device: device, threadId: threadId, source: source, tier: .preview)
    let maxPx = tier.maxPixelSize

    return try await ModexImageRequestCoalescer.shared.load(key: key) {
      if let cached = ModexImageCache.shared.image(forKey: key) {
        return cached
      }
      // Check L2 persistent disk cache off-main-thread before touching the network.
      let diskData: Data? = await Task.detached(priority: .userInitiated) {
        if let exact = ModexMediaDiskCache.shared.readDataSync(deviceID: devID, cacheKey: key) {
          return exact
        }
        if tier != .full {
          if let full = ModexMediaDiskCache.shared.readDataSync(deviceID: devID, cacheKey: fullKey) {
            return full
          }
          if tier == .thumb,
            let preview = ModexMediaDiskCache.shared.readDataSync(deviceID: devID, cacheKey: previewKey)
          {
            return preview
          }
        }
        return nil
      }.value

      let bytes: Data
      if let diskData {
        bytes = diskData
      } else {
        let (fetched, _) = try await fetchBytes(
          device: device, threadId: threadId, source: source, tier: tier)
        bytes = fetched
      }
      try Task.checkCancellation()
      let decoded = await Task.detached(priority: .userInitiated) {
        ModexImageCache.downsampleSync(data: bytes, maxPixelSize: maxPx)
      }.value
      guard let decoded else {
        throw LinkFailure.rejected
      }
      ModexImageCache.shared.insert(decoded, forKey: key)
      return decoded
    }
  }
}

// MARK: - Save & Share Helpers

enum ModexImageActions {
  enum SaveResult {
    case saved
    case denied
    case failed(String)
  }

  static func saveToPhotos(data: Data?, fallbackImage: UIImage?) async -> SaveResult {
    let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
    guard status == .authorized || status == .limited else { return .denied }
    do {
      try await PHPhotoLibrary.shared().performChanges {
        if let data, !data.isEmpty {
          let req = PHAssetCreationRequest.forAsset()
          req.addResource(with: .photo, data: data, options: nil)
        } else if let fallbackImage {
          PHAssetChangeRequest.creationRequestForAsset(from: fallbackImage)
        }
      }
      return .saved
    } catch {
      return .failed(error.localizedDescription)
    }
  }

  @MainActor
  static func saveWithFeedback(data: Data?, fallbackImage: UIImage?) async {
    switch await saveToPhotos(data: data, fallbackImage: fallbackImage) {
    case .saved:
      UINotificationFeedbackGenerator().notificationOccurred(.success)
      CopiedHUD.show(String(localized: "已保存到相册"))
    case .denied:
      UINotificationFeedbackGenerator().notificationOccurred(.error)
      CopiedHUD.show(String(localized: "请在系统设置中开启相册权限"))
    case .failed:
      UINotificationFeedbackGenerator().notificationOccurred(.error)
      CopiedHUD.show(String(localized: "保存失败"))
    }
  }
}

// MARK: - Full-Screen Swipeable & Zoomable Gallery

struct FullScreenImageGallerySheet: View {
  let presentation: GalleryPresentation
  var reloadEpoch: Int = 0
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    FullScreenGalleryRepresentable(
      presentation: presentation,
      reloadEpoch: reloadEpoch,
      onDismiss: {
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) { dismiss() }
      }
    )
    .ignoresSafeArea()
    .preferredColorScheme(.dark)
  }
}

private struct FullScreenGalleryRepresentable: UIViewControllerRepresentable {
  let presentation: GalleryPresentation
  let reloadEpoch: Int
  let onDismiss: () -> Void

  func makeUIViewController(context: Context) -> ModexGalleryViewController {
    ModexGalleryViewController(
      presentation: presentation,
      initialReloadEpoch: reloadEpoch,
      onDismiss: onDismiss
    )
  }

  func updateUIViewController(_ uiViewController: ModexGalleryViewController, context: Context) {
    uiViewController.updateReloadEpoch(reloadEpoch)
  }
}

private final class ModexGalleryViewController: UIViewController,
  UIPageViewControllerDataSource,
  UIPageViewControllerDelegate,
  UIGestureRecognizerDelegate
{
  private let presentation: GalleryPresentation
  private let onDismiss: () -> Void
  private var currentIndex: Int
  private var pageVC: UIPageViewController!
  private let backgroundView = UIView()
  private let chromeContainer = PassthroughView()
  private let counterPill = UILabel()
  private let captionLabel = UILabel()
  private let bottomBar = PassthroughView()
  private var chromeVisible = true
  private var activeShareFile: SharedDocument?
  private var lastReloadEpoch: Int

  override var prefersStatusBarHidden: Bool { true }

  init(
    presentation: GalleryPresentation,
    initialReloadEpoch: Int = 0,
    onDismiss: @escaping () -> Void
  ) {
    self.presentation = presentation
    self.lastReloadEpoch = initialReloadEpoch
    self.onDismiss = onDismiss
    self.currentIndex = presentation.initialIndex
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .overFullScreen
    overrideUserInterfaceStyle = .dark
  }

  func updateReloadEpoch(_ epoch: Int) {
    guard epoch != lastReloadEpoch else { return }
    lastReloadEpoch = epoch
    guard isViewLoaded, let pages = pageVC?.viewControllers as? [ModexZoomPageController] else {
      return
    }
    for page in pages {
      page.retryIfNeeded()
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  deinit {
    activeShareFile?.remove()
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    overrideUserInterfaceStyle = .dark
    view.backgroundColor = .clear

    backgroundView.frame = view.bounds
    backgroundView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    backgroundView.backgroundColor = .black
    view.addSubview(backgroundView)

    pageVC = UIPageViewController(
      transitionStyle: .scroll,
      navigationOrientation: .horizontal,
      options: [.interPageSpacing: 20]
    )
    pageVC.dataSource = self
    pageVC.delegate = self
    addChild(pageVC)
    pageVC.view.frame = view.bounds
    pageVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    pageVC.view.backgroundColor = .clear
    view.addSubview(pageVC.view)
    pageVC.didMove(toParent: self)

    if let initial = makePage(at: currentIndex) {
      pageVC.setViewControllers([initial], direction: .forward, animated: false)
    }

    setupChrome()
    updateChromeLabels()

    let pan = UIPanGestureRecognizer(target: self, action: #selector(handleDismissPan(_:)))
    pan.delegate = self
    view.addGestureRecognizer(pan)
  }

  private func setupChrome() {
    chromeContainer.translatesAutoresizingMaskIntoConstraints = false
    chromeContainer.isUserInteractionEnabled = true
    view.addSubview(chromeContainer)
    NSLayoutConstraint.activate([
      chromeContainer.topAnchor.constraint(equalTo: view.topAnchor),
      chromeContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      chromeContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      chromeContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
    ])

    // Top bar: counter pill + close button
    let closeBtn = makeGlassIconButton(systemName: "xmark", accessibilityLabel: String(localized: "关闭"))
    closeBtn.accessibilityIdentifier = "gallery.close"
    closeBtn.addTarget(self, action: #selector(handleClose), for: .touchUpInside)
    chromeContainer.addSubview(closeBtn)

    counterPill.translatesAutoresizingMaskIntoConstraints = false
    counterPill.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
    counterPill.textColor = .white
    counterPill.textAlignment = .center
    counterPill.backgroundColor = UIColor.black.withAlphaComponent(0.55)
    counterPill.layer.cornerRadius = 14
    counterPill.clipsToBounds = true
    counterPill.layer.borderWidth = 0.6
    counterPill.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
    chromeContainer.addSubview(counterPill)

    NSLayoutConstraint.activate([
      closeBtn.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
      closeBtn.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
      closeBtn.widthAnchor.constraint(equalToConstant: 38),
      closeBtn.heightAnchor.constraint(equalToConstant: 38),

      counterPill.centerYAnchor.constraint(equalTo: closeBtn.centerYAnchor),
      counterPill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      counterPill.heightAnchor.constraint(equalToConstant: 28),
      counterPill.widthAnchor.constraint(greaterThanOrEqualToConstant: 62),
    ])

    // Bottom bar: caption + save & share pills
    bottomBar.translatesAutoresizingMaskIntoConstraints = false
    chromeContainer.addSubview(bottomBar)

    captionLabel.translatesAutoresizingMaskIntoConstraints = false
    captionLabel.font = .systemFont(ofSize: 13.5, weight: .medium)
    captionLabel.textColor = UIColor.white.withAlphaComponent(0.9)
    captionLabel.numberOfLines = 2
    captionLabel.textAlignment = .center
    bottomBar.addSubview(captionLabel)

    let saveBtn = makeGlassActionPill(title: String(localized: "保存"), systemName: "square.and.arrow.down")
    saveBtn.accessibilityIdentifier = "gallery.save"
    saveBtn.addTarget(self, action: #selector(handleSave), for: .touchUpInside)

    let shareBtn = makeGlassActionPill(title: String(localized: "分享"), systemName: "square.and.arrow.up")
    shareBtn.accessibilityIdentifier = "gallery.share"
    shareBtn.addTarget(self, action: #selector(handleShare), for: .touchUpInside)

    let actions = UIStackView(arrangedSubviews: [saveBtn, shareBtn])
    actions.translatesAutoresizingMaskIntoConstraints = false
    actions.axis = .horizontal
    actions.spacing = 12
    actions.distribution = .equalSpacing
    bottomBar.addSubview(actions)

    NSLayoutConstraint.activate([
      bottomBar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
      bottomBar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
      bottomBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),

      captionLabel.topAnchor.constraint(equalTo: bottomBar.topAnchor),
      captionLabel.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor),
      captionLabel.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor),

      actions.topAnchor.constraint(equalTo: captionLabel.bottomAnchor, constant: 12),
      actions.centerXAnchor.constraint(equalTo: bottomBar.centerXAnchor),
      actions.bottomAnchor.constraint(equalTo: bottomBar.bottomAnchor),
    ])

    // Allow taps outside buttons to pass through chromeContainer to the scroll view
    chromeContainer.isUserInteractionEnabled = true
  }

  private func makeGlassIconButton(systemName: String, accessibilityLabel: String) -> UIButton {
    var config = UIButton.Configuration.plain()
    config.image = UIImage(
      systemName: systemName,
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
    )
    config.baseForegroundColor = .white
    let btn = UIButton(configuration: config)
    btn.translatesAutoresizingMaskIntoConstraints = false
    btn.backgroundColor = UIColor.black.withAlphaComponent(0.55)
    btn.layer.cornerRadius = 19
    btn.layer.borderWidth = 0.6
    btn.layer.borderColor = UIColor.white.withAlphaComponent(0.20).cgColor
    btn.accessibilityLabel = accessibilityLabel
    return btn
  }

  private func makeGlassActionPill(title: String, systemName: String) -> UIButton {
    var config = UIButton.Configuration.plain()
    config.title = title
    config.image = UIImage(
      systemName: systemName,
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)
    )
    config.imagePadding = 6
    config.baseForegroundColor = .white
    config.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 16, bottom: 9, trailing: 16)
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var out = incoming
      out.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
      return out
    }
    let btn = UIButton(configuration: config)
    btn.translatesAutoresizingMaskIntoConstraints = false
    btn.backgroundColor = UIColor.black.withAlphaComponent(0.58)
    btn.layer.cornerRadius = 19
    btn.layer.borderWidth = 0.6
    btn.layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
    return btn
  }

  private func updateChromeLabels() {
    let total = presentation.items.count
    if total > 1 {
      counterPill.isHidden = false
      counterPill.text = "  \(currentIndex + 1) / \(total)  "
    } else {
      counterPill.isHidden = true
    }
    if presentation.items.indices.contains(currentIndex) {
      let title = presentation.items[currentIndex].title.trimmingCharacters(in: .whitespacesAndNewlines)
      captionLabel.text = title
      captionLabel.isHidden = title.isEmpty
    } else {
      captionLabel.isHidden = true
    }
  }

  private func toggleChrome() {
    chromeVisible.toggle()
    UIView.animate(withDuration: 0.2) {
      self.chromeContainer.alpha = self.chromeVisible ? 1 : 0
    }
  }

  private func makePage(at index: Int) -> ModexZoomPageController? {
    guard presentation.items.indices.contains(index) else { return nil }
    let vc = ModexZoomPageController(
      item: presentation.items[index],
      device: presentation.device,
      threadId: presentation.threadId,
      onSingleTap: { [weak self] in self?.toggleChrome() },
      onRequestSave: { [weak self] in self?.handleSave() },
      onRequestShare: { [weak self] in self?.handleShare() }
    )
    vc.view.tag = index
    return vc
  }

  // Forward non-control touches on chromeContainer to pageVC
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    backgroundView.frame = view.bounds
    pageVC?.view.frame = view.bounds
  }

  // MARK: - UIPageViewControllerDataSource / Delegate

  func pageViewController(
    _ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController
  ) -> UIViewController? {
    let idx = viewController.view.tag
    guard idx > 0 else { return nil }
    return makePage(at: idx - 1)
  }

  func pageViewController(
    _ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController
  ) -> UIViewController? {
    let idx = viewController.view.tag
    guard idx < presentation.items.count - 1 else { return nil }
    return makePage(at: idx + 1)
  }

  func pageViewController(
    _ pageViewController: UIPageViewController,
    didFinishAnimating finished: Bool,
    previousViewControllers: [UIViewController],
    transitionCompleted completed: Bool
  ) {
    guard completed, let active = pageViewController.viewControllers?.first else { return }
    currentIndex = active.view.tag
    updateChromeLabels()
  }

  // MARK: - Pull to Dismiss

  func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
    if let current = pageVC.viewControllers?.first as? ModexZoomPageController,
      current.scrollView.zoomScale > 1.01
    {
      return false
    }
    let v = pan.velocity(in: view)
    return abs(v.y) > abs(v.x) * 1.3 && abs(v.y) > 20
  }

  @objc private func handleDismissPan(_ pan: UIPanGestureRecognizer) {
    let t = pan.translation(in: view)
    let v = pan.velocity(in: view)
    let progress = min(1.0, abs(t.y) / 220.0)
    switch pan.state {
    case .changed:
      backgroundView.alpha = max(0, 1.0 - progress * 1.25)
      chromeContainer.alpha = chromeVisible ? max(0, 1.0 - progress * 2.2) : 0
      let scale = max(0.72, 1.0 - progress * 0.28)
      pageVC.view.transform = CGAffineTransform(translationX: t.x * 0.35, y: t.y).scaledBy(
        x: scale, y: scale)
      pageVC.view.alpha = max(0.25, 1.0 - progress * 0.65)
    case .ended, .cancelled:
      if progress > 0.24 || abs(v.y) > 420 {
        UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut]) {
          self.pageVC.view.transform = CGAffineTransform(
            translationX: t.x * 0.35, y: t.y + (t.y > 0 ? 28 : -28)
          ).scaledBy(x: 0.62, y: 0.62)
          self.pageVC.view.alpha = 0
          self.backgroundView.alpha = 0
          self.chromeContainer.alpha = 0
        } completion: { _ in
          self.onDismiss()
        }
      } else {
        UIView.animate(
          withDuration: 0.24, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0
        ) {
          self.pageVC.view.transform = .identity
          self.pageVC.view.alpha = 1
          self.backgroundView.alpha = 1
          self.chromeContainer.alpha = self.chromeVisible ? 1 : 0
        }
      }
    default:
      break
    }
  }

  @objc private func handleClose() {
    UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut]) {
      self.pageVC.view.transform = CGAffineTransform(scaleX: 0.88, y: 0.88)
      self.pageVC.view.alpha = 0
      self.backgroundView.alpha = 0
      self.chromeContainer.alpha = 0
    } completion: { _ in
      self.onDismiss()
    }
  }

  @objc private func handleSave() {
    guard presentation.items.indices.contains(currentIndex) else { return }
    let item = presentation.items[currentIndex]
    let page = pageVC.viewControllers?.first as? ModexZoomPageController
    let existingData = page?.originalData
    let existingImage = page?.imageView.image
    Task { @MainActor [weak self] in
      guard let self else { return }
      var data = existingData
      if data == nil {
        data = try? await ModexImageLoader.fetchBytes(
          device: self.presentation.device, threadId: self.presentation.threadId,
          source: item.source, tier: .full
        ).data
      }
      await ModexImageActions.saveWithFeedback(data: data, fallbackImage: existingImage)
    }
  }

  @objc private func handleShare() {
    guard presentation.items.indices.contains(currentIndex) else { return }
    let item = presentation.items[currentIndex]
    let page = pageVC.viewControllers?.first as? ModexZoomPageController
    let existingData = page?.originalData
    let existingName = page?.originalName
    let fallbackImage = page?.imageView.image
    Task { @MainActor [weak self] in
      guard let self else { return }
      var payload = existingData
      var filename = existingName ?? item.source.defaultFilename
      if payload == nil,
        let fetched = try? await ModexImageLoader.fetchBytes(
          device: self.presentation.device, threadId: self.presentation.threadId,
          source: item.source, tier: .full)
      {
        payload = fetched.data
        filename = fetched.name
      }
      var activityItems: [Any] = []
      if let payload, let shared = try? SharedDocument(data: payload, name: filename) {
        self.activeShareFile?.remove()
        self.activeShareFile = shared
        activityItems = [shared.url]
      } else if let fallbackImage {
        activityItems = [fallbackImage]
      } else {
        CopiedHUD.show(String(localized: "图片尚未加载完成"))
        return
      }
      let sheet = UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
      sheet.completionWithItemsHandler = { [weak self] _, _, _, _ in
        self?.activeShareFile?.remove()
        self?.activeShareFile = nil
      }
      if let pop = sheet.popoverPresentationController {
        pop.sourceView = self.view
        pop.sourceRect = CGRect(x: self.view.bounds.midX, y: self.view.bounds.maxY - 60, width: 1, height: 1)
        pop.permittedArrowDirections = []
      }
      self.present(sheet, animated: true)
    }
  }
}

// Pass-through container so chromeContainer doesn't swallow scroll/zoom gestures outside buttons.
private final class PassthroughView: UIView {
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    let hit = super.hitTest(point, with: event)
    return hit === self ? nil : hit
  }
}

private final class ModexZoomPageController: UIViewController, UIScrollViewDelegate {
  let item: GalleryImageItem
  let device: Device
  let threadId: String
  let onSingleTap: () -> Void
  let onRequestSave: () -> Void
  let onRequestShare: () -> Void

  let scrollView = UIScrollView()
  let imageView = UIImageView()
  private let spinner = UIActivityIndicatorView(style: .large)
  private let errorLabel = UILabel()
  private var loadTask: Task<Void, Never>?
  private var lastLayoutSize: CGSize = .zero
  private(set) var originalData: Data?
  private(set) var originalName: String?

  init(
    item: GalleryImageItem,
    device: Device,
    threadId: String,
    onSingleTap: @escaping () -> Void,
    onRequestSave: @escaping () -> Void,
    onRequestShare: @escaping () -> Void
  ) {
    self.item = item
    self.device = device
    self.threadId = threadId
    self.onSingleTap = onSingleTap
    self.onRequestSave = onRequestSave
    self.onRequestShare = onRequestShare
    super.init(nibName: nil, bundle: nil)
  }

  deinit { loadTask?.cancel() }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    overrideUserInterfaceStyle = .dark
    view.backgroundColor = .clear

    scrollView.frame = view.bounds
    scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    scrollView.delegate = self
    scrollView.minimumZoomScale = 1.0
    scrollView.maximumZoomScale = 4.5
    scrollView.showsHorizontalScrollIndicator = false
    scrollView.showsVerticalScrollIndicator = false
    scrollView.contentInsetAdjustmentBehavior = .never
    view.addSubview(scrollView)

    imageView.contentMode = .scaleAspectFit
    imageView.clipsToBounds = true
    scrollView.addSubview(imageView)

    spinner.color = .white
    spinner.hidesWhenStopped = true
    view.addSubview(spinner)

    errorLabel.text = String(localized: "图片暂时无法读取，请在电脑上查看。")
    errorLabel.textColor = UIColor.white.withAlphaComponent(0.75)
    errorLabel.font = .systemFont(ofSize: 14)
    errorLabel.textAlignment = .center
    errorLabel.numberOfLines = 0
    errorLabel.isHidden = true
    view.addSubview(errorLabel)

    let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
    doubleTap.numberOfTapsRequired = 2
    view.addGestureRecognizer(doubleTap)

    let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
    singleTap.numberOfTapsRequired = 1
    singleTap.require(toFail: doubleTap)
    view.addGestureRecognizer(singleTap)

    let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
    longPress.minimumPressDuration = 0.45
    view.addGestureRecognizer(longPress)

    loadFullImage()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    spinner.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
    errorLabel.frame = view.bounds.insetBy(dx: 32, dy: 32)
    let size = view.bounds.size
    guard size.width > 0, size.height > 0 else { return }
    if size != lastLayoutSize {
      lastLayoutSize = size
      if scrollView.zoomScale != 1.0 {
        scrollView.setZoomScale(1.0, animated: false)
      }
      updateImageFrame()
    } else if scrollView.zoomScale <= 1.01 {
      updateImageFrame()
    }
  }

  func retryIfNeeded() {
    guard originalData == nil || imageView.image == nil || !errorLabel.isHidden else { return }
    errorLabel.isHidden = true
    loadFullImage()
  }

  private func loadFullImage() {
    // Stage 1: Show best cached preview/thumbnail immediately (zero flicker!)
    if let instant = ModexImageLoader.cachedBestImage(
      device: device, threadId: threadId, source: item.source)
    {
      imageView.image = instant
      updateImageFrame()
    } else {
      spinner.startAnimating()
    }

    // Stage 2: Fetch full original resolution in background
    loadTask?.cancel()
    loadTask = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let (data, name) = try await ModexImageLoader.fetchBytes(
          device: self.device, threadId: self.threadId, source: self.item.source, tier: .full)
        guard !Task.isCancelled else { return }
        self.originalData = data
        self.originalName = name
        let decoded = await Task.detached(priority: .userInitiated) {
          ModexImageCache.downsampleSync(data: data, maxPixelSize: 3200)
        }.value
        guard !Task.isCancelled else { return }
        self.spinner.stopAnimating()
        if let decoded {
          ModexImageCache.shared.insert(
            decoded,
            forKey: ModexImageLoader.cacheKey(
              device: self.device, threadId: self.threadId, source: self.item.source, tier: .full))
          self.imageView.image = decoded
          self.errorLabel.isHidden = true
          if self.scrollView.zoomScale <= 1.01 {
            self.updateImageFrame()
          }
        } else if self.imageView.image == nil {
          self.errorLabel.isHidden = false
        }
      } catch {
        guard !Task.isCancelled else { return }
        self.spinner.stopAnimating()
        if self.imageView.image == nil {
          self.errorLabel.isHidden = false
        }
      }
    }
  }

  private func updateImageFrame() {
    guard let img = imageView.image, img.size.width > 0, img.size.height > 0 else {
      imageView.frame = view.bounds
      scrollView.contentSize = view.bounds.size
      return
    }
    let bounds = view.bounds.size
    guard bounds.width > 0, bounds.height > 0 else { return }
    let ratio = min(bounds.width / img.size.width, bounds.height / img.size.height)
    let w = img.size.width * ratio
    let h = img.size.height * ratio
    imageView.frame = CGRect(x: max(0, (bounds.width - w) / 2), y: max(0, (bounds.height - h) / 2), width: w, height: h)
    scrollView.contentSize = bounds
  }

  func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

  func scrollViewDidZoom(_ scrollView: UIScrollView) {
    let bounds = scrollView.bounds.size
    var frame = imageView.frame
    frame.origin.x = frame.size.width < bounds.width ? (bounds.width - frame.size.width) / 2 : 0
    frame.origin.y = frame.size.height < bounds.height ? (bounds.height - frame.size.height) / 2 : 0
    imageView.frame = frame
  }

  @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
    if scrollView.zoomScale > 1.05 {
      scrollView.setZoomScale(1.0, animated: true)
    } else {
      let point = gesture.location(in: imageView)
      let w = view.bounds.width / 2.5
      let h = view.bounds.height / 2.5
      scrollView.zoom(to: CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h), animated: true)
    }
  }

  @objc private func handleSingleTap() {
    onSingleTap()
  }

  @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
    guard gesture.state == .began else { return }
    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
    sheet.addAction(UIAlertAction(title: String(localized: "保存到相册"), style: .default) { [weak self] _ in
      self?.onRequestSave()
    })
    sheet.addAction(UIAlertAction(title: String(localized: "拷贝图片"), style: .default) { [weak self] _ in
      if let img = self?.imageView.image {
        UIPasteboard.general.image = img
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        CopiedHUD.show(String(localized: "已拷贝图片"))
      }
    })
    sheet.addAction(UIAlertAction(title: String(localized: "分享图片"), style: .default) { [weak self] _ in
      self?.onRequestShare()
    })
    sheet.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel))
    if let pop = sheet.popoverPresentationController {
      pop.sourceView = view
      pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
      pop.permittedArrowDirections = []
    }
    present(sheet, animated: true)
  }
}
