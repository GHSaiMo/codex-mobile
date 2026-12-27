// Adapted from Multigravity for iOS. See ../Multigravity-LICENSE.txt.
import SwiftUI

final class HostGestureView: UIView {
  var onPressChanged: ((Bool) -> Void)?

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    super.touchesBegan(touches, with: event)
    onPressChanged?(true)
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    super.touchesEnded(touches, with: event)
    onPressChanged?(false)
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    super.touchesCancelled(touches, with: event)
    onPressChanged?(false)
  }
}

struct HostTitleGestures: UIViewRepresentable {
  let isEnabled: Bool
  let onPressChanged: (Bool) -> Void
  var canTap: () -> Bool = { true }
  let onTap: (CGRect, CGSize) -> Void
  let canBeginLongPress: () -> Bool
  let onLongPressBegan: (CGRect, CGSize) -> Void
  let onLongPressChanged: (CGPoint) -> Void
  let onLongPressEnded: () -> Void
  let onLongPressCancelled: () -> Void
  let canHorizontalSwipe: () -> Bool
  let onHorizontalSwipe: (Int) -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(
      onPressChanged: onPressChanged,
      canTap: canTap,
      onTap: onTap,
      canBeginLongPress: canBeginLongPress,
      onLongPressBegan: onLongPressBegan,
      onLongPressChanged: onLongPressChanged,
      onLongPressEnded: onLongPressEnded,
      onLongPressCancelled: onLongPressCancelled,
      canHorizontalSwipe: canHorizontalSwipe,
      onHorizontalSwipe: onHorizontalSwipe
    )
  }

  func makeUIView(context: Context) -> HostGestureView {
    let view = HostGestureView()
    view.backgroundColor = .clear
    view.isUserInteractionEnabled = isEnabled
    view.onPressChanged = onPressChanged

    let coordinator = context.coordinator

    let tap = UITapGestureRecognizer(
      target: coordinator, action: #selector(Coordinator.handleTap(_:)))
    tap.cancelsTouchesInView = false
    tap.delegate = coordinator
    view.addGestureRecognizer(tap)

    let lp = UILongPressGestureRecognizer(
      target: coordinator, action: #selector(Coordinator.handleLongPress(_:)))
    lp.minimumPressDuration = 0.22
    lp.allowableMovement = 12
    lp.cancelsTouchesInView = true
    lp.delegate = coordinator
    view.addGestureRecognizer(lp)

    let pan = UIPanGestureRecognizer(
      target: coordinator, action: #selector(Coordinator.handleHorizontalPan(_:)))
    pan.maximumNumberOfTouches = 1
    pan.cancelsTouchesInView = true
    pan.delegate = coordinator
    view.addGestureRecognizer(pan)

    coordinator.tapGesture = tap
    coordinator.longPressGesture = lp
    coordinator.panGesture = pan

    return view
  }

  func updateUIView(_ uiView: HostGestureView, context: Context) {
    let wasEnabled = uiView.isUserInteractionEnabled
    if wasEnabled != isEnabled {
      uiView.isUserInteractionEnabled = isEnabled
      if !isEnabled {
        DispatchQueue.main.async {
          onPressChanged(false)
        }
      }
    }
    uiView.onPressChanged = onPressChanged
    context.coordinator.onPressChanged = onPressChanged
    context.coordinator.canTap = canTap
    context.coordinator.onTap = onTap
    context.coordinator.canBeginLongPress = canBeginLongPress
    context.coordinator.onLongPressBegan = onLongPressBegan
    context.coordinator.onLongPressChanged = onLongPressChanged
    context.coordinator.onLongPressEnded = onLongPressEnded
    context.coordinator.onLongPressCancelled = onLongPressCancelled
    context.coordinator.canHorizontalSwipe = canHorizontalSwipe
    context.coordinator.onHorizontalSwipe = onHorizontalSwipe
  }

  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    weak var tapGesture: UITapGestureRecognizer?
    weak var longPressGesture: UILongPressGestureRecognizer?
    weak var panGesture: UIPanGestureRecognizer?

    var onPressChanged: (Bool) -> Void
    var canTap: () -> Bool
    var onTap: (CGRect, CGSize) -> Void
    var canBeginLongPress: () -> Bool
    var onLongPressBegan: (CGRect, CGSize) -> Void
    var onLongPressChanged: (CGPoint) -> Void
    var onLongPressEnded: () -> Void
    var onLongPressCancelled: () -> Void
    var canHorizontalSwipe: () -> Bool
    var onHorizontalSwipe: (Int) -> Void

    private var suppressNextTap = false
    private var hasTriggeredHorizontalSwitch = false

    init(
      onPressChanged: @escaping (Bool) -> Void,
      canTap: @escaping () -> Bool,
      onTap: @escaping (CGRect, CGSize) -> Void,
      canBeginLongPress: @escaping () -> Bool,
      onLongPressBegan: @escaping (CGRect, CGSize) -> Void,
      onLongPressChanged: @escaping (CGPoint) -> Void,
      onLongPressEnded: @escaping () -> Void,
      onLongPressCancelled: @escaping () -> Void,
      canHorizontalSwipe: @escaping () -> Bool,
      onHorizontalSwipe: @escaping (Int) -> Void
    ) {
      self.onPressChanged = onPressChanged
      self.canTap = canTap
      self.onTap = onTap
      self.canBeginLongPress = canBeginLongPress
      self.onLongPressBegan = onLongPressBegan
      self.onLongPressChanged = onLongPressChanged
      self.onLongPressEnded = onLongPressEnded
      self.onLongPressCancelled = onLongPressCancelled
      self.canHorizontalSwipe = canHorizontalSwipe
      self.onHorizontalSwipe = onHorizontalSwipe
    }

    @objc func handleTap(_ gesture: UITapGestureRecognizer) {
      guard gesture.state == .ended else { return }
      onPressChanged(false)
      if suppressNextTap {
        suppressNextTap = false
        return
      }
      guard let view = gesture.view else { return }
      let window = view.window
      let windowSize = window?.bounds.size ?? view.bounds.size
      let anchorInWindow = view.convert(view.bounds, to: window)
      onTap(anchorInWindow, windowSize)
    }

    @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
      guard let view = gesture.view else { return }
      let window = view.window
      let pointInWindow = gesture.location(in: window)
      let windowSize = window?.bounds.size ?? view.bounds.size

      switch gesture.state {
      case .began:
        suppressNextTap = true
        onPressChanged(false)
        let anchorInWindow = view.convert(view.bounds, to: window)
        onLongPressBegan(anchorInWindow, windowSize)
      case .changed:
        onLongPressChanged(pointInWindow)
      case .ended:
        onLongPressEnded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
          self?.suppressNextTap = false
        }
      case .cancelled, .failed:
        onPressChanged(false)
        onLongPressCancelled()
        suppressNextTap = false
      default:
        break
      }
    }

    @objc func handleHorizontalPan(_ gesture: UIPanGestureRecognizer) {
      guard let view = gesture.view else { return }
      let tx = gesture.translation(in: view).x
      let vx = gesture.velocity(in: view).x

      switch gesture.state {
      case .began:
        hasTriggeredHorizontalSwitch = false
        suppressNextTap = true
        onPressChanged(false)
      case .changed:
        if !hasTriggeredHorizontalSwitch && abs(tx) >= 36 {
          hasTriggeredHorizontalSwitch = true
          onHorizontalSwipe(tx < 0 ? 1 : -1)
        }
      case .ended:
        if !hasTriggeredHorizontalSwitch && abs(tx) >= 18 && abs(vx) >= 300 {
          hasTriggeredHorizontalSwitch = true
          onHorizontalSwipe(tx < 0 ? 1 : -1)
        }
        hasTriggeredHorizontalSwitch = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
          self?.suppressNextTap = false
        }
      case .cancelled, .failed:
        hasTriggeredHorizontalSwitch = false
        suppressNextTap = false
        onPressChanged(false)
      default:
        break
      }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      if gestureRecognizer === tapGesture {
        return canTap()
      }
      if gestureRecognizer === longPressGesture {
        return canBeginLongPress()
      }
      if gestureRecognizer === panGesture, let pan = gestureRecognizer as? UIPanGestureRecognizer {
        guard canHorizontalSwipe(), let view = pan.view else { return false }
        let vel = pan.velocity(in: view)
        let trans = pan.translation(in: view)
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
      if otherGestureRecognizer === tapGesture
        || otherGestureRecognizer === longPressGesture
        || otherGestureRecognizer === panGesture
      {
        return false
      }
      let otherName = String(describing: type(of: otherGestureRecognizer))
      if otherName.contains("ResponderGestureRecognizer") {
        return true
      }
      return false
    }
  }
}
