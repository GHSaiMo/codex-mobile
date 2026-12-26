// Adapted from Multigravity's NavigationBarCollapseBridge & NextFrameCoalescer.
// See ../Multigravity-LICENSE.txt.
import QuartzCore
import SwiftUI
import UIKit

/// Coalesces UIKit/KVO-driven SwiftUI state mutations across CoreAnimation VSync boundaries
/// using `CADisplayLink`, ensuring at most ONE state write per rendered display frame.
@MainActor
final class ModexNextFrameCoalescer {
  private final class WeakProxy: NSObject {
    weak var owner: ModexNextFrameCoalescer?
    init(_ owner: ModexNextFrameCoalescer) { self.owner = owner }
    @objc func handleVSync(_ link: CADisplayLink) {
      if let owner {
        MainActor.assumeIsolated { owner.onVSync(link) }
      } else {
        link.invalidate()
      }
    }
  }

  private nonisolated(unsafe) var displayLink: CADisplayLink?
  private nonisolated(unsafe) var delayWorkItem: DispatchWorkItem?
  private var pendingAction: (() -> Void)?
  private let minInterval: CFTimeInterval
  private var readyAt: CFTimeInterval = 0
  private var lastCommitAt: CFTimeInterval = 0

  init(minInterval: CFTimeInterval = 0) {
    self.minInterval = minInterval
  }

  deinit {
    delayWorkItem?.cancel()
    displayLink?.invalidate()
  }

  func schedule(debounce: CFTimeInterval = 0, _ action: @escaping () -> Void) {
    pendingAction = action
    let now = CACurrentMediaTime()
    let nextAllowed = minInterval > 0 ? (lastCommitAt + minInterval) : 0
    readyAt = max(now + debounce, nextAllowed)
    let remaining = readyAt - now
    if remaining > 0.12 {
      displayLink?.invalidate()
      displayLink = nil
      delayWorkItem?.cancel()
      let item = DispatchWorkItem { [weak self] in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.delayWorkItem = nil
          guard self.pendingAction != nil else { return }
          self.armDisplayLinkIfNeeded()
        }
      }
      delayWorkItem = item
      DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: item)
      return
    }
    delayWorkItem?.cancel()
    delayWorkItem = nil
    armDisplayLinkIfNeeded()
  }

  private func armDisplayLinkIfNeeded() {
    guard displayLink == nil else { return }
    let link = CADisplayLink(
      target: WeakProxy(self), selector: #selector(WeakProxy.handleVSync(_:)))
    link.add(to: .main, forMode: .common)
    displayLink = link
  }

  func cancel() {
    pendingAction = nil
    delayWorkItem?.cancel()
    delayWorkItem = nil
    displayLink?.invalidate()
    displayLink = nil
  }

  private func onVSync(_ link: CADisplayLink) {
    guard let action = pendingAction else {
      link.invalidate()
      if displayLink === link { displayLink = nil }
      return
    }
    let now = CACurrentMediaTime()
    if now + 0.001 < readyAt {
      return
    }
    pendingAction = nil
    lastCommitAt = now
    link.invalidate()
    if displayLink === link { displayLink = nil }
    action()
  }
}

/// Lightweight non-observed action bridge linking `HostTitle` (which owns `PairedHosts`,
/// `HostPickerState`, and `HostActions` from `MainView`) to `HostNavBarBridge` mounted on
/// `HomeView` (which lives inside the root `UIViewController` of the `NavigationStack`).
@MainActor
final class HostNavBarActionBridge {
  static let shared = HostNavBarActionBridge()

  private(set) var hosts: PairedHosts = PairedHosts()
  private(set) weak var pickerState: HostPickerState?
  private(set) var actions: HostActions?

  private init() {}

  func bind(hosts: PairedHosts, state: HostPickerState, actions: HostActions) {
    self.hosts = hosts
    self.pickerState = state
    self.actions = actions
  }

  var isMultiHost: Bool {
    hosts.devices.count > 1
  }

  var hasPairedHost: Bool {
    !hosts.devices.isEmpty
  }

  func canOpenTitleDropdown() -> Bool {
    isMultiHost && pickerState != nil
  }

  func openTitleDropdown(anchor: CGRect, containerSize: CGSize, columnRect: CGRect) {
    guard isMultiHost, let pickerState else { return }
    pickerState.openInteractive(
      anchorRect: anchor,
      containerSize: containerSize,
      centered: true,
      columnRect: columnRect
    )
  }

  func canBeginLongPress() -> Bool {
    guard hasPairedHost, let pickerState else { return false }
    return !pickerState.isPresented
  }

  func beginLongPress(anchor: CGRect, containerSize: CGSize, columnRect: CGRect) {
    guard hasPairedHost, let pickerState else { return }
    pickerState.containerSize = containerSize
    pickerState.open(anchorRect: anchor, centered: true, columnRect: columnRect)
  }

  func updateLongPressDrag(at pointInWindow: CGPoint) {
    pickerState?.updateDrag(at: pointInWindow, profileCount: hosts.devices.count)
  }

  func endLongPressDrag() {
    guard let pickerState, let actions else { return }
    pickerState.endDrag(
      profiles: hosts.devices,
      onSelectProfile: actions.select,
      onAddGateway: actions.add
    )
  }

  func cancelLongPressDrag() {
    pickerState?.dismiss()
  }

  func canHorizontalSwipe() -> Bool {
    guard isMultiHost, let pickerState else { return false }
    return !pickerState.isPresented
  }

  func cycleHost(step: Int) {
    guard isMultiHost, let actions,
      let index = hosts.devices.firstIndex(where: { $0.id == hosts.activeID })
    else { return }
    UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
    let count = hosts.devices.count
    actions.select(hosts.devices[(index + step + count) % count])
  }
}

private final class ModexNavBarTapGestureRecognizer: UITapGestureRecognizer {}
private final class ModexNavBarLongPressGestureRecognizer: UILongPressGestureRecognizer {}
private final class ModexNavBarHorizontalPanGestureRecognizer: UIPanGestureRecognizer {}

private extension UIView {
  var modex_nearestNavigationController: UINavigationController? {
    var responder: UIResponder? = self
    while let next = responder?.next {
      if let nav = next as? UINavigationController {
        return nav
      }
      if let vc = next as? UIViewController, let nav = vc.navigationController {
        return nav
      }
      responder = next
    }
    return nil
  }

  var modex_nearestViewController: UIViewController? {
    var responder: UIResponder? = self
    while let next = responder?.next {
      if let vc = next as? UIViewController {
        return vc
      }
      responder = next
    }
    return nil
  }
}

private extension UINavigationBar {
  /// Bottom Y (in `self` coordinates) of the top bar-button content row
  /// (`_UINavigationBarContentView` = 44pt on iOS 18 portrait,
  /// `UIKit.NavigationBarContentView` = 54pt on iOS 26/27).
  func modex_topContentRowMaxY() -> CGFloat {
    for subview in subviews where !subview.isHidden && subview.alpha > 0.05 {
      let clsName = NSStringFromClass(type(of: subview))
      if clsName.contains("NavigationBarContentView") {
        let frame = subview.convert(subview.bounds, to: self)
        if frame.height >= 24 && frame.maxY > 0 {
          return frame.maxY
        }
      }
    }
    if #available(iOS 26.0, *) {
      return min(54, bounds.height)
    }
    return min(44, bounds.height)
  }

  /// Visible expanded large-title container rect in `self` coordinates
  /// (`_UINavigationBarLargeTitleView` on iOS 18, `UIKit.NavigationBarLargeTitleView` on iOS 26/27).
  func modex_visibleLargeTitleContainerFrame(minY: CGFloat) -> CGRect? {
    func find(in view: UIView, depth: Int) -> CGRect? {
      for subview in view.subviews where !subview.isHidden && subview.alpha > 0.05 {
        let clsName = NSStringFromClass(type(of: subview))
        if clsName.contains("NavigationBarLargeTitleView") {
          let frame = subview.convert(subview.bounds, to: self)
          if frame.height > 16 && frame.maxY > minY + 12 {
            return frame
          }
        }
        if depth < 2, let nested = find(in: subview, depth: depth + 1) {
          return nested
        }
      }
      return nil
    }
    return find(in: self, depth: 0)
  }

  /// Top Y (in `self` coordinates) of any visible embedded search bar.
  func modex_visibleEmbeddedSearchBarMinY(minY: CGFloat) -> CGFloat? {
    var earliest: CGFloat?
    for subview in subviews where !subview.isHidden && subview.alpha > 0.05 {
      let clsName = NSStringFromClass(type(of: subview))
      if clsName.contains("SearchBar") {
        let frame = subview.convert(subview.bounds, to: self)
        if frame.height > 8 && frame.minY >= minY - 4 {
          earliest = earliest.map { min($0, frame.minY) } ?? frame.minY
        }
      }
    }
    return earliest
  }

  /// Effective title bar height excluding any embedded search bar below the title row.
  func modex_effectiveTitleBarHeight() -> CGFloat {
    let contentMaxY = modex_topContentRowMaxY()
    if let searchMinY = modex_visibleEmbeddedSearchBarMinY(minY: contentMaxY) {
      return min(bounds.height, searchMinY)
    }
    return bounds.height
  }
}

final class HostNavBarHookView: UIView {
  weak var coordinator: HostNavBarBridge.Coordinator?
  private weak var observedNavBar: UINavigationBar?
  private var boundsObservation: NSKeyValueObservation?
  var lastReportedCollapsed: Bool? = nil
  private var isConfigureScheduled = false
  private let collapseCoalescer = ModexNextFrameCoalescer(minInterval: 0.08)

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil {
      configure()
    } else {
      collapseCoalescer.cancel()
      boundsObservation?.invalidate()
      boundsObservation = nil
      observedNavBar = nil
    }
  }

  override func didMoveToSuperview() {
    super.didMoveToSuperview()
    if superview != nil {
      configure()
    }
  }

  deinit {
    boundsObservation?.invalidate()
  }

  func syncExternalCollapseState(_ externalCollapsed: Bool) {
    if let reported = lastReportedCollapsed, reported != externalCollapsed {
      lastReportedCollapsed = externalCollapsed
      if let nav = modex_nearestNavigationController {
        scheduleCollapseEvaluation(nav: nav, navBar: nav.navigationBar)
      }
    }
  }

  func detachRecognizersIfOwned() {
    collapseCoalescer.cancel()
    boundsObservation?.invalidate()
    boundsObservation = nil
    if let navBar = observedNavBar, let coordinator {
      for recognizer in navBar.gestureRecognizers ?? [] where recognizer.delegate === coordinator {
        if recognizer is ModexNavBarTapGestureRecognizer
          || recognizer is ModexNavBarLongPressGestureRecognizer
          || recognizer is ModexNavBarHorizontalPanGestureRecognizer
        {
          navBar.removeGestureRecognizer(recognizer)
        }
      }
    }
    observedNavBar = nil
  }

  private func scheduleCollapseEvaluation(nav: UINavigationController, navBar: UINavigationBar) {
    collapseCoalescer.schedule(debounce: 0.06) { [weak self, weak nav, weak navBar] in
      guard let self, let nav, let navBar else { return }
      self.evaluateCollapsedState(nav: nav, navBar: navBar)
    }
  }

  func configure() {
    if window != nil,
      let nav = modex_nearestNavigationController,
      let coordinator = self.coordinator,
      observedNavBar === nav.navigationBar,
      boundsObservation != nil,
      coordinator.hookView === self,
      coordinator.navigationController === nav
    {
      let recognizers = nav.navigationBar.gestureRecognizers ?? []
      let hasTap = recognizers.contains {
        ($0 is ModexNavBarTapGestureRecognizer) && $0.delegate === coordinator
      }
      let hasLP = recognizers.contains {
        ($0 is ModexNavBarLongPressGestureRecognizer) && $0.delegate === coordinator
      }
      let hasPan = recognizers.contains {
        ($0 is ModexNavBarHorizontalPanGestureRecognizer) && $0.delegate === coordinator
      }
      if hasTap && hasLP && hasPan {
        return
      }
    }
    guard !isConfigureScheduled else { return }
    isConfigureScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.isConfigureScheduled = false
      guard self.window != nil, let nav = self.modex_nearestNavigationController else { return }
      let navBar = nav.navigationBar
      let recognizers = navBar.gestureRecognizers ?? []
      guard let coordinator = self.coordinator else { return }
      coordinator.hookView = self
      coordinator.navigationController = nav

      let existingTap = recognizers.first(where: { $0 is ModexNavBarTapGestureRecognizer })
      if existingTap?.delegate !== coordinator {
        if let old = existingTap { navBar.removeGestureRecognizer(old) }
        let tap = ModexNavBarTapGestureRecognizer(
          target: coordinator, action: #selector(HostNavBarBridge.Coordinator.handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = coordinator
        navBar.addGestureRecognizer(tap)
      }

      let existingLP = recognizers.first(where: { $0 is ModexNavBarLongPressGestureRecognizer })
      if existingLP?.delegate !== coordinator {
        if let old = existingLP { navBar.removeGestureRecognizer(old) }
        let lp = ModexNavBarLongPressGestureRecognizer(
          target: coordinator, action: #selector(HostNavBarBridge.Coordinator.handleLongPress(_:)))
        lp.minimumPressDuration = 0.22
        lp.allowableMovement = 12
        lp.cancelsTouchesInView = true
        lp.delegate = coordinator
        navBar.addGestureRecognizer(lp)
      }

      let existingPan = recognizers.first(where: {
        $0 is ModexNavBarHorizontalPanGestureRecognizer
      })
      if existingPan?.delegate !== coordinator {
        if let old = existingPan { navBar.removeGestureRecognizer(old) }
        let pan = ModexNavBarHorizontalPanGestureRecognizer(
          target: coordinator,
          action: #selector(HostNavBarBridge.Coordinator.handleHorizontalPan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delegate = coordinator
        navBar.addGestureRecognizer(pan)
      }

      if self.observedNavBar !== navBar {
        self.boundsObservation?.invalidate()
        self.observedNavBar = navBar
        self.boundsObservation = navBar.observe(\.bounds, options: [.initial, .new]) {
          [weak self, weak nav] bar, _ in
          Task { @MainActor [weak self, weak nav, weak bar] in
            guard let self, let nav, let bar else { return }
            self.scheduleCollapseEvaluation(nav: nav, navBar: bar)
          }
        }
      } else {
        self.scheduleCollapseEvaluation(nav: nav, navBar: navBar)
      }
    }
  }

  private func evaluateCollapsedState(nav: UINavigationController, navBar: UINavigationBar) {
    guard self.window != nil else { return }
    let isRootTop =
      nav.viewControllers.count <= 1 || nav.topViewController === self.modex_nearestViewController
    guard isRootTop else { return }

    if let tc = nav.transitionCoordinator {
      tc.animate(alongsideTransition: nil) { [weak self, weak nav, weak navBar] _ in
        guard let self, let nav, let navBar else { return }
        self.scheduleCollapseEvaluation(nav: nav, navBar: navBar)
      }
      return
    }

    if nav.topViewController?.navigationItem.searchController?.isActive == true {
      return
    }

    let rawHeight = navBar.bounds.height
    guard rawHeight > 1 else { return }

    let contentRowMaxY = navBar.modex_topContentRowMaxY()
    let effectiveHeight = navBar.modex_effectiveTitleBarHeight()
    let collapseEnter = max(58, contentRowMaxY + 4)
    let collapseExit = max(64, contentRowMaxY + 10)

    let nextCollapsed: Bool
    if let prev = lastReportedCollapsed {
      nextCollapsed = prev ? (effectiveHeight < collapseExit) : (effectiveHeight <= collapseEnter)
    } else {
      nextCollapsed = effectiveHeight <= collapseEnter
    }

    if nextCollapsed != lastReportedCollapsed {
      lastReportedCollapsed = nextCollapsed
      coordinator?.onTitleCollapsedChanged(nextCollapsed)
    }
  }
}

/// Bridges `UINavigationBar.bounds` collapse transitions into `ModexNavTitleCollapseState`
/// and attaches expanded large-title tap, long-press-drag, and horizontal-swipe gestures.
struct HostNavBarBridge: UIViewRepresentable {
  let expectedLargeTitle: String
  let collapseState: ModexNavTitleCollapseState
  let actionBridge: HostNavBarActionBridge

  func makeCoordinator() -> Coordinator {
    Coordinator(
      expectedLargeTitle: expectedLargeTitle,
      actionBridge: actionBridge,
      onTitleCollapsedChanged: { collapsed in
        if collapseState.isCollapsed != collapsed {
          collapseState.isCollapsed = collapsed
        }
      }
    )
  }

  func makeUIView(context: Context) -> HostNavBarHookView {
    let view = HostNavBarHookView()
    view.isUserInteractionEnabled = false
    view.backgroundColor = .clear
    view.coordinator = context.coordinator
    return view
  }

  func updateUIView(_ uiView: HostNavBarHookView, context: Context) {
    context.coordinator.expectedLargeTitle = expectedLargeTitle
    context.coordinator.actionBridge = actionBridge
    context.coordinator.onTitleCollapsedChanged = { collapsed in
      if collapseState.isCollapsed != collapsed {
        collapseState.isCollapsed = collapsed
      }
    }
    uiView.coordinator = context.coordinator
    uiView.configure()
    uiView.syncExternalCollapseState(collapseState.isCollapsed)
  }

  static func dismantleUIView(_ uiView: HostNavBarHookView, coordinator: Coordinator) {
    uiView.detachRecognizersIfOwned()
  }

  @MainActor
  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    weak var hookView: HostNavBarHookView?
    weak var navigationController: UINavigationController?

    var expectedLargeTitle: String
    var actionBridge: HostNavBarActionBridge
    var onTitleCollapsedChanged: (Bool) -> Void

    private var suppressNextTap = false
    private var hasTriggeredHorizontalSwitch = false

    init(
      expectedLargeTitle: String,
      actionBridge: HostNavBarActionBridge,
      onTitleCollapsedChanged: @escaping (Bool) -> Void
    ) {
      self.expectedLargeTitle = expectedLargeTitle
      self.actionBridge = actionBridge
      self.onTitleCollapsedChanged = onTitleCollapsedChanged
    }

    private func isRootHomeVisible() -> Bool {
      guard let hookView, hookView.window != nil,
        let nav = navigationController ?? hookView.modex_nearestNavigationController
      else {
        return false
      }
      if nav.viewControllers.count <= 1 {
        return true
      }
      return nav.topViewController === hookView.modex_nearestViewController
    }

    @objc func handleTap(_ gesture: UITapGestureRecognizer) {
      guard gesture.state == .ended else { return }
      if suppressNextTap {
        suppressNextTap = false
        return
      }
      guard isRootHomeVisible(), let navBar = gesture.view as? UINavigationBar else { return }
      let point = gesture.location(in: navBar)
      guard let hit = titleHitTarget(for: point, in: navBar) else { return }
      guard actionBridge.canOpenTitleDropdown() else { return }

      let window = navBar.window
      let windowSize = window?.bounds.size ?? navBar.bounds.size
      let anchorInWindow = navBar.convert(hit.rect, to: window)
      let navBarFrameInWindow = navBar.convert(navBar.bounds, to: window)
      actionBridge.openTitleDropdown(
        anchor: anchorInWindow, containerSize: windowSize, columnRect: navBarFrameInWindow)
    }

    @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
      guard let navBar = gesture.view as? UINavigationBar else { return }
      let window = navBar.window
      let pointInWindow = gesture.location(in: window)
      let windowSize = window?.bounds.size ?? navBar.bounds.size

      switch gesture.state {
      case .began:
        let pointInNav = gesture.location(in: navBar)
        guard isRootHomeVisible(),
          actionBridge.canBeginLongPress(),
          let hit = titleHitTarget(for: pointInNav, in: navBar)
        else {
          gesture.isEnabled = false
          gesture.isEnabled = true
          return
        }
        suppressNextTap = true
        let anchorInWindow = navBar.convert(hit.rect, to: window)
        let navBarFrameInWindow = navBar.convert(navBar.bounds, to: window)
        actionBridge.beginLongPress(
          anchor: anchorInWindow, containerSize: windowSize, columnRect: navBarFrameInWindow)
      case .changed:
        actionBridge.updateLongPressDrag(at: pointInWindow)
      case .ended:
        actionBridge.endLongPressDrag()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
          self?.suppressNextTap = false
        }
      case .cancelled, .failed:
        actionBridge.cancelLongPressDrag()
        suppressNextTap = false
      default:
        break
      }
    }

    @objc func handleHorizontalPan(_ gesture: UIPanGestureRecognizer) {
      guard let navBar = gesture.view as? UINavigationBar else { return }
      let tx = gesture.translation(in: navBar).x
      let vx = gesture.velocity(in: navBar).x

      switch gesture.state {
      case .began:
        hasTriggeredHorizontalSwitch = false
        suppressNextTap = true
      case .changed:
        if !hasTriggeredHorizontalSwitch && abs(tx) >= 38 {
          hasTriggeredHorizontalSwitch = true
          actionBridge.cycleHost(step: tx < 0 ? 1 : -1)
        }
      case .ended:
        if !hasTriggeredHorizontalSwitch && abs(tx) >= 20 && abs(vx) >= 320 {
          hasTriggeredHorizontalSwitch = true
          actionBridge.cycleHost(step: tx < 0 ? 1 : -1)
        }
        hasTriggeredHorizontalSwitch = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
          self?.suppressNextTap = false
        }
      case .cancelled, .failed:
        hasTriggeredHorizontalSwitch = false
        suppressNextTap = false
      default:
        break
      }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      guard isRootHomeVisible() else { return false }
      if let pan = gestureRecognizer as? ModexNavBarHorizontalPanGestureRecognizer {
        guard actionBridge.canHorizontalSwipe(), let navBar = pan.view as? UINavigationBar else {
          return false
        }
        let vel = pan.velocity(in: navBar)
        let trans = pan.translation(in: navBar)
        let absVX = abs(vel.x)
        let absVY = abs(vel.y)
        if absVX > 10 || absVY > 10 {
          return absVX > absVY * 1.4
        }
        return abs(trans.x) > abs(trans.y) * 1.4 && abs(trans.x) > 4
      }
      return true
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      if gestureRecognizer is ModexNavBarLongPressGestureRecognizer
        || otherGestureRecognizer is ModexNavBarLongPressGestureRecognizer
        || gestureRecognizer is ModexNavBarHorizontalPanGestureRecognizer
        || otherGestureRecognizer is ModexNavBarHorizontalPanGestureRecognizer
      {
        return false
      }
      return true
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch
    ) -> Bool {
      guard isRootHomeVisible(), let navBar = gestureRecognizer.view as? UINavigationBar else {
        return false
      }
      if gestureRecognizer is ModexNavBarTapGestureRecognizer, !actionBridge.canOpenTitleDropdown()
      {
        return false
      }
      if gestureRecognizer is ModexNavBarLongPressGestureRecognizer,
        !actionBridge.canBeginLongPress()
      {
        return false
      }
      if gestureRecognizer is ModexNavBarHorizontalPanGestureRecognizer,
        !actionBridge.canHorizontalSwipe()
      {
        return false
      }

      var current: UIView? = touch.view
      var sawBarItemHost = false
      var isInsideTitleControl = false
      while let v = current, v !== navBar {
        if v is HostGestureView {
          return false
        }
        let clsName = NSStringFromClass(type(of: v))
        if clsName.contains("NavigationBarTitleControl") {
          isInsideTitleControl = true
        }
        if v is UIControl && !(v is UILabel) && !clsName.contains("NavigationBarTitleControl") {
          return false
        }
        if clsName.contains("ButtonBarButton")
          || clsName.contains("ButtonBarStackView")
          || clsName.contains("NavigationButtonBar")
          || clsName.contains("UIPlatformGlassInteraction")
          || clsName.contains("NavigationBarPlatter")
          || clsName.contains("Search")
        {
          return false
        }
        if clsName.contains("UIKitBarItemHost") {
          sawBarItemHost = true
        }
        current = v.superview
      }
      if sawBarItemHost && !isInsideTitleControl {
        return false
      }

      let point = touch.location(in: navBar)
      return titleHitTarget(for: point, in: navBar) != nil
    }

    private func titleHitTarget(
      for point: CGPoint, in navBar: UINavigationBar
    ) -> (rect: CGRect, isCollapsedInline: Bool)? {
      let width = navBar.bounds.width
      let height = navBar.bounds.height
      let contentRowMaxY = navBar.modex_topContentRowMaxY()
      let searchMinY = navBar.modex_visibleEmbeddedSearchBarMinY(minY: contentRowMaxY)
      let effectiveHeight = searchMinY.map { min(height, $0) } ?? height
      let largeTitleContainer = navBar.modex_visibleLargeTitleContainerFrame(minY: contentRowMaxY)
      let isCollapsed =
        (effectiveHeight <= max(60, contentRowMaxY + 6)) && (largeTitleContainer == nil)

      if !isCollapsed {
        let minLargeTitleY = max(contentRowMaxY, largeTitleContainer?.minY ?? contentRowMaxY)
        let rawMaxLargeTitleY: CGFloat
        if let container = largeTitleContainer {
          rawMaxLargeTitleY = container.maxY
        } else if let searchMinY {
          rawMaxLargeTitleY = searchMinY
        } else {
          rawMaxLargeTitleY = height
        }
        let maxLargeTitleY = max(minLargeTitleY, rawMaxLargeTitleY)
        guard point.y >= minLargeTitleY && point.y <= maxLargeTitleY + 4 else { return nil }

        let labels = findLargeTitleLabels(in: navBar)
        for label in labels where isEffectivelyVisible(label, inside: navBar) {
          let frameInNavBar = label.convert(label.bounds, to: navBar)
          guard frameInNavBar.minY >= minLargeTitleY - 6 && frameInNavBar.maxY <= maxLargeTitleY + 8
          else { continue }
          let expanded = frameInNavBar.insetBy(dx: -20, dy: -12)
          let clampedMinY = max(minLargeTitleY, expanded.minY)
          let clampedMaxY = min(maxLargeTitleY + 4, expanded.maxY)
          let hitRect = CGRect(
            x: expanded.minX,
            y: clampedMinY,
            width: expanded.width,
            height: max(0, clampedMaxY - clampedMinY)
          )
          if hitRect.contains(point) {
            return (frameInNavBar, false)
          }
        }
        let largeTitleRect = CGRect(
          x: 16,
          y: minLargeTitleY,
          width: min(280, width * 0.76),
          height: max(28, maxLargeTitleY - minLargeTitleY - 4)
        )
        if largeTitleRect.insetBy(dx: -8, dy: 0).contains(point) {
          return (largeTitleRect, false)
        }
        return nil
      }

      if let titleView = navBar.topItem?.titleView,
        !titleView.isHidden,
        titleView.alpha > 0.05,
        titleView.bounds.width > 8
      {
        let frameInNavBar = titleView.convert(titleView.bounds, to: navBar)
        let hitRect = frameInNavBar.insetBy(dx: -20, dy: -12)
        if hitRect.contains(point) {
          return (frameInNavBar, true)
        }
      }

      let labels = findVisibleInlineLabels(in: navBar)
      for label in labels {
        let frameInNavBar = label.convert(label.bounds, to: navBar)
        let hitRect = frameInNavBar.insetBy(dx: -20, dy: -12)
        if hitRect.contains(point) {
          return (frameInNavBar, true)
        }
      }

      let inlineTitleRect = CGRect(
        x: width * 0.22, y: 0, width: width * 0.56, height: effectiveHeight)
      if inlineTitleRect.contains(point) {
        return (inlineTitleRect, true)
      }
      return nil
    }

    private func isEffectivelyVisible(_ view: UIView, inside ancestor: UIView) -> Bool {
      var current: UIView? = view
      while let v = current, v !== ancestor {
        if v.isHidden || v.alpha <= 0.05 || v.bounds.height <= 4 {
          return false
        }
        current = v.superview
      }
      return true
    }

    private func findLargeTitleLabels(
      in view: UIView, insideLargeTitleContainer: Bool = false
    ) -> [UILabel] {
      var results: [UILabel] = []
      let clsName = NSStringFromClass(type(of: view))
      let inLargeTitle = insideLargeTitleContainer || clsName.contains("NavigationBarLargeTitleView")
      if let label = view as? UILabel,
        let rawText = label.text?.trimmingCharacters(in: .whitespacesAndNewlines),
        !rawText.isEmpty
      {
        let target = expectedLargeTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if inLargeTitle || (!target.isEmpty && rawText == target) || rawText.contains("Modex") {
          results.append(label)
        }
      }
      for subview in view.subviews {
        results.append(
          contentsOf: findLargeTitleLabels(in: subview, insideLargeTitleContainer: inLargeTitle))
      }
      return results
    }

    private func findVisibleInlineLabels(in navBar: UINavigationBar) -> [UILabel] {
      var results: [UILabel] = []
      let barMidX = navBar.bounds.midX
      let maxOffset = navBar.bounds.width * 0.26
      func walk(_ view: UIView) {
        if let label = view as? UILabel,
          !label.isHidden,
          label.alpha > 0.05,
          let text = label.text,
          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
          let frame = label.convert(label.bounds, to: navBar)
          if frame.height > 8 && frame.height < 36 && abs(frame.midX - barMidX) <= maxOffset {
            results.append(label)
          }
        }
        for sub in view.subviews {
          walk(sub)
        }
      }
      walk(navBar)
      return results
    }
  }
}
