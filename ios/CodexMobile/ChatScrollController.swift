// Lightweight UIKit UIScrollView controller, zero-PreferenceKey turn frame probes,
// and non-observed gesture-freeze coordinator adapted from Multigravity's
// ChatScrollPreferenceKeys. See ../Multigravity-LICENSE.txt.
import Observation
import QuartzCore
import SwiftUI
import UIKit

enum ModexTranscriptLayout {
  /// Keep the latest turn mounted even when LazyVStack's estimated bottom contains no rows.
  /// Limit eager rendering to the short-chat budget, and keep the boundary stable as a reply starts.
  static func eagerStart<Row>(in rows: [Row], turnID: (Row) -> String) -> Int {
    let limit = 6
    guard rows.count > limit, let last = rows.last else { return rows.startIndex }
    let latestID = turnID(last)
    let tail = rows.suffix(limit)
    if let previous = tail.lastIndex(where: { turnID($0) != latestID }) {
      return rows.index(after: previous)
    }
    return tail.startIndex
  }
}

// MARK: - Gesture Freeze Coordinator (Non-Observed, Zero Body Invalidations)

@MainActor
final class ModexGestureFreezeCoordinator {
  private(set) var isActive: Bool = false
  private var observers: [UUID: (Bool) -> Void] = [:]

  @discardableResult
  func register(_ handler: @escaping (Bool) -> Void) -> UUID {
    let id = UUID()
    observers[id] = handler
    return id
  }

  func unregister(_ id: UUID) {
    observers.removeValue(forKey: id)
  }

  func setActive(_ active: Bool) {
    guard isActive != active else { return }
    isActive = active
    let snapshot = Array(observers.values)
    for handler in snapshot {
      handler(active)
    }
  }

  func reset() {
    isActive = false
    observers.removeAll()
  }
}

@MainActor
final class ModexGestureFreezeToken {
  private weak var coordinator: ModexGestureFreezeCoordinator?
  private var observerId: UUID?

  func waitForIdle(
    on coordinator: ModexGestureFreezeCoordinator?,
    action: @escaping @MainActor () -> Void
  ) {
    cancel()
    guard let coordinator, coordinator.isActive else {
      action()
      return
    }
    self.coordinator = coordinator
    self.observerId = coordinator.register { [weak self] active in
      guard !active else { return }
      self?.cancel()
      action()
    }
  }

  func cancel() {
    if let id = observerId {
      coordinator?.unregister(id)
    }
    observerId = nil
    coordinator = nil
  }

  deinit {
    if let coordinator, let id = observerId {
      Task { @MainActor in
        coordinator.unregister(id)
      }
    }
  }
}

extension EnvironmentValues {
  @Entry var modexGestureFreeze: ModexGestureFreezeCoordinator? = nil
}

// MARK: - Isolated Scroll HUD State

final class WeakTurnProbeBox {
  weak var view: UIView?
  init(_ view: UIView) { self.view = view }
}

/// Only the two UI indicators (`isNearBottom` for the jump-to-bottom button, `visibleTurnId`
/// for the toolbar turn counter) are observed. All scroll internals are `@ObservationIgnored`
/// so 120Hz scrolling triggers zero `ChatScreen`, `LazyVStack`, or `ChatComposer` re-evaluations.
@Observable
@MainActor
final class ModexScrollHUD {
  struct RowProbeEntry {
    let rowId: String
    let turnId: String
    let box: WeakTurnProbeBox
  }

  var isNearBottom: Bool = true
  var visibleTurnId: String? = nil

  @ObservationIgnored let gestureFreeze = ModexGestureFreezeCoordinator()
  @ObservationIgnored var isAutoFollowing: Bool = true
  @ObservationIgnored var isUserDragging: Bool = false
  @ObservationIgnored var isScrollMoving: Bool = false
  @ObservationIgnored var pinnedTurnId: String? = nil
  @ObservationIgnored var initialSettleDeadline: CFTimeInterval = CACurrentMediaTime() + 0.9
  @ObservationIgnored var lastTurnCheckOffsetY: CGFloat = -.greatestFiniteMagnitude
  @ObservationIgnored var rowProbes: [String: RowProbeEntry] = [:]
  @ObservationIgnored weak var scrollView: UIScrollView? = nil
  @ObservationIgnored weak var pinner: ModexScrollPinner.Coordinator? = nil

  func positionTurnID(latestTurnID: String?) -> String? {
    isAutoFollowing ? latestTurnID : (pinnedTurnId ?? visibleTurnId ?? latestTurnID)
  }

  func enterFollowingBottom(rearmSettle: Bool = false) {
    isAutoFollowing = true
    pinnedTurnId = nil
    if !isNearBottom { isNearBottom = true }
    if rearmSettle {
      initialSettleDeadline = max(initialSettleDeadline, CACurrentMediaTime() + 0.65)
    }
  }

  func enterUserBrowsing() {
    isAutoFollowing = false
    pinner?.stopChaseAnimation()
  }

  func extendInitialSettle(_ duration: CFTimeInterval = 0.7) {
    guard isAutoFollowing else { return }
    initialSettleDeadline = max(initialSettleDeadline, CACurrentMediaTime() + duration)
  }

  func updateVisibleTurn(orderedTurnIDs: [String]) {
    guard !orderedTurnIDs.isEmpty else { return }
    if isAutoFollowing {
      let latest = orderedTurnIDs.last
      if visibleTurnId != latest { visibleTurnId = latest }
      return
    }
    guard let sv = scrollView, sv.window != nil, sv.bounds.height > 1 else { return }
    let visibleTopY = sv.contentOffset.y + sv.adjustedContentInset.top
    let visibleBottomY = sv.contentOffset.y + sv.bounds.height - sv.adjustedContentInset.bottom
    let viewportHeight = max(1, visibleBottomY - visibleTopY)
    // Match Multigravity's upper-middle reading zone (~42% below top inset) across all mounted
    // rows so multi-screen single turns stay pinned to the active turn while scrolling through them.
    let anchorY = visibleTopY + viewportHeight * 0.42

    var coveringBest: (turnId: String, dist: CGFloat)? = nil
    var closestBest: (turnId: String, dist: CGFloat)? = nil

    for entry in rowProbes.values {
      guard let probe = entry.box.view,
        probe.window != nil, probe.isDescendant(of: sv)
      else { continue }
      let rect = probe.convert(probe.bounds, to: sv)
      guard rect.height > 0 else { continue }
      if rect.minY <= anchorY && rect.maxY >= anchorY {
        let midDist = abs(rect.midY - anchorY)
        if coveringBest == nil || midDist < coveringBest!.dist {
          coveringBest = (entry.turnId, midDist)
        }
      } else {
        let dist = rect.maxY < anchorY ? (anchorY - rect.maxY) : (rect.minY - anchorY)
        if closestBest == nil || dist < closestBest!.dist {
          closestBest = (entry.turnId, dist)
        }
      }
    }

    if let chosen = (coveringBest ?? closestBest)?.turnId, visibleTurnId != chosen {
      visibleTurnId = chosen
    }
  }

  func reset() {
    gestureFreeze.reset()
    rowProbes.removeAll()
    pinner?.stopChaseAnimation()
  }
}

// MARK: - Zero-Overhead Row Frame Probe (Replaces 120Hz GeometryReader + PreferenceKey)

struct ModexRowProbe: UIViewRepresentable {
  let rowId: String
  let turnId: String
  let hud: ModexScrollHUD

  func makeUIView(context: Context) -> ProbeView {
    let view = ProbeView()
    view.isUserInteractionEnabled = false
    view.backgroundColor = .clear
    view.rowId = rowId
    view.turnId = turnId
    view.hud = hud
    hud.rowProbes[rowId] = ModexScrollHUD.RowProbeEntry(
      rowId: rowId, turnId: turnId, box: WeakTurnProbeBox(view))
    return view
  }

  func updateUIView(_ uiView: ProbeView, context: Context) {
    if uiView.rowId != rowId {
      if hud.rowProbes[uiView.rowId]?.box.view === uiView {
        hud.rowProbes.removeValue(forKey: uiView.rowId)
      }
      uiView.rowId = rowId
    }
    uiView.turnId = turnId
    uiView.hud = hud
    hud.rowProbes[rowId] = ModexScrollHUD.RowProbeEntry(
      rowId: rowId, turnId: turnId, box: WeakTurnProbeBox(uiView))
  }

  static func dismantleUIView(_ uiView: ProbeView, coordinator: ()) {
    let rid = uiView.rowId
    if let hud = uiView.hud, hud.rowProbes[rid]?.box.view === uiView {
      hud.rowProbes.removeValue(forKey: rid)
    }
  }

  final class ProbeView: UIView {
    var rowId: String = ""
    var turnId: String = ""
    weak var hud: ModexScrollHUD?
  }
}

// MARK: - UIKit UIScrollView Controller (KVO + Pan Observer + 120Hz CADisplayLink Chase)

struct ModexScrollPinner: UIViewRepresentable {
  let hud: ModexScrollHUD
  let orderedTurnIDs: [String]
  let isPaging: Bool
  let isExpanded: Bool
  let onUserInterruptFollow: () -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(
      hud: hud,
      orderedTurnIDs: orderedTurnIDs,
      isPaging: isPaging,
      isExpanded: isExpanded,
      onUserInterruptFollow: onUserInterruptFollow
    )
  }

  func makeUIView(context: Context) -> AnchorView {
    let view = AnchorView()
    view.isUserInteractionEnabled = false
    view.backgroundColor = .clear
    view.coordinator = context.coordinator
    return view
  }

  func updateUIView(_ uiView: AnchorView, context: Context) {
    let coord = context.coordinator
    coord.hud = hud
    coord.orderedTurnIDs = orderedTurnIDs
    coord.isPaging = isPaging
    coord.isExpanded = isExpanded
    coord.onUserInterruptFollow = onUserInterruptFollow
    if coord.scrollView == nil {
      uiView.attachIfNeeded()
    }
  }

  static func dismantleUIView(_ uiView: AnchorView, coordinator: Coordinator) {
    coordinator.detach()
  }

  final class AnchorView: UIView {
    weak var coordinator: Coordinator?

    override func didMoveToSuperview() {
      super.didMoveToSuperview()
      attachIfNeeded()
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      attachIfNeeded()
    }

    func attachIfNeeded() {
      guard window != nil else { return }
      var cursor = superview
      while let current = cursor {
        if let sv = current as? UIScrollView {
          coordinator?.attach(to: sv)
          return
        }
        cursor = current.superview
      }
    }
  }

  @MainActor
  final class Coordinator: NSObject {
    private final class WeakDisplayLinkProxy: NSObject {
      weak var owner: Coordinator?
      init(_ owner: Coordinator) { self.owner = owner }
      @objc func handleFrame(_ link: CADisplayLink) {
        if let owner {
          MainActor.assumeIsolated { owner.tickChase(link) }
        } else {
          link.invalidate()
        }
      }
    }

    var hud: ModexScrollHUD
    var orderedTurnIDs: [String]
    var isPaging: Bool
    var isExpanded: Bool
    var onUserInterruptFollow: () -> Void

    weak var scrollView: UIScrollView?
    private var offsetObs: NSKeyValueObservation?
    private var sizeObs: NSKeyValueObservation?
    private var boundsObs: NSKeyValueObservation?
    private var idleWorkItem: DispatchWorkItem?
    private var bottomPinWorkItem: DispatchWorkItem?
    private var pendingHUDCommit = false
    private var pendingNearBottom: Bool?
    private var pendingTurnCheck = false

    private var displayLink: CADisplayLink?
    private var lastChaseTimestamp: CFTimeInterval = 0
    private var lastScrollEventAt: CFTimeInterval = 0
    private var isApplyingOffset = false
    private var lastOffsetY: CGFloat = 0

    init(
      hud: ModexScrollHUD,
      orderedTurnIDs: [String],
      isPaging: Bool,
      isExpanded: Bool,
      onUserInterruptFollow: @escaping () -> Void
    ) {
      self.hud = hud
      self.orderedTurnIDs = orderedTurnIDs
      self.isPaging = isPaging
      self.isExpanded = isExpanded
      self.onUserInterruptFollow = onUserInterruptFollow
    }

    func attach(to sv: UIScrollView) {
      if scrollView === sv { return }
      detach()
      scrollView = sv
      hud.scrollView = sv
      hud.pinner = self
      lastOffsetY = sv.contentOffset.y

      sv.panGestureRecognizer.addTarget(self, action: #selector(handlePan(_:)))

      offsetObs = sv.observe(\.contentOffset, options: [.new]) { [weak self] scrollView, _ in
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated {
          self?.handleContentOffsetChange(scrollView)
        }
      }

      sizeObs = sv.observe(\.contentSize, options: [.old, .new]) { [weak self] scrollView, change in
        guard Thread.isMainThread,
          let oldSize = change.oldValue,
          let newSize = change.newValue,
          abs(newSize.height - oldSize.height) > 0.5
        else { return }
        MainActor.assumeIsolated {
          self?.handleContentSizeChange(scrollView, oldHeight: oldSize.height, newHeight: newSize.height)
        }
      }

      boundsObs = sv.observe(\.bounds, options: [.old, .new]) { [weak self] scrollView, change in
        guard Thread.isMainThread,
          let oldBounds = change.oldValue,
          let newBounds = change.newValue,
          abs(newBounds.height - oldBounds.height) > 0.5
        else { return }
        MainActor.assumeIsolated {
          self?.scheduleBottomPin(on: scrollView, onlyIfOverscrolled: false)
        }
      }

      if hud.isAutoFollowing && !isPaging && !isExpanded {
        snapToBottom(animated: false)
      }
    }

    func detach() {
      stopChaseAnimation()
      idleWorkItem?.cancel()
      idleWorkItem = nil
      bottomPinWorkItem?.cancel()
      bottomPinWorkItem = nil
      offsetObs?.invalidate()
      offsetObs = nil
      sizeObs?.invalidate()
      sizeObs = nil
      boundsObs?.invalidate()
      boundsObs = nil
      if let sv = scrollView {
        sv.panGestureRecognizer.removeTarget(self, action: #selector(handlePan(_:)))
      }
      if hud.pinner === self { hud.pinner = nil }
      if hud.scrollView === scrollView { hud.scrollView = nil }
      scrollView = nil
      hud.gestureFreeze.setActive(false)
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
      guard let sv = scrollView else { return }
      switch pan.state {
      case .began:
        hud.isUserDragging = true
        hud.isScrollMoving = true
        hud.gestureFreeze.setActive(true)
        stopChaseAnimation()
        idleWorkItem?.cancel()
        idleWorkItem = nil
      case .changed:
        let translationY = pan.translation(in: sv).y
        if translationY > 10 {
          if hud.isAutoFollowing || hud.pinnedTurnId != nil {
            hud.enterUserBrowsing()
            hud.pinnedTurnId = nil
            onUserInterruptFollow()
          }
        } else if abs(translationY) > 12 {
          hud.pinnedTurnId = nil
        }
      case .ended, .cancelled, .failed:
        hud.isUserDragging = false
        scheduleIdleSettleCheck()
      default:
        break
      }
    }

    private func bottomOffsetY(for sv: UIScrollView) -> CGFloat {
      let minY = -sv.adjustedContentInset.top
      return max(minY, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)
    }

    private func canPinBottom(on sv: UIScrollView) -> Bool {
      sv.window != nil && sv.bounds.height > 1 && sv.contentSize.height > 0
        && hud.isAutoFollowing && !isPaging && !isExpanded
        && !hud.isUserDragging && !sv.isTracking && !sv.isDragging && !sv.isDecelerating
    }

    private func handleContentOffsetChange(_ sv: UIScrollView) {
      guard sv.window != nil, sv.bounds.height > 1 else { return }
      let curY = sv.contentOffset.y
      let prevY = lastOffsetY
      lastOffsetY = curY

      let minY = -sv.adjustedContentInset.top
      let maxY = bottomOffsetY(for: sv)
      // SwiftUI can restore an old offset after the last LazyVStack size change.
      // A viewport past the last message would otherwise look like a settled bottom.
      if !isApplyingOffset && curY > maxY + 0.5 {
        scheduleBottomPin(on: sv, onlyIfOverscrolled: true)
      }
      let distFromBottom = max(0, maxY - curY)
      let isFitting = maxY <= minY + 1

      if !isApplyingOffset && (sv.isDragging || sv.isDecelerating) {
        hud.isScrollMoving = true
        hud.gestureFreeze.setActive(true)
        if sv.isDragging && hud.pinnedTurnId != nil {
          hud.pinnedTurnId = nil
        }
        scheduleIdleSettleCheck()

        // Pulling upward away from bottom interrupts auto-follow immediately.
        if curY < prevY - 1.5 && distFromBottom > 24 && hud.isAutoFollowing {
          hud.enterUserBrowsing()
          onUserInterruptFollow()
        }
        // Scrolling back down into the bottom zone restores auto-follow seamlessly.
        if curY > prevY + 0.5 && !hud.isAutoFollowing && !isFitting && distFromBottom <= 28 {
          hud.enterFollowingBottom()
        }
      }

      let nearBottom = isFitting || distFromBottom <= 64
      pendingNearBottom = nearBottom == hud.isNearBottom ? nil : nearBottom
      if abs(curY - hud.lastTurnCheckOffsetY) >= 32 {
        hud.lastTurnCheckOffsetY = curY
        pendingTurnCheck = true
      }
      scheduleHUDCommitIfNeeded()
    }

    private func handleContentSizeChange(_ sv: UIScrollView, oldHeight: CGFloat, newHeight: CGFloat) {
      guard canPinBottom(on: sv) else { return }

      let maxY = bottomOffsetY(for: sv)
      let curY = sv.contentOffset.y
      let delta = maxY - curY

      if CACurrentMediaTime() <= hud.initialSettleDeadline || newHeight < oldHeight {
        if abs(delta) >= 0.5 {
          applyOffsetY(maxY, on: sv)
        }
      } else if delta > 0.5 {
        startChaseAnimation()
      }
    }

    private func scheduleBottomPin(on sv: UIScrollView, onlyIfOverscrolled: Bool) {
      guard canPinBottom(on: sv) else { return }
      // A pending resize already covers overscroll. Recheck live geometry outside layout.
      if onlyIfOverscrolled && bottomPinWorkItem != nil { return }
      bottomPinWorkItem?.cancel()
      let work = DispatchWorkItem { [weak self, weak sv] in
        guard let self, let sv, self.scrollView === sv else { return }
        self.bottomPinWorkItem = nil
        guard self.canPinBottom(on: sv) else { return }
        if onlyIfOverscrolled && sv.contentOffset.y <= self.bottomOffsetY(for: sv) + 0.5 { return }
        self.snapToBottom(animated: false)
      }
      bottomPinWorkItem = work
      DispatchQueue.main.async(execute: work)
    }

    func snapToBottom(animated: Bool) {
      guard let sv = scrollView, sv.window != nil, sv.bounds.height > 1, sv.contentSize.height > 0
      else { return }
      stopChaseAnimation()
      let maxY = bottomOffsetY(for: sv)
      guard abs(sv.contentOffset.y - maxY) >= 0.5 else { return }
      isApplyingOffset = true
      sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: maxY), animated: animated)
      isApplyingOffset = false
      lastOffsetY = sv.contentOffset.y
    }

    /// Precisely aligns a materialized row's top edge to `topPadding` points below the scroll view's
    /// top safe inset, correcting LazyVStack height-estimation drift after programmatic turn jumps.
    @discardableResult
    func alignRowToTop(rowId: String, topPadding: CGFloat = 12, animated: Bool = false) -> Bool {
      guard let sv = scrollView, sv.window != nil, sv.bounds.height > 1 else { return false }
      guard let probe = hud.rowProbes[rowId]?.box.view,
        probe.window != nil, probe.isDescendant(of: sv)
      else { return false }
      let rect = probe.convert(probe.bounds, to: sv)
      guard rect.height > 0 else { return false }
      let minY = -sv.adjustedContentInset.top
      let maxY = bottomOffsetY(for: sv)
      let desiredY = rect.minY - sv.adjustedContentInset.top - topPadding
      let clampedY = min(max(desiredY, minY), maxY)
      if abs(sv.contentOffset.y - clampedY) < 1.0 { return true }
      stopChaseAnimation()
      if animated {
        isApplyingOffset = true
        sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: clampedY), animated: true)
        isApplyingOffset = false
        lastOffsetY = sv.contentOffset.y
      } else {
        applyOffsetY(clampedY, on: sv)
      }
      return true
    }

    private func applyOffsetY(_ y: CGFloat, on sv: UIScrollView) {
      isApplyingOffset = true
      sv.contentOffset = CGPoint(x: sv.contentOffset.x, y: y)
      isApplyingOffset = false
      lastOffsetY = y
    }

    private func startChaseAnimation() {
      guard displayLink == nil else { return }
      let proxy = WeakDisplayLinkProxy(self)
      let link = CADisplayLink(target: proxy, selector: #selector(WeakDisplayLinkProxy.handleFrame(_:)))
      link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
      lastChaseTimestamp = 0
      link.add(to: .main, forMode: .common)
      displayLink = link
    }

    func stopChaseAnimation() {
      displayLink?.invalidate()
      displayLink = nil
      lastChaseTimestamp = 0
    }

    private func tickChase(_ link: CADisplayLink) {
      guard let sv = scrollView, sv.window != nil,
        hud.isAutoFollowing, !isPaging, !isExpanded,
        !hud.isUserDragging, !sv.isTracking, !sv.isDragging, !sv.isDecelerating
      else {
        stopChaseAnimation()
        return
      }
      let dt: Double = lastChaseTimestamp > 0
        ? min(max(link.timestamp - lastChaseTimestamp, 1.0 / 120.0), 1.0 / 20.0)
        : (1.0 / 60.0)
      lastChaseTimestamp = link.timestamp

      let maxY = bottomOffsetY(for: sv)
      let curY = sv.contentOffset.y
      let remaining = maxY - curY
      if remaining <= 0.6 {
        if remaining > 0.05 { applyOffsetY(maxY, on: sv) }
        stopChaseAnimation()
        return
      }
      // Exponential damping (~120Hz smooth chase) with a lower floor so tall bursts settle crisply.
      let alpha = 1.0 - exp(-14.0 * dt)
      let step = max(remaining * CGFloat(alpha), min(remaining, 1.5))
      applyOffsetY(min(maxY, curY + step), on: sv)
    }

    private func scheduleIdleSettleCheck() {
      lastScrollEventAt = CACurrentMediaTime()
      guard idleWorkItem == nil else { return }
      let work = DispatchWorkItem { [weak self] in
        guard let self else { return }
        self.idleWorkItem = nil
        guard let sv = self.scrollView else {
          self.hud.isScrollMoving = false
          self.hud.gestureFreeze.setActive(false)
          return
        }
        let sinceLast = CACurrentMediaTime() - self.lastScrollEventAt
        if sv.isTracking || sv.isDragging || sv.isDecelerating || sinceLast < 0.08 {
          self.scheduleIdleSettleCheck()
          return
        }
        self.hud.isUserDragging = false
        self.hud.isScrollMoving = false
        self.hud.gestureFreeze.setActive(false)
        let maxY = self.bottomOffsetY(for: sv)
        let minY = -sv.adjustedContentInset.top
        let dist = max(0, maxY - sv.contentOffset.y)
        let near = maxY <= minY + 1 || dist <= 64
        if self.hud.isNearBottom != near {
          self.hud.isNearBottom = near
        }
        self.hud.updateVisibleTurn(orderedTurnIDs: self.orderedTurnIDs)
      }
      idleWorkItem = work
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: work)
    }

    private func scheduleHUDCommitIfNeeded() {
      guard !pendingHUDCommit, (pendingNearBottom != nil || pendingTurnCheck) else { return }
      pendingHUDCommit = true
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.pendingHUDCommit = false
        if let near = self.pendingNearBottom {
          self.pendingNearBottom = nil
          if self.hud.isNearBottom != near {
            self.hud.isNearBottom = near
          }
        }
        if self.pendingTurnCheck {
          self.pendingTurnCheck = false
          self.hud.updateVisibleTurn(orderedTurnIDs: self.orderedTurnIDs)
        }
      }
    }
  }
}
