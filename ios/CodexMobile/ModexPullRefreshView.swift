// Adapted from Multigravity's AntigravityPullRefreshView. See ../Multigravity-LICENSE.txt.
import QuartzCore
import UIKit

/// Native 120Hz "Modex 7-Color Rainbow Spring" pull-to-refresh control for `HomeView`.
///
/// Architecture note (iOS 18 / 26 / 27 Large Title NavigationBar compatibility):
/// UIKit's `_UINavigationBarRefreshControlHost` reparents/clips custom subviews inside `UIRefreshControl`
/// whenever a large-title `UINavigationBar` is present, making in-control custom views invisible during
/// live pull-down. Therefore `ModexRefreshControl` acts purely as the invisible native refresh trigger
/// & scroll-inset holder (with default system spinner subviews hidden), while its companion `overlayCanvas`
/// is mounted directly on the scroll view's host container (above `UICollectionView`, below `UINavigationBar`)
/// tracking the exact live gap between the top toolbar row and the moving large title.
///
/// Four-stage choreography synced 1:1 with Modex Android (zero white card, true EvenOdd hollow M cutout):
/// 1. Pulling (Rainbow Spring Stretch): Glossy blue Modex cloud with transparent hollow M rides near the
///    bottom of the open pull gap while 7 feather-light translucent rainbow wireframe cloud+M coils
///    (Coral Red closest -> Warm Orange -> Solar Gold -> Emerald Green -> Teal Cyan -> Sky Blue ->
///    Indigo-Violet topmost, strictly zero magenta) stretch upward like a damped spring with micro-lag.
/// 2. Releasing / Converging (Elastic Spring Rebound): Releasing above threshold fires a staggered
///    top-down underdamped spring recoil — the 7 rainbow coils snap back into the solid Modex cloud with
///    genuine elastic overshoot & squash-and-bounce, blooming one crisp blue confirmation ring.
/// 3. Refreshing (Weightless Hover): Unified Modex cloud floats weightlessly in clean negative space with
///    a subtle periodic translucent contour breath.
/// 4. Completing (Prism Shimmer Lift-Off): Diagonal specular sheen glides across the Modex cloud with one
///    delicate outer echo contour, then lifts weightlessly upward and dissolves cleanly to `isHidden = true`.
@MainActor
final class ModexRefreshControl: UIRefreshControl {
  var onRefresh: (() async -> Void)?

  private let overlayCanvas = ModexPullRefreshCanvasView()
  private weak var hostView: UIView?
  private weak var trackedScrollView: UIScrollView?
  private var refreshTask: Task<Void, Never>?
  private var exitTask: Task<Void, Never>?
  private var settleTask: Task<Void, Never>?
  private var lastPullDistance: CGFloat = 0
  private var lastRawPullDistance: CGFloat = 0
  private var lastSlotHeight: CGFloat = 0
  private var lastSignedSlotGap: CGFloat = 0
  private var lastReleaseVelocityY: CGFloat = 0
  private var isUserDragging = false
  private var pendingRefreshOnRelease = false
  private var needsEndRefreshingAfterDrag = false
  private var lastEndRefreshingTime: CFTimeInterval = 0
  private var didFireThresholdHaptic = false
  private let haptic = UIImpactFeedbackGenerator(style: .light)

  /// Pull distance (pt) mapped to progress = 1.0 (armed threshold; tuned for both slow pulls & quick flicks).
  private let pullThreshold: CGFloat = 80
  /// Minimum visible duration for fast-flick bloom + elastic rebound + hover (keeps Demo Mode instant refresh crisp).
  private let minActiveDuration: CFTimeInterval = 0.88
  /// Weightless upward float + uniform dissolve duration.
  private let exitDuration: CFTimeInterval = 0.66

  var isActiveCycle: Bool {
    overlayCanvas.isActiveCycle
  }

  var isCompleting: Bool {
    overlayCanvas.isCompleting
  }

  var isHoldingRefresh: Bool {
    isRefreshing || pendingRefreshOnRelease || refreshTask != nil || exitTask != nil
      || overlayCanvas.isActiveCycle
  }

  /// True briefly right after `endRefreshing()` while UIKit animates `adjustedContentInset.top` back down.
  var isRecentlyEnded: Bool {
    lastEndRefreshingTime > 0 && (CACurrentMediaTime() - lastEndRefreshingTime) < 0.55
  }

  override init() {
    super.init()
    configure()
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    configure()
  }

  private func configure() {
    tintColor = .clear
    attributedTitle = nil
    backgroundColor = .clear
    clipsToBounds = false

    overlayCanvas.isUserInteractionEnabled = false
    overlayCanvas.backgroundColor = .clear
    overlayCanvas.clipsToBounds = true
    overlayCanvas.isHidden = true

    addTarget(self, action: #selector(handleValueChanged), for: .valueChanged)
  }

  deinit {
    refreshTask?.cancel()
    exitTask?.cancel()
    settleTask?.cancel()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    // Hide UIKit's default spinner subviews cleanly without relying on private view class names.
    for subview in subviews {
      if !subview.isHidden { subview.isHidden = true }
      if subview.alpha != 0 { subview.alpha = 0 }
    }
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil {
      cancelAndReset()
    }
  }

  func needsOverlayAttachment(in scrollView: UIScrollView) -> Bool {
    guard let container = scrollView.superview else { return false }
    if trackedScrollView !== scrollView { return true }
    if overlayCanvas.superview !== container { return true }
    if let svIdx = container.subviews.firstIndex(of: scrollView),
      let cIdx = container.subviews.firstIndex(of: overlayCanvas),
      cIdx < svIdx
    {
      return true
    }
    return false
  }

  func attachOverlay(to scrollView: UIScrollView) {
    guard let container = scrollView.superview else { return }
    if trackedScrollView !== scrollView {
      trackedScrollView?.panGestureRecognizer.removeTarget(
        self, action: #selector(handlePanGesture(_:)))
      trackedScrollView = scrollView
      scrollView.panGestureRecognizer.addTarget(self, action: #selector(handlePanGesture(_:)))
    }
    if overlayCanvas.superview !== container {
      overlayCanvas.removeFromSuperview()
      container.insertSubview(overlayCanvas, aboveSubview: scrollView)
      hostView = container
    } else {
      hostView = container
      if let svIdx = container.subviews.firstIndex(of: scrollView),
        let cIdx = container.subviews.firstIndex(of: overlayCanvas),
        cIdx < svIdx
      {
        container.insertSubview(overlayCanvas, aboveSubview: scrollView)
      }
    }
  }

  func detachOverlay() {
    trackedScrollView?.panGestureRecognizer.removeTarget(
      self, action: #selector(handlePanGesture(_:)))
    trackedScrollView = nil
    cancelAndReset()
    overlayCanvas.removeFromSuperview()
    hostView = nil
  }

  /// Preempts any winding-down `.completing` exit so consecutive pulls always respond instantaneously.
  private func preemptCompletingIfNeeded() {
    guard refreshTask == nil, overlayCanvas.isCompleting else { return }
    exitTask?.cancel()
    exitTask = nil
    settleTask?.cancel()
    settleTask = nil
    pendingRefreshOnRelease = false
    didFireThresholdHaptic = false
    if isRefreshing {
      if isUserDragging {
        // Defer `endRefreshing()` until drag ends so UIKit never yanks `adjustedContentInset` mid-drag.
        needsEndRefreshingAfterDrag = true
      } else {
        needsEndRefreshingAfterDrag = false
        lastEndRefreshingTime = CACurrentMediaTime()
        super.endRefreshing()
      }
    }
    overlayCanvas.resetToIdle()
  }

  /// Called on every scroll-offset / navBar-bounds update from `HostNavBarBridge`.
  func updateScrollState(
    pullDistance: CGFloat,
    rawPullDistance: CGFloat = 0,
    signedSlotGap: CGFloat? = nil,
    slotFrame: CGRect,
    isDragging: Bool,
    suppressDisplay: Bool
  ) {
    if suppressDisplay {
      isUserDragging = false
      pendingRefreshOnRelease = false
      if !isRefreshing && refreshTask == nil {
        exitTask?.cancel()
        exitTask = nil
        settleTask?.cancel()
        settleTask = nil
        overlayCanvas.resetToIdle()
      } else {
        overlayCanvas.isHidden = true
      }
      return
    }

    // Auto-expire any finished `.completing` state before inspecting active cycle.
    overlayCanvas.resetIfExitExpired()

    let wasDragging = isUserDragging
    isUserDragging = isDragging

    let clampedPull = max(0, pullDistance)
    let clampedRawPull = max(0, rawPullDistance)
    lastPullDistance = clampedPull
    lastRawPullDistance = clampedRawPull
    let clampedSlotH = max(0, slotFrame.height)
    let resolvedSignedGap = signedSlotGap ?? clampedSlotH
    lastSlotHeight = clampedSlotH
    lastSignedSlotGap = resolvedSignedGap

    var activeTopBleed: CGFloat = 0
    let needsCanvasLayout = !overlayCanvas.isHidden
      || isDragging
      || overlayCanvas.isActiveCycle
      || isRefreshing
      || clampedPull > 1.0
    if slotFrame.width > 10 {
      // Extend the overlay canvas all the way to the top edge (`y = 0`) of `hostView` so the
      // floating logo rises freely without hitting any mid-air clipping edge or upper mask;
      // the bottom edge remains flush with the list top (`slotFrame.maxY`) so it never paints
      // over the Large Title or scrolled conversation cards.
      let topBleed = ModexPullRefreshGeometry.computeTopBleed(slotTopInHost: slotFrame.minY)
      activeTopBleed = topBleed
      if needsCanvasLayout {
        let expandedFrame = CGRect(
          x: slotFrame.minX,
          y: slotFrame.minY - topBleed,
          width: slotFrame.width,
          height: clampedSlotH + topBleed
        )
        if ModexPullRefreshGeometry.shouldUpdateCanvasFrame(
          current: overlayCanvas.frame, target: expandedFrame)
        {
          overlayCanvas.frame = expandedFrame
        }
        overlayCanvas.updateTopBleed(topBleed)
      }
    }

    let scrolledCompletelyOutOfView = resolvedSignedGap <= -(activeTopBleed + 24.0)

    // If the user starts a deliberate downward pull while the previous exit is still floating away,
    // immediately preempt `.completing` so the rainbow spring maps 1:1 to their pull without delay.
    let deliberateNewPull = isRefreshing ? (clampedRawPull > 5.0) : (clampedPull > 5.0)
    if isDragging && deliberateNewPull && refreshTask == nil && overlayCanvas.isCompleting {
      preemptCompletingIfNeeded()
    }

    // Handle finger release detected via scroll state transition (fallback if pan callback didn't fire first).
    if wasDragging && !isDragging {
      handleDragEnded()
      if overlayCanvas.isActiveCycle {
        overlayCanvas.isHidden = scrolledCompletelyOutOfView
        overlayCanvas.updateActiveScroll(
          signedSlotGap: resolvedSignedGap,
          overPull: clampedRawPull,
          isDragging: false
        )
        return
      }
    }

    // While actively converging / refreshing / completing, keep tracking the live signed list gap
    // so the logo rides 1:1 with the list Y-axis (hiding above the nav bar when scrolled up)
    // and still stretches the rainbow spring when over-pulled downward during `.refreshing`.
    if overlayCanvas.isActiveCycle {
      if overlayCanvas.isHidden != scrolledCompletelyOutOfView {
        overlayCanvas.isHidden = scrolledCompletelyOutOfView
      }
      overlayCanvas.updateActiveScroll(
        signedSlotGap: resolvedSignedGap,
        overPull: clampedRawPull,
        isDragging: isDragging
      )
      return
    }

    // Flush any deferred `endRefreshing()` once the finger is up and no new refresh started.
    if needsEndRefreshingAfterDrag && !isDragging && refreshTask == nil && exitTask == nil
      && !pendingRefreshOnRelease
    {
      needsEndRefreshingAfterDrag = false
      if isRefreshing {
        lastEndRefreshingTime = CACurrentMediaTime()
        super.endRefreshing()
      }
    }

    // Self-heal stale UIKit `isRefreshing == true` if scroll is not dragging and no refresh task is active.
    // Deferred by one main-queue turn so a same-runloop `.valueChanged` trigger always runs first.
    if isRefreshing && !isDragging && !pendingRefreshOnRelease && refreshTask == nil
      && exitTask == nil
    {
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        if self.isRefreshing
          && !self.isUserDragging
          && self.trackedScrollView?.isDragging != true
          && !self.pendingRefreshOnRelease
          && self.refreshTask == nil
          && self.exitTask == nil
          && !self.overlayCanvas.isActiveCycle
        {
          self.lastEndRefreshingTime = CACurrentMediaTime()
          self.endRefreshing()
          self.didFireThresholdHaptic = false
          self.overlayCanvas.resetToIdle()
        }
      }
      return
    }

    // A new pull-to-refresh gesture can ONLY begin while the user is actively dragging.
    // Passive scroll-view rebounds (e.g. UIKit collapsing after `endRefreshing()` or top momentum bounce)
    // must never resurrect `.pulling` out of `.idle`.
    if overlayCanvas.isIdle && !isDragging {
      didFireThresholdHaptic = false
      pendingRefreshOnRelease = false
      return
    }

    if clampedPull <= 1.0 && clampedSlotH <= 1.0 && !isDragging {
      didFireThresholdHaptic = false
      pendingRefreshOnRelease = false
      overlayCanvas.resetToIdle()
      return
    }

    if scrolledCompletelyOutOfView {
      didFireThresholdHaptic = false
      if !overlayCanvas.isIdle {
        overlayCanvas.resetToIdle()
      }
      return
    }

    let progress = clampedPull / pullThreshold
    if progress >= 1.0 && !didFireThresholdHaptic {
      didFireThresholdHaptic = true
      haptic.prepare()
      haptic.impactOccurred(intensity: 0.72)
    } else if progress < 0.72 {
      didFireThresholdHaptic = false
    }

    overlayCanvas.updatePulling(
      signedSlotGap: resolvedSignedGap,
      progress: progress,
      isDragging: isDragging
    )
  }

  @objc private func handlePanGesture(_ gesture: UIPanGestureRecognizer) {
    switch gesture.state {
    case .began:
      isUserDragging = true
      overlayCanvas.resetIfExitExpired()
    case .changed:
      isUserDragging = true
    case .ended, .cancelled, .failed:
      lastReleaseVelocityY = trackedScrollView.map { gesture.velocity(in: $0).y } ?? 0
      isUserDragging = false
      handleDragEnded()
    default:
      break
    }
  }

  private func handleDragEnded() {
    overlayCanvas.resetIfExitExpired()
    guard refreshTask == nil, !overlayCanvas.isActiveCycle else { return }

    if pendingRefreshOnRelease {
      pendingRefreshOnRelease = false
      needsEndRefreshingAfterDrag = false
      let releaseVelY = lastReleaseVelocityY
      lastReleaseVelocityY = 0
      // If user dragged far back up or flicked upward before lifting finger, abort cleanly instead of refreshing.
      if lastPullDistance < pullThreshold * 0.55 || releaseVelY < -200 {
        if isRefreshing {
          lastEndRefreshingTime = CACurrentMediaTime()
          super.endRefreshing()
        }
        didFireThresholdHaptic = false
        overlayCanvas.resetToIdle()
        return
      }
      startConvergeAndRefresh()
      return
    }

    // User pulled past our spring threshold (80pt) or executed a deliberate brisk downward flick
    // at the top of the list (>= 48pt rubber-band pull with strong downward release velocity).
    let isFastDownwardFlick = needsEndRefreshingAfterDrag
      ? (lastRawPullDistance >= 28 && lastReleaseVelocityY >= 420)
      : (lastPullDistance >= 48 && lastReleaseVelocityY >= 420)
    let passedThreshold = needsEndRefreshingAfterDrag
      ? (lastPullDistance >= max(pullThreshold, 96) && lastRawPullDistance >= 36
        && lastReleaseVelocityY > -200)
      : (lastPullDistance >= pullThreshold && lastReleaseVelocityY > -200)
    lastReleaseVelocityY = 0
    if passedThreshold || isFastDownwardFlick {
      needsEndRefreshingAfterDrag = false
      if !isRefreshing {
        super.beginRefreshing()
      }
      if let sv = trackedScrollView {
        let targetY = -sv.adjustedContentInset.top
        if sv.contentOffset.y > targetY + 2 {
          sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: targetY), animated: true)
        }
      }
      startConvergeAndRefresh()
      return
    }

    // If a previous refresh deferred `endRefreshing()` because the user dragged again, flush it now.
    if needsEndRefreshingAfterDrag {
      needsEndRefreshingAfterDrag = false
      if isRefreshing {
        lastEndRefreshingTime = CACurrentMediaTime()
        super.endRefreshing()
      }
    }
  }

  func cancelAndReset() {
    refreshTask?.cancel()
    refreshTask = nil
    exitTask?.cancel()
    exitTask = nil
    settleTask?.cancel()
    settleTask = nil
    isUserDragging = false
    pendingRefreshOnRelease = false
    needsEndRefreshingAfterDrag = false
    didFireThresholdHaptic = false
    if isRefreshing {
      lastEndRefreshingTime = CACurrentMediaTime()
      super.endRefreshing()
    }
    overlayCanvas.resetToIdle()
  }

  @objc private func handleValueChanged() {
    overlayCanvas.resetIfExitExpired()
    if refreshTask == nil && overlayCanvas.isCompleting {
      preemptCompletingIfNeeded()
    }
    guard refreshTask == nil, !overlayCanvas.isActiveCycle else { return }
    exitTask?.cancel()
    exitTask = nil
    settleTask?.cancel()
    settleTask = nil
    needsEndRefreshingAfterDrag = false

    // Do not snap back while the user's finger is still pulling the spring — wait for release!
    if isUserDragging || trackedScrollView?.isDragging == true {
      pendingRefreshOnRelease = true
      if !didFireThresholdHaptic {
        didFireThresholdHaptic = true
        haptic.prepare()
        haptic.impactOccurred(intensity: 0.78)
      }
      return
    }

    startConvergeAndRefresh()
  }

  private func startConvergeAndRefresh() {
    guard refreshTask == nil else { return }
    exitTask?.cancel()
    exitTask = nil
    settleTask?.cancel()
    settleTask = nil
    pendingRefreshOnRelease = false
    needsEndRefreshingAfterDrag = false

    if !didFireThresholdHaptic {
      didFireThresholdHaptic = true
      haptic.prepare()
      haptic.impactOccurred(intensity: 0.85)
    }

    let startTime = CACurrentMediaTime()
    let initialProgress = max(1.0, lastPullDistance / pullThreshold)
    let initialGap =
      lastSignedSlotGap > 1.0 ? lastSignedSlotGap : max(lastSlotHeight, lastPullDistance, 62)
    let bloomExtraSec = overlayCanvas.beginElasticRebound(
      fromPullProgress: initialProgress,
      currentSignedSlotGap: initialGap
    )
    let requiredActiveDuration = max(self.minActiveDuration, bloomExtraSec + 0.80)

    let action = onRefresh
    refreshTask = Task { @MainActor [weak self] in
      if let action {
        await action()
      }
      guard let self, !Task.isCancelled else { return }

      let elapsed = CACurrentMediaTime() - startTime
      if elapsed < requiredActiveDuration {
        let remainingNs = UInt64((requiredActiveDuration - elapsed) * 1_000_000_000)
        try? await Task.sleep(nanoseconds: remainingNs)
      }
      guard !Task.isCancelled else { return }

      // Refresh work is finished: release `refreshTask` immediately so any new downward pull
      // during the exit float can preempt `.completing` without delay.
      self.refreshTask = nil
      self.beginCompletingExit()
    }
  }

  private func beginCompletingExit() {
    exitTask?.cancel()
    settleTask?.cancel()
    settleTask = nil

    let duration = self.exitDuration
    overlayCanvas.beginLiftOffExit(duration: duration)

    exitTask = Task { @MainActor [weak self] in
      // Let the prism sheen sweep and the logo begin lifting clear of the title first,
      // then trigger UIKit's smooth collapse while the logo floats upward and fades out.
      try? await Task.sleep(nanoseconds: UInt64((duration * 0.36) * 1_000_000_000))
      guard let self, !Task.isCancelled else { return }
      self.exitTask = nil
      self.finishRefreshingAndSettle()
    }
  }

  private func finishRefreshingAndSettle() {
    // Avoid calling UIKit `endRefreshing()` while the user is actively pulling downward on a new drag;
    // defer until drag ends so UIKit never wedges its internal refresh inset state.
    if isRefreshing {
      if isUserDragging && (lastRawPullDistance > 4.0 || lastPullDistance > 4.0) {
        needsEndRefreshingAfterDrag = true
      } else {
        needsEndRefreshingAfterDrag = false
        lastEndRefreshingTime = CACurrentMediaTime()
        super.endRefreshing()
      }
    }
    settleTask?.cancel()
    let remainingExitSec = (exitDuration * 0.64) + 0.08
    settleTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(remainingExitSec * 1_000_000_000))
      guard let self, !Task.isCancelled else { return }
      self.settleTask = nil
      if self.refreshTask == nil && self.exitTask == nil && self.overlayCanvas.isCompleting {
        self.didFireThresholdHaptic = false
        self.overlayCanvas.resetToIdle()
      }
    }
  }
}

// MARK: - 120Hz Rainbow Spring Vector Canvas

@MainActor
private final class ModexPullRefreshCanvasView: UIView {
  enum Phase {
    case idle
    case pulling
    case converging
    case refreshing
    case completing
  }

  private struct RainbowSpringCoil {
    let emergeStart: CGFloat
    let emergeEnd: CGFloat
    let coilFrac: CGFloat
    let scale: CGFloat
    let lineWidth: CGFloat
    let pullStiffness: CGFloat
    let reboundDelay: CFTimeInterval
    let lightRGB: (CGFloat, CGFloat, CGFloat)
    let darkRGB: (CGFloat, CGFloat, CGFloat)
    let lightAlpha: CGFloat
    let darkAlpha: CGFloat
  }

  private final class DisplayLinkProxy: NSObject {
    weak var owner: ModexPullRefreshCanvasView?
    init(_ owner: ModexPullRefreshCanvasView) { self.owner = owner }
    @objc func onTick(_ link: CADisplayLink) {
      if let owner {
        MainActor.assumeIsolated { owner.tick(link) }
      } else {
        link.invalidate()
      }
    }
  }

  /// Soft upward headroom above `slotTop` for the 7 rainbow spring coils while dragging downward,
  /// keeping coils cleanly framed without restricting the floating exit canvas above.
  private static let pullCoilHeadroomAboveSlot: CGFloat = 30.0

  private var topBleed: CGFloat = 0

  private var phase: Phase = .idle
  private var slotHeight: CGFloat = 0
  private var signedSlotGap: CGFloat = 0
  private var settleReferenceGap: CGFloat = 62.0
  private var pullProgress: CGFloat = 0
  private var isDragging = false
  private var refreshingOverPull: CGFloat = 0
  private var convergeStartProgress: CGFloat = 1.0
  private var phaseStartTime: CFTimeInterval = 0
  private var exitDuration: CFTimeInterval = 0.66
  private var nowTime: CFTimeInterval = 0
  private var lastTickTime: CFTimeInterval = 0
  private nonisolated(unsafe) var displayLink: CADisplayLink?

  /// Captured live hover state at `.refreshing -> .completing` handoff for C1-continuous lift-off,
  /// paired with list-top anchoring so upward scrolls always carry the logo upward off-screen with the list.
  private var lastRenderedMainY: CGFloat = 0
  private var hasLastRenderedMainY: Bool = false
  private var lastRenderedScaleX: CGFloat = 1.0
  private var lastRenderedScaleY: CGFloat = 1.0
  private var exitStartOffsetFromSlotTop: CGFloat = 31.0
  private var exitStartSignedGap: CGFloat = 62.0
  private var exitMinSignedGap: CGFloat = 62.0
  private var exitAnchorAboveList: CGFloat = 30.0
  private var exitLiftDistance: CGFloat = 108.0
  private var exitStartScaleX: CGFloat = 1.0
  private var exitStartScaleY: CGFloat = 1.0

  /// Brief bloom-out beat ONLY for ultra-shallow rapid flicks where pull height barely opened before release.
  private var bloomExpandDuration: CFTimeInterval = 0
  private var bloomTargetSpan: CGFloat = 66.0

  /// Direct Y-axis target lifts + small bounded elastic micro-oscillators for zero-lag spring tracking,
  /// plus full free-flight lift/velocity used during `.converging` elastic rebound.
  private var directCoilLift: [CGFloat] = Array(repeating: 0, count: 7)
  private var coilOsc: [CGFloat] = Array(repeating: 0, count: 7)
  private var coilOscVel: [CGFloat] = Array(repeating: 0, count: 7)
  private var coilLift: [CGFloat] = Array(repeating: 0, count: 7)
  private var coilVel: [CGFloat] = Array(repeating: 0, count: 7)
  private var coilActive: [Bool] = Array(repeating: false, count: 7)
  private var mainReleaseOffsetAboveList: CGFloat = 24.5

  private let reboundDuration: CFTimeInterval = 0.54
  private static let unitLogoPath: CGPath = ModexLogoVector.makeUnitCompoundPath()
  private static let logoAspectRatio: CGFloat = ModexLogoVector.aspectRatio
  private static let baseLogoHeight: CGFloat = 29.0

  /// 7 whisper-light translucent rainbow wireframe coils stacked upward from the main Modex cloud
  /// (Coral Red closest -> Warm Orange -> Solar Gold -> Emerald Green -> Teal Cyan -> Sky Blue ->
  /// Indigo-Violet topmost; strictly zero magenta).
  private static let rainbowCoils: [RainbowSpringCoil] = [
    // 1 (closest): Coral Red (#E6484F / #FF636B)
    RainbowSpringCoil(
      emergeStart: 0.06, emergeEnd: 0.30, coilFrac: 0.15, scale: 0.97, lineWidth: 0.92,
      pullStiffness: 380, reboundDelay: 0.072,
      lightRGB: (0.902, 0.282, 0.310), darkRGB: (1.000, 0.388, 0.420),
      lightAlpha: 0.40, darkAlpha: 0.44
    ),
    // 2: Warm Orange (#EA7622 / #FF9642)
    RainbowSpringCoil(
      emergeStart: 0.12, emergeEnd: 0.40, coilFrac: 0.29, scale: 0.93, lineWidth: 0.86,
      pullStiffness: 350, reboundDelay: 0.060,
      lightRGB: (0.918, 0.463, 0.133), darkRGB: (1.000, 0.588, 0.259),
      lightAlpha: 0.34, darkAlpha: 0.38
    ),
    // 3: Solar Gold Yellow (#D69B06 / #FBD34D)
    RainbowSpringCoil(
      emergeStart: 0.18, emergeEnd: 0.50, coilFrac: 0.43, scale: 0.89, lineWidth: 0.81,
      pullStiffness: 320, reboundDelay: 0.048,
      lightRGB: (0.839, 0.608, 0.024), darkRGB: (0.984, 0.827, 0.302),
      lightAlpha: 0.29, darkAlpha: 0.33
    ),
    // 4: Emerald Green (#12A86C / #2AE096)
    RainbowSpringCoil(
      emergeStart: 0.24, emergeEnd: 0.60, coilFrac: 0.57, scale: 0.85, lineWidth: 0.76,
      pullStiffness: 292, reboundDelay: 0.036,
      lightRGB: (0.071, 0.659, 0.424), darkRGB: (0.165, 0.878, 0.588),
      lightAlpha: 0.24, darkAlpha: 0.28
    ),
    // 5: Teal Cyan (#089EB8 / #24D4EE)
    RainbowSpringCoil(
      emergeStart: 0.30, emergeEnd: 0.70, coilFrac: 0.71, scale: 0.81, lineWidth: 0.70,
      pullStiffness: 266, reboundDelay: 0.024,
      lightRGB: (0.031, 0.620, 0.722), darkRGB: (0.141, 0.831, 0.933),
      lightAlpha: 0.20, darkAlpha: 0.23
    ),
    // 6: Sky Blue (#257BE8 / #4CA3FF)
    RainbowSpringCoil(
      emergeStart: 0.36, emergeEnd: 0.80, coilFrac: 0.85, scale: 0.77, lineWidth: 0.65,
      pullStiffness: 242, reboundDelay: 0.012,
      lightRGB: (0.145, 0.482, 0.910), darkRGB: (0.298, 0.639, 1.000),
      lightAlpha: 0.16, darkAlpha: 0.19
    ),
    // 7 (topmost): Indigo-Violet (#5B5CE6 / #8183FA; cool indigo, zero magenta; recoils first)
    RainbowSpringCoil(
      emergeStart: 0.42, emergeEnd: 0.90, coilFrac: 1.00, scale: 0.73, lineWidth: 0.60,
      pullStiffness: 220, reboundDelay: 0.000,
      lightRGB: (0.357, 0.361, 0.902), darkRGB: (0.506, 0.514, 0.980),
      lightAlpha: 0.12, darkAlpha: 0.15
    ),
  ]

  var isIdle: Bool {
    phase == .idle
  }

  var isCompleting: Bool {
    phase == .completing
  }

  var isActiveCycle: Bool {
    switch phase {
    case .converging, .refreshing:
      return true
    case .completing:
      return (CACurrentMediaTime() - phaseStartTime) < exitDuration + 0.02
    case .idle, .pulling:
      return false
    }
  }

  func resetIfExitExpired() {
    if phase == .completing && (CACurrentMediaTime() - phaseStartTime) >= exitDuration + 0.02 {
      resetToIdle()
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    isOpaque = false
    contentMode = .redraw
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  deinit {
    displayLink?.invalidate()
  }

  func updateTopBleed(_ bleed: CGFloat) {
    let clamped = max(0, bleed)
    if abs(topBleed - clamped) > 0.25 {
      topBleed = clamped
      if phase != .idle {
        setNeedsDisplay()
      }
    }
  }

  func updatePulling(signedSlotGap: CGFloat, progress: CGFloat, isDragging: Bool) {
    let wasIdle = (phase == .idle)
    phase = .pulling
    self.signedSlotGap = signedSlotGap
    self.slotHeight = max(0, signedSlotGap)
    self.pullProgress = min(2.6, max(0, progress))
    self.isDragging = isDragging
    self.refreshingOverPull = 0
    isHidden = false

    let liveSlotH = max(max(0, bounds.height - topBleed), self.slotHeight)
    syncDirectPullTargets(slotH: liveSlotH, progress: self.pullProgress, resetOsc: wasIdle)
    if wasIdle {
      lastTickTime = CACurrentMediaTime()
    }
    if UIAccessibility.isReduceMotionEnabled {
      stopDisplayLink()
      setNeedsDisplay()
    } else {
      startDisplayLink()
      setNeedsDisplay()
    }
  }

  func updateActiveScroll(signedSlotGap: CGFloat, overPull: CGFloat, isDragging: Bool) {
    self.signedSlotGap = signedSlotGap
    self.slotHeight = max(0, signedSlotGap)
    self.isDragging = isDragging
    if phase == .refreshing {
      if !isDragging && overPull <= 1.5 && signedSlotGap >= 50.0 {
        settleReferenceGap = Self.clamp(signedSlotGap, 56.0, 76.0)
      }
      let clampedOver = max(0, overPull)
      let wasOverPulling = refreshingOverPull > 1.5
      refreshingOverPull = clampedOver
      if clampedOver > 1.5 || wasOverPulling {
        syncOverPullTargets(
          slotH: max(max(0, bounds.height - topBleed), self.slotHeight), overPull: clampedOver)
      }
    } else if phase == .completing {
      // Track the furthest upward scroll observed during exit so a dismissed logo never drops back down.
      exitMinSignedGap = min(exitMinSignedGap, signedSlotGap)
    }
    if phase != .idle {
      setNeedsDisplay()
    }
  }

  /// Starts the release choreography directly from the live stretched rainbow spring.
  /// Only if the user executed an ultra-shallow rapid flick before the Y gap opened enough (`< 40pt`),
  /// inserts a short bloom-out beat so all 7 coils still fan cleanly before elastic rebound.
  @discardableResult
  func beginElasticRebound(fromPullProgress progress: CGFloat, currentSignedSlotGap: CGFloat)
    -> CFTimeInterval
  {
    let now = CACurrentMediaTime()
    convergeStartProgress = min(2.4, max(0.85, progress))
    signedSlotGap = currentSignedSlotGap
    let initialSlotH = max(currentSignedSlotGap, 64)
    slotHeight = max(0, currentSignedSlotGap)
    settleReferenceGap = Self.clamp(currentSignedSlotGap, 58.0, 72.0)

    let pullMainY = computePullMainCenterY(slotH: initialSlotH, progress: convergeStartProgress)
    let listTopAtRelease = topBleed + initialSlotH
    let minOffsetAboveList = 10.0 + Self.baseLogoHeight * 0.5
    mainReleaseOffsetAboveList = max(minOffsetAboveList, listTopAtRelease - pullMainY)

    // Ensure `coilLift` reflects at least the direct Y-axis span at release (never starts empty).
    let span = computePullSpringSpan(slotH: initialSlotH, mainCenterY: pullMainY)
    for (i, spec) in Self.rainbowCoils.enumerated() {
      let direct = span * spec.coilFrac
      if !coilActive[i] || coilLift[i] < direct * 0.78 {
        coilLift[i] = direct
        coilVel[i] = 0
      } else {
        coilVel[i] = coilOscVel[i] * 0.35
      }
      coilActive[i] = coilLift[i] > 0.5
    }

    let currentTopLift = coilLift.last ?? 0
    let minFullBloomLift: CGFloat = 44.0
    let deficit = Self.clamp((minFullBloomLift - currentTopLift) / minFullBloomLift, 0, 1)

    if !UIAccessibility.isReduceMotionEnabled && deficit > 0.18 {
      bloomExpandDuration = 0.16 + CFTimeInterval(deficit) * 0.08
      let lowMainY =
        topBleed + max(Self.baseLogoHeight * 0.5 + 4.0, initialSlotH - 10.0 - Self.baseLogoHeight * 0.5)
      let coilCeilingY = max(Self.baseLogoHeight * 0.5, topBleed - Self.pullCoilHeadroomAboveSlot)
      bloomTargetSpan = min(max(50.0, lowMainY - coilCeilingY), 72.0)
      for (i, spec) in Self.rainbowCoils.enumerated() {
        coilActive[i] = true
        let desired = bloomTargetSpan * spec.coilFrac
        let gap = max(0, desired - coilLift[i])
        coilVel[i] = max(coilVel[i], gap * 7.8)
      }
    } else {
      bloomExpandDuration = 0
    }

    phaseStartTime = now
    nowTime = now
    lastTickTime = now
    phase = UIAccessibility.isReduceMotionEnabled ? .refreshing : .converging
    isHidden = false
    startDisplayLink()
    setNeedsDisplay()
    return bloomExpandDuration
  }

  func beginLiftOffExit(duration: CFTimeInterval) {
    let now = CACurrentMediaTime()
    exitDuration = max(0.32, duration)
    let currentListTopY = topBleed + signedSlotGap
    let defaultAnchor = ModexPullRefreshGeometry.refreshAnchorAboveList(
      settleReferenceGap: settleReferenceGap)
    let fallbackY = currentListTopY - defaultAnchor
    exitStartSignedGap = signedSlotGap
    exitMinSignedGap = signedSlotGap
    let startLocalY =
      hasLastRenderedMainY ? min(lastRenderedMainY, currentListTopY - 14.0) : fallbackY
    exitStartOffsetFromSlotTop = startLocalY - topBleed
    exitAnchorAboveList = max(18.0, currentListTopY - startLocalY)
    exitStartScaleX = lastRenderedScaleX
    exitStartScaleY = lastRenderedScaleY
    // Continuous weightless vertical float path drifting freely upward while uniformly dissolving.
    exitLiftDistance = ModexPullRefreshGeometry.resolveExitLiftDistance(signedSlotGap: signedSlotGap)

    refreshingOverPull = 0
    for i in 0..<Self.rainbowCoils.count {
      directCoilLift[i] = 0
      coilOsc[i] = 0
      coilOscVel[i] = 0
      coilLift[i] = 0
      coilVel[i] = 0
      coilActive[i] = false
    }

    phaseStartTime = now
    nowTime = now
    lastTickTime = now
    phase = .completing
    isHidden = signedSlotGap <= -(topBleed + 24.0)
    startDisplayLink()
    setNeedsDisplay()
  }

  func resetToIdle() {
    stopDisplayLink()
    phase = .idle
    slotHeight = 0
    signedSlotGap = 0
    settleReferenceGap = 62.0
    pullProgress = 0
    isDragging = false
    refreshingOverPull = 0
    bloomExpandDuration = 0
    lastRenderedMainY = 0
    hasLastRenderedMainY = false
    lastRenderedScaleX = 1.0
    lastRenderedScaleY = 1.0
    exitStartOffsetFromSlotTop = 31.0
    exitStartSignedGap = 62.0
    exitMinSignedGap = 62.0
    exitAnchorAboveList = 30.0
    for i in 0..<Self.rainbowCoils.count {
      directCoilLift[i] = 0
      coilOsc[i] = 0
      coilOscVel[i] = 0
      coilLift[i] = 0
      coilVel[i] = 0
      coilActive[i] = false
    }
    isHidden = true
  }

  private func startDisplayLink() {
    guard displayLink == nil else { return }
    lastTickTime = CACurrentMediaTime()
    let link = CADisplayLink(
      target: DisplayLinkProxy(self), selector: #selector(DisplayLinkProxy.onTick(_:)))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    link.add(to: .main, forMode: .common)
    displayLink = link
  }

  private func stopDisplayLink() {
    displayLink?.invalidate()
    displayLink = nil
  }

  private func tick(_ link: CADisplayLink) {
    let now = CACurrentMediaTime()
    let rawDt = lastTickTime > 0 ? (now - lastTickTime) : (1.0 / 60.0)
    let dt = min(max(rawDt, 1.0 / 240.0), 1.0 / 30.0)
    lastTickTime = now
    nowTime = now

    switch phase {
    case .idle:
      stopDisplayLink()
      return

    case .pulling:
      let settled = stepPullSpringOscillators(dt: CGFloat(dt))
      if settled && !isDragging {
        stopDisplayLink()
      }

    case .converging:
      let elapsed = now - phaseStartTime
      stepConvergeSprings(dt: CGFloat(dt), elapsed: elapsed)
      if elapsed >= bloomExpandDuration + reboundDuration {
        phase = .refreshing
        phaseStartTime = now
        bloomExpandDuration = 0
        refreshingOverPull = 0
        for i in 0..<Self.rainbowCoils.count {
          directCoilLift[i] = 0
          coilOsc[i] = 0
          coilOscVel[i] = 0
          coilLift[i] = 0
          coilVel[i] = 0
          coilActive[i] = false
        }
      }

    case .refreshing:
      if refreshingOverPull > 0.5 || coilActive.contains(true) {
        _ = stepPullSpringOscillators(dt: CGFloat(dt))
      }

    case .completing:
      if (now - phaseStartTime) >= exitDuration + 0.02 {
        resetToIdle()
        return
      }
    }

    setNeedsDisplay()
  }

  // MARK: - Direct Y-Axis Mapping & Damped Spring Integrators

  private func computePullMainCenterY(slotH: CGFloat, progress: CGFloat) -> CGFloat {
    let reveal = Self.smoothstep(0.05, 0.28, progress)
    let mainScale = Self.lerp(0.84, 1.0, reveal)
    let logoH = Self.baseLogoHeight * mainScale
    // Stay anchored cleanly above the Modex large title so rebound glides upward without bottom clipping.
    let bottomMargin = min(12.0, max(6.0, slotH * 0.16))
    return topBleed + slotH - bottomMargin - logoH * 0.5
  }

  private func computePullSpringSpan(slotH: CGFloat, mainCenterY: CGFloat) -> CGFloat {
    let effectiveY = max(0, slotH - 12.0)
    let coilCeilingY = max(Self.baseLogoHeight * 0.5, topBleed - Self.pullCoilHeadroomAboveSlot)
    let headroom = max(0, mainCenterY - coilCeilingY)
    let onset = Self.smoothstep(0.0, 12.0, effectiveY)
    let rawSpan = min(headroom * 0.92, effectiveY * 0.98) * onset
    if rawSpan <= 116.0 {
      return rawSpan
    }
    return 116.0 + (1.0 - exp(-(rawSpan - 116.0) / 52.0)) * 48.0
  }

  private func syncDirectPullTargets(slotH: CGFloat, progress: CGFloat, resetOsc: Bool) {
    let mainY = computePullMainCenterY(slotH: slotH, progress: progress)
    let targetSpan = computePullSpringSpan(slotH: slotH, mainCenterY: mainY)

    for (i, spec) in Self.rainbowCoils.enumerated() {
      let target = targetSpan * spec.coilFrac
      if resetOsc {
        directCoilLift[i] = target
        coilOsc[i] = 0
        coilOscVel[i] = 0
      } else {
        let delta = target - directCoilLift[i]
        directCoilLift[i] = target
        let rawOsc = coilOsc[i] - delta * (0.14 + spec.coilFrac * 0.10)
        let negBound = min(7.0, target * 0.16)
        let posBound = min(9.5, target * 0.22)
        coilOsc[i] = Self.clamp(rawOsc, -negBound, posBound)
      }
      coilLift[i] = max(0, directCoilLift[i] + coilOsc[i])
      coilActive[i] = target > 0.5 || coilLift[i] > 0.5
    }
  }

  private func syncOverPullTargets(slotH: CGFloat, overPull: CGFloat) {
    _ = slotH
    let effectiveOver = max(0, overPull - 3.0)
    let onset = Self.smoothstep(0.0, 12.0, effectiveOver)
    let rawSpan = effectiveOver * 0.94 * onset
    let targetSpan: CGFloat = rawSpan <= 104.0
      ? rawSpan
      : 104.0 + (1.0 - exp(-(rawSpan - 104.0) / 48.0)) * 42.0

    for (i, spec) in Self.rainbowCoils.enumerated() {
      let target = targetSpan * spec.coilFrac
      let delta = target - directCoilLift[i]
      directCoilLift[i] = target
      let rawOsc = coilOsc[i] - delta * (0.14 + spec.coilFrac * 0.10)
      let negBound = min(7.0, max(2.0, target * 0.16))
      let posBound = min(9.5, max(2.0, target * 0.22))
      coilOsc[i] = Self.clamp(rawOsc, -negBound, posBound)
      coilLift[i] = max(0, directCoilLift[i] + coilOsc[i])
      coilActive[i] = target > 0.5 || coilLift[i] > 0.5
    }
  }

  private func stepPullSpringOscillators(dt: CGFloat) -> Bool {
    let substeps = dt > (1.0 / 90.0) ? 2 : 1
    let subDt = dt / CGFloat(substeps)
    let zeta: CGFloat = 0.46

    var allSettled = true
    for (i, spec) in Self.rainbowCoils.enumerated() {
      let target = directCoilLift[i]
      let stiffness = spec.pullStiffness * 2.35
      let damping = 2.0 * zeta * sqrt(stiffness)
      var o = coilOsc[i]
      var v = coilOscVel[i]
      for _ in 0..<substeps {
        let a = -stiffness * o - damping * v
        v += a * subDt
        o += v * subDt
      }
      let negBound = min(7.5, max(0, target * 0.18))
      let posBound = min(10.0, max(0, target * 0.24))
      o = Self.clamp(o, -negBound, posBound)
      coilOsc[i] = o
      coilOscVel[i] = v
      coilLift[i] = max(0, target + o)
      if target <= 0.4 && abs(o) < 0.15 && abs(v) < 0.8 {
        coilOsc[i] = 0
        coilOscVel[i] = 0
        coilLift[i] = 0
        coilActive[i] = false
      } else {
        coilActive[i] = true
      }

      if abs(o) > 0.08 || abs(v) > 0.6 {
        allSettled = false
      }
    }
    return allSettled
  }

  private func stepConvergeSprings(dt: CGFloat, elapsed: CFTimeInterval) {
    let substeps = dt > (1.0 / 90.0) ? 2 : 1
    let subDt = dt / CGFloat(substeps)

    if elapsed < bloomExpandDuration {
      let stiffness: CGFloat = 440.0
      let zeta: CGFloat = 0.66
      let damping = 2.0 * zeta * sqrt(stiffness)
      for (i, spec) in Self.rainbowCoils.enumerated() {
        guard coilActive[i] else { continue }
        let target = bloomTargetSpan * spec.coilFrac
        var x = coilLift[i]
        var v = coilVel[i]
        for _ in 0..<substeps {
          let a = stiffness * (target - x) - damping * v
          v += a * subDt
          x += v * subDt
        }
        coilLift[i] = x
        coilVel[i] = v
      }
      return
    }

    let reboundElapsed = elapsed - bloomExpandDuration
    let stiffness: CGFloat = 350.0
    let zeta: CGFloat = 0.42
    let damping = 2.0 * zeta * sqrt(stiffness)

    for (i, spec) in Self.rainbowCoils.enumerated() {
      guard coilActive[i], reboundElapsed >= spec.reboundDelay else { continue }
      var x = coilLift[i]
      var v = coilVel[i]
      for _ in 0..<substeps {
        let a = -stiffness * x - damping * v
        v += a * subDt
        x += v * subDt
      }
      coilLift[i] = x
      coilVel[i] = v
    }
  }

  // MARK: - CoreGraphics Drawing (Zero White Background + True EvenOdd Hollow M)

  override func draw(_ rect: CGRect) {
    guard phase != .idle, bounds.width > 10, bounds.height > 4 else { return }
    guard let ctx = UIGraphicsGetCurrentContext() else { return }

    let isDark = traitCollection.userInterfaceStyle == .dark
    let reduceMotion = UIAccessibility.isReduceMotionEnabled

    let width = bounds.width
    let totalH = bounds.height
    let visibleSlotH = max(0, totalH - topBleed)
    let centerX = width * 0.5

    let baseH = Self.baseLogoHeight
    let baseW = baseH * Self.logoAspectRatio
    let listTopLocalY = topBleed + signedSlotGap
    let refreshAnchorAboveList = ModexPullRefreshGeometry.refreshAnchorAboveList(
      settleReferenceGap: settleReferenceGap)

    let pullCollapseAlpha: CGFloat = Self.smoothstep(4.0, 26.0, visibleSlotH)
    let pullCollapseFrost: CGFloat = 1.0 - Self.smoothstep(10.0, 42.0, visibleSlotH)
    let scrollFade = ModexPullRefreshGeometry.upwardScrollOpacity(
      signedSlotGap: signedSlotGap, topBleed: topBleed)

    if reduceMotion {
      drawReduceMotion(
        ctx: ctx,
        centerX: centerX,
        listTopLocalY: listTopLocalY,
        refreshAnchorAboveList: refreshAnchorAboveList,
        scrollFade: scrollFade,
        baseW: baseW,
        baseH: baseH
      )
      return
    }

    switch phase {
    case .idle:
      return

    case .pulling:
      guard pullCollapseAlpha > 0.01 && scrollFade > 0.01 else { return }
      let p = pullProgress
      let reveal = Self.smoothstep(0.05, 0.28, p)
      let mainScale = Self.lerp(0.84, 1.0, reveal)
      let mainCenterY =
        computePullMainCenterY(slotH: visibleSlotH, progress: p) + min(0, signedSlotGap)
      guard mainCenterY + baseH * 0.70 > 0 else { return }
      let mainAlpha = Self.smoothstep(0.05, 0.22, p) * pullCollapseAlpha * scrollFade
      let liveSpan = computePullSpringSpan(slotH: visibleSlotH, mainCenterY: mainCenterY)

      let armedBoost: CGFloat = p >= 1.0 ? 1.06 : 1.0
      for i in stride(from: Self.rainbowCoils.count - 1, through: 0, by: -1) {
        let spec = Self.rainbowCoils[i]
        let direct = liveSpan * spec.coilFrac
        let lift = max(0, direct + coilOsc[i])
        guard lift > 0.8 else { continue }
        let py = mainCenterY - lift
        guard py + baseH * 0.60 > 0 && py < totalH - 2.0 else { continue }

        let revealK = Self.smoothstep(1.5, 10.0 + spec.coilFrac * 18.0, lift)
        guard revealK > 0.01 else { continue }

        let stretchRatio = Self.clamp((lift - spec.coilFrac * 42.0) / 95.0, 0, 1)
        let scaleK = Self.clamp(lift / max(12.0, spec.coilFrac * 56.0), 0, 1)
        let s = Self.lerp(0.98, spec.scale, Self.easeOutCubic(scaleK))
        let sx = s * (1.0 - stretchRatio * 0.045)
        let sy = s * (1.0 + stretchRatio * 0.055)
        let rgb = isDark ? spec.darkRGB : spec.lightRGB
        let maxA = (isDark ? spec.darkAlpha : spec.lightAlpha) * armedBoost
        let alpha = min(0.56, revealK * maxA) * pullCollapseAlpha * scrollFade

        drawColoredOutline(
          ctx: ctx,
          center: CGPoint(x: centerX, y: py),
          width: baseW * sx,
          height: baseH * sy,
          rgb: rgb,
          alpha: alpha,
          lineWidth: spec.lineWidth
        )
      }

      if mainAlpha > 0.01 {
        lastRenderedMainY = mainCenterY
        hasLastRenderedMainY = true
        lastRenderedScaleX = mainScale
        lastRenderedScaleY = mainScale
        drawBrandModexLogo(
          ctx: ctx,
          center: CGPoint(x: centerX, y: mainCenterY),
          width: baseW * mainScale,
          height: baseH * mainScale,
          alpha: mainAlpha,
          frostBlur: pullCollapseFrost * 0.35
        )
      }

    case .converging:
      let elapsed = max(0, nowTime - phaseStartTime)
      let isBlooming = elapsed < bloomExpandDuration
      let reboundElapsed = max(0, elapsed - bloomExpandDuration)
      let t = Self.clamp(CGFloat(reboundElapsed / reboundDuration), 0, 1)

      let lowOffsetAboveList = 10.0 + baseH * 0.5
      let settleOffsetAboveList = ModexPullRefreshGeometry.resolveRefreshAnchorAboveList(
        signedSlotGap: signedSlotGap,
        settleReferenceGap: settleReferenceGap
      )
      let startOffsetAboveList = max(lowOffsetAboveList, mainReleaseOffsetAboveList)

      let lowMainY = listTopLocalY - lowOffsetAboveList
      let settleMainY = listTopLocalY - settleOffsetAboveList
      let startMainY = listTopLocalY - startOffsetAboveList
      let baseMainY: CGFloat
      if isBlooming {
        let bu = Self.clamp(CGFloat(elapsed / max(bloomExpandDuration, 0.01)), 0, 1)
        baseMainY = Self.lerp(startMainY, lowMainY, Self.easeOutCubic(bu))
      } else {
        let reboundStartY = bloomExpandDuration > 0 ? lowMainY : startMainY
        baseMainY = Self.lerp(
          reboundStartY, settleMainY, Self.easeOutCubic(Self.clamp(t / 0.55, 0, 1)))
      }

      let impactT = isBlooming ? 0 : Self.clamp((t - 0.18) / 0.68, 0, 1)
      let bounceWave = sin(impactT * 2.5 * .pi) * exp(-impactT * 3.2)
      let mainScaleX = 1.0 + bounceWave * 0.115
      let mainScaleY = 1.0 - bounceWave * 0.095
      let mainCenterY = baseMainY + bounceWave * 4.0

      lastRenderedMainY = mainCenterY
      hasLastRenderedMainY = true
      lastRenderedScaleX = mainScaleX
      lastRenderedScaleY = mainScaleY

      guard mainCenterY + baseH * 0.85 > 0 else { return }
      let visibility = scrollFade
      guard visibility > 0.01 else { return }

      let bloomVisibility = isBlooming
        ? Self.smoothstep(0.0, 0.35, CGFloat(elapsed / max(bloomExpandDuration, 0.01)))
        : 1.0
      for i in stride(from: Self.rainbowCoils.count - 1, through: 0, by: -1) {
        let spec = Self.rainbowCoils[i]
        guard coilActive[i] else { continue }
        let localRebound = max(0, reboundElapsed - spec.reboundDelay)
        let localT = Self.clamp(CGFloat(localRebound / (reboundDuration - spec.reboundDelay)), 0, 1)
        guard isBlooming || localT < 0.96 else { continue }

        let lift = coilLift[i]
        let py = mainCenterY - lift
        guard py + baseH * 0.60 > 0 && py < totalH - 1.0 else { continue }
        let proximity = Self.clamp(abs(lift) / max(18.0, spec.coilFrac * 70.0), 0, 1)
        let s = Self.lerp(1.0, spec.scale, proximity)
        let bloomStretch = isBlooming ? Self.clamp(lift / 90.0, 0, 1) : 0
        let sx = s * (1.0 - bloomStretch * 0.04)
        let sy = s * (1.0 + bloomStretch * 0.05)
        let rgb = isDark ? spec.darkRGB : spec.lightRGB
        let maxA = isDark ? spec.darkAlpha : spec.lightAlpha
        let alpha: CGFloat
        if isBlooming {
          alpha = min(
            0.56, maxA * 1.06 * max(bloomVisibility, Self.clamp(lift / 16.0, 0, 1)))
        } else {
          let boost = 1.0 + sin(Self.clamp(localT / 0.55, 0, 1) * .pi) * 0.16
          let fade = 1.0 - Self.smoothstep(0.52, 0.94, localT)
          alpha = min(0.56, maxA * boost * fade)
        }
        guard alpha > 0.01 else { continue }

        drawColoredOutline(
          ctx: ctx,
          center: CGPoint(x: centerX, y: py),
          width: baseW * sx,
          height: baseH * sy,
          rgb: rgb,
          alpha: alpha * visibility,
          lineWidth: spec.lineWidth
        )
      }

      // Crisp single Modex blue-gradient confirmation ring blooming on spring slam-home.
      let ringU = isBlooming ? 0 : Self.clamp((t - 0.26) / 0.56, 0, 1)
      if ringU > 0.01 && ringU < 0.99 {
        let grow = Self.easeOutCubic(ringU)
        let fade = sin(ringU * .pi) * (1.0 - ringU * 0.30)
        drawBrandGradientOutline(
          ctx: ctx,
          center: CGPoint(x: centerX, y: mainCenterY),
          width: baseW * (1.03 + grow * 0.46),
          height: baseH * (1.03 + grow * 0.44),
          alpha: fade * (isDark ? 0.64 : 0.58) * visibility,
          lineWidth: 1.45
        )
      }

      let mergeSheen: CGFloat? =
        (!isBlooming && t > 0.28 && t < 0.72) ? Self.clamp((t - 0.28) / 0.44, 0, 1) : nil
      drawBrandModexLogo(
        ctx: ctx,
        center: CGPoint(x: centerX, y: mainCenterY),
        width: baseW * mainScaleX,
        height: baseH * mainScaleY,
        alpha: visibility,
        shimmerProgress: mergeSheen
      )

    case .refreshing:
      let hoverAge = max(0, nowTime - phaseStartTime)
      let hoverAnchor = ModexPullRefreshGeometry.resolveRefreshAnchorAboveList(
        signedSlotGap: signedSlotGap,
        settleReferenceGap: settleReferenceGap
      )
      let hoverBaseY = listTopLocalY - hoverAnchor
      let pullMainY = computePullMainCenterY(slotH: visibleSlotH, progress: 1.0)
      let overBlend = Self.smoothstep(2.0, 28.0, refreshingOverPull)
      let baseCenterY = Self.lerp(hoverBaseY, pullMainY, overBlend)

      let idleBobDamping = Self.smoothstep(
        settleReferenceGap - 22.0, settleReferenceGap - 4.0, signedSlotGap)
      let floatWave = sin(CGFloat(hoverAge) * 3.6) * (1.0 - overBlend * 0.85) * idleBobDamping
      let breathWave =
        sin(CGFloat(hoverAge) * 3.6 - 0.75) * (1.0 - overBlend * 0.6) * idleBobDamping
      let sx = 1.0 + breathWave * 0.026
      let sy = 1.0 + breathWave * 0.028
      let logoCenterY = baseCenterY + floatWave * 2.4

      lastRenderedMainY = logoCenterY
      hasLastRenderedMainY = true
      lastRenderedScaleX = sx
      lastRenderedScaleY = sy

      guard logoCenterY + baseH * 0.85 > 0 else { return }
      let visibility = scrollFade
      guard visibility > 0.01 else { return }

      // If user pulls further down while already refreshing, immediately fan the rainbow spring coils.
      for i in stride(from: Self.rainbowCoils.count - 1, through: 0, by: -1) {
        let spec = Self.rainbowCoils[i]
        let lift = coilLift[i]
        guard lift > 0.8 else { continue }
        let py = logoCenterY - lift
        guard py + baseH * 0.60 > 0 && py < totalH - 2.0 else { continue }
        let revealK = Self.smoothstep(1.5, 10.0 + spec.coilFrac * 18.0, lift)
        guard revealK > 0.01 else { continue }
        let stretchRatio = Self.clamp((lift - spec.coilFrac * 42.0) / 95.0, 0, 1)
        let scaleK = Self.clamp(lift / max(12.0, spec.coilFrac * 56.0), 0, 1)
        let s = Self.lerp(0.98, spec.scale, Self.easeOutCubic(scaleK))
        let rgb = isDark ? spec.darkRGB : spec.lightRGB
        let maxA = isDark ? spec.darkAlpha : spec.lightAlpha
        drawColoredOutline(
          ctx: ctx,
          center: CGPoint(x: centerX, y: py),
          width: baseW * s * (1.0 - stretchRatio * 0.045),
          height: baseH * s * (1.0 + stretchRatio * 0.055),
          rgb: rgb,
          alpha: min(0.56, revealK * maxA) * visibility,
          lineWidth: spec.lineWidth
        )
      }

      let cycle = CGFloat(hoverAge.truncatingRemainder(dividingBy: 1.35)) / 1.35
      if cycle < 0.72 && overBlend < 0.35 && idleBobDamping > 0.15 {
        let eu = cycle / 0.72
        let grow = Self.easeOutCubic(eu)
        let fade = sin(eu * .pi) * (1.0 - eu * 0.42) * (1.0 - overBlend / 0.35) * idleBobDamping
        drawNeutralOutline(
          ctx: ctx,
          center: CGPoint(x: centerX, y: logoCenterY),
          width: baseW * (1.04 + grow * 0.38),
          height: baseH * (1.04 + grow * 0.36),
          alpha: fade * (isDark ? 0.26 : 0.22) * visibility,
          lineWidth: 1.15,
          isDark: isDark
        )
      }

      drawBrandModexLogo(
        ctx: ctx,
        center: CGPoint(x: centerX, y: logoCenterY),
        width: baseW * sx,
        height: baseH * sy,
        alpha: visibility
      )

    case .completing:
      // Stage 4: Weightless Upward Float & Uniform Dissolve.
      let elapsed = max(0, nowTime - phaseStartTime)
      let t = Self.clamp(CGFloat(elapsed / exitDuration), 0, 1)

      let lift = 0.30 * (t * t) + 0.70 * Self.smoothstep(0.0, 1.0, t)
      let naturalY = (topBleed + exitStartOffsetFromSlotTop) - lift * exitLiftDistance
      let anchoredListTopY = topBleed + min(exitMinSignedGap, signedSlotGap)
      let minClearanceAboveList = min(exitAnchorAboveList, Self.baseLogoHeight * 0.5 + 8.0)
      let maxYAnchoredToList = anchoredListTopY - minClearanceAboveList
      let logoCenterY = min(naturalY, maxYAnchoredToList)

      guard logoCenterY + baseH * 0.85 > 0 else { return }

      let launchBreath = sin(Self.clamp(t / 0.36, 0, 1) * .pi) * 0.032
      let sx = Self.lerp(exitStartScaleX, 0.86, lift) + launchBreath
      let sy = Self.lerp(exitStartScaleY, 0.88, lift) + launchBreath

      let shimmerU = Self.clamp(t / 0.42, 0, 1)
      let fadeU = Self.smoothstep(0.14, 0.96, t)
      let logoAlpha = pow(1.0 - fadeU, 1.35) * scrollFade
      let frostAmount = Self.smoothstep(0.32, 0.96, t) * 0.38

      let eu = Self.clamp((t - 0.04) / 0.56, 0, 1)
      if eu > 0 && eu < 1 && scrollFade > 0.01 {
        let grow = Self.easeOutCubic(eu)
        let fade = sin(eu * .pi) * (1.0 - eu * 0.38) * scrollFade
        drawNeutralOutline(
          ctx: ctx,
          center: CGPoint(x: centerX, y: logoCenterY),
          width: baseW * (1.04 + grow * 0.42),
          height: baseH * (1.04 + grow * 0.40),
          alpha: fade * (isDark ? 0.36 : 0.30),
          lineWidth: 1.25,
          isDark: isDark
        )
      }

      if logoAlpha > 0.008 {
        drawBrandModexLogo(
          ctx: ctx,
          center: CGPoint(x: centerX, y: logoCenterY),
          width: baseW * sx,
          height: baseH * sy,
          alpha: logoAlpha,
          shimmerProgress: shimmerU > 0.01 && shimmerU < 0.99 ? shimmerU : nil,
          frostBlur: frostAmount
        )
      }
    }
  }

  private func drawReduceMotion(
    ctx: CGContext,
    centerX: CGFloat,
    listTopLocalY: CGFloat,
    refreshAnchorAboveList: CGFloat,
    scrollFade: CGFloat,
    baseW: CGFloat,
    baseH: CGFloat
  ) {
    let logoCenterY: CGFloat
    let alpha: CGFloat
    switch phase {
    case .idle:
      return
    case .pulling:
      logoCenterY = listTopLocalY - min(refreshAnchorAboveList, max(12.0, slotHeight * 0.50))
      alpha = Self.smoothstep(0.15, 0.85, pullProgress)
    case .converging, .refreshing:
      let anchor = ModexPullRefreshGeometry.resolveRefreshAnchorAboveList(
        signedSlotGap: signedSlotGap,
        settleReferenceGap: settleReferenceGap
      )
      logoCenterY = listTopLocalY - anchor
      let age = max(0, nowTime - phaseStartTime)
      alpha = 0.72 + 0.28 * sin(CGFloat(age) * 3.0)
    case .completing:
      let anchoredListTopY = topBleed + min(exitMinSignedGap, signedSlotGap)
      logoCenterY = anchoredListTopY - exitAnchorAboveList
      let u = Self.clamp(CGFloat((nowTime - phaseStartTime) / exitDuration), 0, 1)
      alpha = 1.0 - u
    }
    guard logoCenterY + baseH * 0.70 > 0 else { return }
    let finalAlpha = alpha * scrollFade
    guard finalAlpha > 0.01 else { return }
    drawBrandModexLogo(
      ctx: ctx,
      center: CGPoint(x: centerX, y: logoCenterY),
      width: baseW,
      height: baseH,
      alpha: finalAlpha
    )
  }

  // MARK: - Sub-Primitives

  private func drawColoredOutline(
    ctx: CGContext,
    center: CGPoint,
    width: CGFloat,
    height: CGFloat,
    rgb: (CGFloat, CGFloat, CGFloat),
    alpha: CGFloat,
    lineWidth: CGFloat
  ) {
    guard width > 2, height > 2, alpha > 0.008 else { return }
    ctx.saveGState()
    var transform = CGAffineTransform(
      translationX: center.x - width * 0.5, y: center.y - height * 0.5
    )
    .scaledBy(x: width, y: height)
    if let path = Self.unitLogoPath.copy(using: &transform) {
      ctx.setStrokeColor(UIColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: alpha).cgColor)
      ctx.setLineWidth(lineWidth)
      ctx.setLineJoin(.round)
      ctx.setLineCap(.round)
      ctx.addPath(path)
      ctx.strokePath()
    }
    ctx.restoreGState()
  }

  private func drawNeutralOutline(
    ctx: CGContext,
    center: CGPoint,
    width: CGFloat,
    height: CGFloat,
    alpha: CGFloat,
    lineWidth: CGFloat,
    isDark: Bool
  ) {
    let rgb: (CGFloat, CGFloat, CGFloat) = isDark ? (0.76, 0.84, 0.96) : (0.45, 0.50, 0.58)
    drawColoredOutline(
      ctx: ctx,
      center: center,
      width: width,
      height: height,
      rgb: rgb,
      alpha: alpha,
      lineWidth: lineWidth
    )
  }

  private func drawBrandGradientOutline(
    ctx: CGContext,
    center: CGPoint,
    width: CGFloat,
    height: CGFloat,
    alpha: CGFloat,
    lineWidth: CGFloat
  ) {
    guard width > 2, height > 2, alpha > 0.008 else { return }
    let drawRect = CGRect(
      x: center.x - width * 0.5,
      y: center.y - height * 0.5,
      width: width,
      height: height
    )
    var transform = CGAffineTransform(translationX: drawRect.minX, y: drawRect.minY)
      .scaledBy(x: width, y: height)
    guard let logoPath = Self.unitLogoPath.copy(using: &transform) else { return }
    let stroked = logoPath.copy(
      strokingWithWidth: lineWidth, lineCap: .round, lineJoin: .round, miterLimit: 2)
    let colorSpace = CGColorSpaceCreateDeviceRGB()

    ctx.saveGState()
    ctx.setAlpha(alpha)
    ctx.addPath(stroked)
    ctx.clip()
    // Strictly zero-magenta Modex blue gradient: #38BDF8 -> #60A5FA -> #4F6EF7 -> #3B5BFF -> #2546F0
    let colors: [CGColor] = [
      UIColor(red: 0.220, green: 0.741, blue: 0.973, alpha: 1.0).cgColor,  // #38BDF8
      UIColor(red: 0.376, green: 0.647, blue: 0.980, alpha: 1.0).cgColor,  // #60A5FA
      UIColor(red: 0.310, green: 0.431, blue: 0.969, alpha: 1.0).cgColor,  // #4F6EF7
      UIColor(red: 0.231, green: 0.357, blue: 1.000, alpha: 1.0).cgColor,  // #3B5BFF
      UIColor(red: 0.145, green: 0.275, blue: 0.941, alpha: 1.0).cgColor,  // #2546F0
    ]
    if let grad = CGGradient(
      colorsSpace: colorSpace, colors: colors as CFArray, locations: [0.0, 0.28, 0.55, 0.80, 1.0])
    {
      ctx.drawLinearGradient(
        grad,
        start: CGPoint(x: drawRect.minX, y: drawRect.minY),
        end: CGPoint(x: drawRect.maxX, y: drawRect.maxY),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
      )
    }
    ctx.restoreGState()
  }

  private func drawBrandModexLogo(
    ctx: CGContext,
    center: CGPoint,
    width: CGFloat,
    height: CGFloat,
    alpha: CGFloat,
    shimmerProgress: CGFloat? = nil,
    frostBlur: CGFloat = 0
  ) {
    guard width > 2, height > 2 else { return }
    let drawRect = CGRect(
      x: center.x - width * 0.5,
      y: center.y - height * 0.5,
      width: width,
      height: height
    )

    var transform = CGAffineTransform(translationX: drawRect.minX, y: drawRect.minY)
      .scaledBy(x: width, y: height)
    guard let logoPath = Self.unitLogoPath.copy(using: &transform) else { return }

    // Soft frosted-glass edge halo when dissolving upward or collapsing (uses evenOdd to keep M hollow).
    if frostBlur > 0.03 {
      let f = Self.clamp(frostBlur, 0, 1)
      ctx.saveGState()
      ctx.setAlpha(alpha * f * 0.42)
      ctx.setShadow(
        offset: .zero,
        blur: 5.0 + f * 9.0,
        color: UIColor(red: 0.310, green: 0.431, blue: 0.969, alpha: 0.55).cgColor
      )
      ctx.addPath(logoPath)
      ctx.setFillColor(UIColor(red: 0.376, green: 0.647, blue: 0.980, alpha: 0.18).cgColor)
      ctx.fillPath(using: .evenOdd)
      ctx.restoreGState()
    }

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    ctx.saveGState()
    ctx.setAlpha(alpha)
    ctx.addPath(logoPath)
    // True EvenOdd clip: draws glossy blue cloud ONLY outside the inner M cutout (100% hollow M, zero white card).
    ctx.clip(using: .evenOdd)

    // Layer 1: Diagonal glossy Modex royal-blue / cobalt gradient (all hues 212°-231°, strictly zero magenta)
    let cloudColors: [CGColor] = [
      UIColor(red: 0.376, green: 0.647, blue: 0.980, alpha: 1.0).cgColor,  // #60A5FA Sky Blue
      UIColor(red: 0.310, green: 0.431, blue: 0.969, alpha: 1.0).cgColor,  // #4F6EF7 Luminous Royal Blue
      UIColor(red: 0.231, green: 0.357, blue: 1.000, alpha: 1.0).cgColor,  // #3B5BFF Vibrant Modex Blue
      UIColor(red: 0.145, green: 0.275, blue: 0.941, alpha: 1.0).cgColor,  // #2546F0 Deep Cobalt
      UIColor(red: 0.114, green: 0.306, blue: 0.847, alpha: 1.0).cgColor,  // #1D4ED8 Rich Royal Blue
    ]
    if let gCloud = CGGradient(
      colorsSpace: colorSpace, colors: cloudColors as CFArray,
      locations: [0.0, 0.28, 0.55, 0.80, 1.0])
    {
      ctx.drawLinearGradient(
        gCloud,
        start: CGPoint(x: drawRect.minX + width * 0.14, y: drawRect.minY + height * 0.04),
        end: CGPoint(x: drawRect.minX + width * 0.88, y: drawRect.minY + height * 0.96),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
      )
    }

    // Layer 2: Subtle top-left cool sky-blue radial gloss highlight
    let glossColors: [CGColor] = [
      UIColor(red: 0.749, green: 0.859, blue: 0.996, alpha: 0.42).cgColor,  // #BFDBFE @ 42%
      UIColor(red: 0.376, green: 0.647, blue: 0.980, alpha: 0.14).cgColor,  // #60A5FA @ 14%
      UIColor(red: 0.376, green: 0.647, blue: 0.980, alpha: 0.00).cgColor,  // #60A5FA @ 0%
    ]
    if let gGloss = CGGradient(
      colorsSpace: colorSpace, colors: glossColors as CFArray, locations: [0.0, 0.45, 1.0])
    {
      let radialCenter = CGPoint(x: drawRect.minX + width * 0.34, y: drawRect.minY + height * 0.18)
      ctx.drawRadialGradient(
        gGloss,
        startCenter: radialCenter,
        startRadius: 0,
        endCenter: radialCenter,
        endRadius: width * 0.52,
        options: []
      )
    }

    // Optional diagonal specular sheen sweep (convergence confirmation & weightless lift-off)
    if let shU = shimmerProgress {
      let sweepX = Self.lerp(drawRect.minX - width * 0.45, drawRect.maxX + width * 0.45, shU)
      let bandW = width * 0.34
      let sheenAlpha = sin(shU * .pi) * 0.78
      let sColors: [CGColor] = [
        UIColor(white: 1.0, alpha: 0.0).cgColor,
        UIColor(white: 1.0, alpha: sheenAlpha).cgColor,
        UIColor(white: 1.0, alpha: 0.0).cgColor,
      ]
      if let sGrad = CGGradient(
        colorsSpace: colorSpace, colors: sColors as CFArray, locations: [0.0, 0.5, 1.0])
      {
        ctx.saveGState()
        ctx.setBlendMode(.screen)
        ctx.drawLinearGradient(
          sGrad,
          start: CGPoint(x: sweepX - bandW, y: drawRect.minY - height * 0.2),
          end: CGPoint(x: sweepX + bandW, y: drawRect.maxY + height * 0.2),
          options: []
        )
        ctx.restoreGState()
      }
    }

    ctx.restoreGState()
  }

  // MARK: - Easing Helpers

  private static func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
    min(hi, max(lo, v))
  }

  private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
    a + (b - a) * t
  }

  private static func smoothstep(_ edge0: CGFloat, _ edge1: CGFloat, _ x: CGFloat) -> CGFloat {
    let t = clamp((x - edge0) / (edge1 - edge0), 0, 1)
    return t * t * (3.0 - 2.0 * t)
  }

  private static func easeOutCubic(_ t: CGFloat) -> CGFloat {
    let u = 1.0 - t
    return 1.0 - u * u * u
  }
}

// MARK: - Exact Modex Blue Cloud + Hollow M Vector Path (1:1 parity with Android)

enum ModexLogoVector {
  static let aspectRatio: CGFloat = 1.00376

  static let cloudStart = CGPoint(x: 0.91938, y: 0.39220)
  static let cloudCubics: [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] = [
    (0.96357, 0.43896, 0.99659, 0.48839, 0.99970, 0.55515),
    (1.00000, 0.64144, 0.96662, 0.71533, 0.89932, 0.76815),
    (0.87342, 0.78847, 0.84250, 0.80066, 0.81152, 0.81041),
    (0.78111, 0.91442, 0.68967, 0.99467, 0.57926, 0.99971),
    (0.50328, 1.00000, 0.43787, 0.97625, 0.38459, 0.92228),
    (0.38377, 0.92241, 0.38303, 0.92157, 0.38220, 0.92154),
    (0.37763, 0.92139, 0.37173, 0.92439, 0.36722, 0.92539),
    (0.35901, 0.92721, 0.35021, 0.92866, 0.34186, 0.92968),
    (0.31727, 0.93267, 0.29194, 0.93048, 0.26770, 0.92573),
    (0.17193, 0.90697, 0.09193, 0.82196, 0.06887, 0.72841),
    (0.05802, 0.68438, 0.06234, 0.64432, 0.07144, 0.60069),
    (0.02952, 0.55202, 0.00156, 0.50578, 0.00005, 0.43923),
    (0.00000, 0.36134, 0.03968, 0.27955, 0.10323, 0.23455),
    (0.12973, 0.21578, 0.15855, 0.20395, 0.18827, 0.19275),
    (0.19675, 0.16472, 0.20718, 0.13716, 0.22406, 0.11292),
    (0.27113, 0.04528, 0.34660, 0.00362, 0.42860, 0.00018),
    (0.47529, 0.00000, 0.52650, 0.01230, 0.56568, 0.03820),
    (0.58383, 0.05020, 0.59910, 0.06496, 0.61462, 0.08002),
    (0.64628, 0.07480, 0.67881, 0.06778, 0.71139, 0.07287),
    (0.82378, 0.09042, 0.90487, 0.17348, 0.92583, 0.28488),
    (0.93268, 0.32127, 0.92469, 0.35653, 0.91938, 0.39220),
  ]

  static let hollowMStart = CGPoint(x: 0.25900, y: 0.33746)
  static let hollowMCubics: [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] = [
    (0.26786, 0.31918, 0.27742, 0.30291, 0.29049, 0.28736),
    (0.29835, 0.27801, 0.31104, 0.27011, 0.32252, 0.26625),
    (0.33110, 0.26336, 0.33872, 0.26212, 0.34770, 0.26167),
    (0.41851, 0.25811, 0.44685, 0.33441, 0.46873, 0.38835),
    (0.47488, 0.40351, 0.47997, 0.41923, 0.48848, 0.43327),
    (0.49146, 0.43819, 0.49504, 0.44402, 0.50088, 0.44586),
    (0.50877, 0.44834, 0.51537, 0.44002, 0.51860, 0.43388),
    (0.52786, 0.41622, 0.53489, 0.39795, 0.54210, 0.37933),
    (0.56344, 0.32420, 0.60218, 0.24631, 0.67485, 0.26338),
    (0.71459, 0.27271, 0.73593, 0.31543, 0.75020, 0.34975),
    (0.78307, 0.42879, 0.79240, 0.51493, 0.82331, 0.59473),
    (0.83231, 0.61795, 0.84462, 0.64018, 0.85967, 0.66003),
    (0.86734, 0.67014, 0.88292, 0.68296, 0.88086, 0.69733),
    (0.87634, 0.72877, 0.83882, 0.71579, 0.82161, 0.70488),
    (0.77926, 0.67802, 0.75456, 0.63037, 0.73110, 0.58757),
    (0.72240, 0.57170, 0.71268, 0.55643, 0.70260, 0.54139),
    (0.68683, 0.51785, 0.65506, 0.48780, 0.62708, 0.51217),
    (0.61982, 0.51849, 0.61428, 0.52602, 0.60934, 0.53421),
    (0.58658, 0.57195, 0.57917, 0.61700, 0.55740, 0.65522),
    (0.54756, 0.67249, 0.53263, 0.69420, 0.51142, 0.69786),
    (0.48345, 0.70268, 0.46318, 0.68133, 0.45020, 0.65929),
    (0.42780, 0.62127, 0.41934, 0.57684, 0.39736, 0.53870),
    (0.38781, 0.52214, 0.37687, 0.50559, 0.35648, 0.50270),
    (0.32685, 0.49848, 0.29647, 0.54441, 0.28473, 0.56674),
    (0.26533, 0.60366, 0.24462, 0.64196, 0.21730, 0.67361),
    (0.19971, 0.69398, 0.17647, 0.71276, 0.14917, 0.71724),
    (0.12859, 0.72062, 0.11700, 0.70203, 0.12507, 0.68405),
    (0.13094, 0.67098, 0.14301, 0.66060, 0.15125, 0.64894),
    (0.16660, 0.62722, 0.17793, 0.60238, 0.18648, 0.57724),
    (0.21331, 0.49842, 0.22248, 0.41284, 0.25900, 0.33746),
  ]

  /// Compound path in normalized `[0, 1] x [0, 1]` containing BOTH the outer Modex cloud contour
  /// (21 cubic Beziers) and the inner hollow M contour (30 cubic Beziers).
  /// - Fill with `.evenOdd` (`ctx.clip(using: .evenOdd)` / `ctx.fillPath(using: .evenOdd)`) for
  ///   a solid blue cloud with a 100% transparent hollow M cutout and zero white background.
  /// - Stroke directly (`ctx.strokePath()`) for rainbow wireframe coils tracing both silhouettes.
  static func makeUnitCompoundPath() -> CGPath {
    let path = CGMutablePath()
    path.move(to: cloudStart)
    for seg in cloudCubics {
      path.addCurve(
        to: CGPoint(x: seg.4, y: seg.5),
        control1: CGPoint(x: seg.0, y: seg.1),
        control2: CGPoint(x: seg.2, y: seg.3)
      )
    }
    path.closeSubpath()

    path.move(to: hollowMStart)
    for seg in hollowMCubics {
      path.addCurve(
        to: CGPoint(x: seg.4, y: seg.5),
        control1: CGPoint(x: seg.0, y: seg.1),
        control2: CGPoint(x: seg.2, y: seg.3)
      )
    }
    path.closeSubpath()
    return path.copy() ?? path
  }
}
