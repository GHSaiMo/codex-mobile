// Build with ComposerText.swift for the iOS Simulator and run via simctl spawn.
import SwiftUI
import UIKit

@main
@MainActor
struct ComposerTextChecks {
  final class InstrumentedComposerTextView: ModexComposerTextView {
    var selectedRangeSetCount = 0
    var textContainerInsetSetCount = 0
    var textSetCount = 0
    var accessibilityLabelSetCount = 0
    var becomeCount = 0
    var resignCount = 0

    override var selectedRange: NSRange {
      get { super.selectedRange }
      set {
        selectedRangeSetCount += 1
        super.selectedRange = newValue
      }
    }

    override var textContainerInset: UIEdgeInsets {
      get { super.textContainerInset }
      set {
        textContainerInsetSetCount += 1
        super.textContainerInset = newValue
      }
    }

    override var text: String! {
      get { super.text }
      set {
        textSetCount += 1
        super.text = newValue
      }
    }

    override var accessibilityLabel: String? {
      get { super.accessibilityLabel }
      set {
        accessibilityLabelSetCount += 1
        super.accessibilityLabel = newValue
      }
    }

    override func becomeFirstResponder() -> Bool {
      becomeCount += 1
      return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
      resignCount += 1
      return super.resignFirstResponder()
    }

    func resetCounters() {
      selectedRangeSetCount = 0
      textContainerInsetSetCount = 0
      textSetCount = 0
      accessibilityLabelSetCount = 0
      becomeCount = 0
      resignCount = 0
    }
  }

  final class MockState {
    var text = ""
    var selection = DraftSelection()
    var pendingSelection: PendingSelection? = nil
    var focused = false
  }

  static func main() async {
    checkTextKit1AndPlaceholder()
    await checkVoiceStreamingDoesNotWriteBackSelectionOrInset()
    await checkExplicitPendingSelectionAppliesOnce()
    await checkFocusGuardAvoidsSpuriousResign()
    await checkExternalDraftMutationsUpdateTextAndCaret()
    print("Composer text checks passed")
  }

  private static func makeRepresentable(
    state: MockState,
    expanded: Bool = false,
    multiline: Bool = false,
    placeholder: String = "发送给 Agent 的指令…"
  ) -> ComposerText {
    ComposerText(
      text: Binding(get: { state.text }, set: { state.text = $0 }),
      selection: Binding(get: { state.selection }, set: { state.selection = $0 }),
      pendingSelection: Binding(
        get: { state.pendingSelection }, set: { state.pendingSelection = $0 }),
      focused: Binding(get: { state.focused }, set: { state.focused = $0 }),
      expanded: expanded,
      multiline: multiline,
      placeholder: placeholder
    )
  }

  private static func checkTextKit1AndPlaceholder() {
    let view = ModexComposerTextView()
    // Explicit TextKit 1 backing: textLayoutManager must be nil and layoutManager present.
    precondition(view.textLayoutManager == nil, "Expected TextKit 1 (NSLayoutManager), got TextKit 2")
    precondition(view.contentInsetAdjustmentBehavior == .never)
    precondition(view.clipsToBounds)
    view.updatePlaceholder(text: "发送给 Agent 的指令…", fontSize: 16)
    view.frame = CGRect(x: 0, y: 0, width: 320, height: 44)
    view.layoutIfNeeded()
    precondition(!view.placeholderLabel.isHidden)
    precondition(view.placeholderLabel.text == "发送给 Agent 的指令…")

    view.text = "测试"
    view.layoutIfNeeded()
    precondition(view.placeholderLabel.isHidden)
  }

  private static func checkVoiceStreamingDoesNotWriteBackSelectionOrInset() async {
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
    defer { withExtendedLifetime(window) {} }

    let state = MockState()
    let rep = makeRepresentable(state: state)
    let coordinator = rep.makeCoordinator()
    let view = InstrumentedComposerTextView()
    view.delegate = coordinator
    view.accessibilityLabel = "发送给 Agent 的指令…"
    view.font = .systemFont(ofSize: 16)
    view.textContainerInset = UIEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
    view.frame = CGRect(x: 0, y: 0, width: 320, height: 44)
    window.addSubview(view)
    window.makeKeyAndVisible()
    _ = view.becomeFirstResponder()
    coordinator.lastParentFocused = true
    state.focused = true
    view.layoutIfNeeded()

    // Simulate third-party voice IME streaming chunks where SwiftUI `selection` lags behind `view.selectedRange`.
    view.insertText("帮我看")
    coordinator.textViewDidChange(view)
    precondition(state.text == "帮我看")
    precondition(view.selectedRange == NSRange(location: 3, length: 0))

    // Force SwiftUI `selection` to be stale (simulating out-of-order / delayed @State update or onChange reset).
    state.selection = DraftSelection(range: NSRange(location: 0, length: 0), marked: false)
    view.resetCounters()

    // Direct test of the exact invariant: when `view.text == state.text` and `pendingSelection == nil`,
    // `applyUpdate` must perform ZERO programmatic mutations on `selectedRange`, `textContainerInset`,
    // `text`, `accessibilityLabel`, or first responder state!
    let updatedRep = makeRepresentable(state: state)
    applySync(rep: updatedRep, view: view, coordinator: coordinator)
    await flushMainQueue()
    precondition(
      view.selectedRange == NSRange(location: 3, length: 0),
      "Stale selection overwrote live UITextView caret during voice streaming: \(view.selectedRange)"
    )
    precondition(view.selectedRangeSetCount == 0, "Expected 0 selectedRange writes, got \(view.selectedRangeSetCount)")
    precondition(view.textContainerInsetSetCount == 0, "Expected 0 textContainerInset writes, got \(view.textContainerInsetSetCount)")
    precondition(view.textSetCount == 0, "Expected 0 text writes, got \(view.textSetCount)")
    precondition(view.accessibilityLabelSetCount == 0, "Expected 0 accessibilityLabel writes, got \(view.accessibilityLabelSetCount)")
    precondition(view.becomeCount == 0 && view.resignCount == 0, "Unexpected responder churn")

    // Now simulate marked text streaming (setMarkedText) while external state tries to refresh.
    view.setMarkedText("一下", selectedRange: NSRange(location: 2, length: 0))
    precondition(view.markedTextRange != nil)
    let beforeMarkedText = view.text ?? ""
    state.text = "不应覆盖正在听写的文本"
    view.resetCounters()
    applySync(rep: makeRepresentable(state: state), view: view, coordinator: coordinator)
    precondition(
      view.text == beforeMarkedText && view.markedTextRange != nil,
      "Active markedTextRange was disrupted by updateUIView"
    )
    precondition(view.selectedRangeSetCount == 0 && view.textSetCount == 0 && view.textContainerInsetSetCount == 0)
    view.unmarkText()
    await flushMainQueue()
  }

  private static func checkExplicitPendingSelectionAppliesOnce() async {
    let state = MockState()
    state.text = "hello world"
    let coordinator = makeRepresentable(state: state).makeCoordinator()
    let view = ModexComposerTextView()
    view.delegate = coordinator
    view.font = .systemFont(ofSize: 16)
    view.textContainerInset = UIEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
    view.text = "hello world"
    view.selectedRange = NSRange(location: 11, length: 0)

    // Trigger an explicit programmatic caret move (like `@` or `/` insertion).
    state.pendingSelection = PendingSelection(id: 1, range: NSRange(location: 5, length: 0))
    applySync(rep: makeRepresentable(state: state), view: view, coordinator: coordinator)
    precondition(view.selectedRange == NSRange(location: 5, length: 0))

    // Before the async cleanup clears `pendingSelection`, simulate the user moving the caret
    // and another SwiftUI re-render firing with the same PendingSelection.id == 1.
    view.selectedRange = NSRange(location: 8, length: 0)
    applySync(rep: makeRepresentable(state: state), view: view, coordinator: coordinator)
    precondition(
      view.selectedRange == NSRange(location: 8, length: 0),
      "Consumed PendingSelection was re-applied and snapped caret back"
    )

    await flushMainQueue()
    precondition(state.pendingSelection == nil)
  }

  private static func checkFocusGuardAvoidsSpuriousResign() async {
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
    defer { withExtendedLifetime(window) {} }

    let state = MockState()
    state.focused = false
    let coordinator = makeRepresentable(state: state).makeCoordinator()
    let view = ModexComposerTextView()
    view.delegate = coordinator
    view.frame = CGRect(x: 0, y: 0, width: 320, height: 44)
    window.addSubview(view)
    window.makeKeyAndVisible()

    // User taps the text view directly (UIKit becomes first responder before SwiftUI state catches up).
    _ = view.becomeFirstResponder()
    precondition(view.isFirstResponder)

    // A SwiftUI update runs while `state.focused` is still `false` and `lastParentFocused` is `false`.
    // Focus guard must NOT resign first responder!
    applySync(rep: makeRepresentable(state: state), view: view, coordinator: coordinator)
    await flushMainQueue()
    precondition(
      view.isFirstResponder,
      "Transient focus mismatch resigned first responder during user tap"
    )

    // Once SwiftUI catches up (`focused = true`) and then explicitly dismisses (`focused = false`),
    // it SHOULD resign first responder.
    coordinator.lastParentFocused = true
    state.focused = false
    applySync(rep: makeRepresentable(state: state), view: view, coordinator: coordinator)
    await flushMainQueue()
    precondition(!view.isFirstResponder, "Explicit parent unfocus failed to resign first responder")
  }

  private static func checkExternalDraftMutationsUpdateTextAndCaret() async {
    let state = MockState()
    state.text = ""
    let coordinator = makeRepresentable(state: state).makeCoordinator()
    let view = ModexComposerTextView()
    view.delegate = coordinator
    view.font = .systemFont(ofSize: 16)
    view.textContainerInset = UIEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)

    // External Launchpad starter mutation
    state.text = "请帮我审查：\n"
    applySync(rep: makeRepresentable(state: state), view: view, coordinator: coordinator)
    precondition(view.text == "请帮我审查：\n")
    precondition(view.selectedRange == NSRange(location: 7, length: 0))
    precondition(view.placeholderLabel.isHidden)

    // External clear on send
    state.text = ""
    applySync(rep: makeRepresentable(state: state), view: view, coordinator: coordinator)
    precondition(view.text == "")
    precondition(view.selectedRange == NSRange(location: 0, length: 0))
    precondition(!view.placeholderLabel.isHidden)
    await flushMainQueue()
  }

  /// Exercises `ComposerText`'s exact update logic without needing a full SwiftUI ViewGraph.
  private static func applySync(
    rep: ComposerText,
    view: ModexComposerTextView,
    coordinator: ComposerText.Coordinator
  ) {
    rep.applyUpdate(to: view, coordinator: coordinator)
  }

  private static func flushMainQueue() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
  }
}
