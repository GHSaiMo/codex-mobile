import SwiftUI

// UIKit uses UTF-16 for both the caret and selected text. Keep one selection
// when switching between the classic input bar and the expanded editor.
struct DraftSelection: Equatable {
  var range = NSRange(location: 0, length: 0)
  var marked = false

  struct Trigger: Equatable {
    let files: Bool
    let term: String
    let range: NSRange
  }
  func trigger(in text: String) -> Trigger? {
    guard !marked, range.length == 0, let caret = Range(range, in: text)?.lowerBound else {
      return nil
    }
    let token = text[..<caret].suffix(whileNotWhitespace: 130)
    guard let first = token.first, first == "/" || first == "@",
      token.startIndex == text.startIndex
        || text[text.index(before: token.startIndex)].isWhitespace,
      token.dropFirst().utf8.count <= 128,
      !token.dropFirst().contains(where: { "@\"\\:".contains($0) }),
      !token.dropFirst().hasPrefix("/"), !token.dropFirst().hasPrefix(".")
    else { return nil }
    return Trigger(
      files: first == "@", term: String(token.dropFirst()),
      range: NSRange(token.startIndex..<caret, in: text))
  }

  mutating func insert(
    _ value: String, into text: inout String, replacing target: NSRange? = nil,
    separate: Bool = false
  ) {
    guard !marked else { return }
    let replacement = Range(target ?? range, in: text) ?? text.endIndex..<text.endIndex
    let prefix = text[..<replacement.lowerBound]
    let addition = (separate && prefix.last?.isWhitespace == false ? " " : "") + value
    range = NSRange(location: prefix.utf16.count + addition.utf16.count, length: 0)
    text.replaceSubrange(replacement, with: addition)
  }
}
extension Substring {
  fileprivate func suffix(whileNotWhitespace limit: Int) -> Substring {
    let tail = suffix(limit)
    if let space = tail.lastIndex(where: \.isWhitespace) {
      return tail[tail.index(after: space)...]
    }
    return tail
  }
}

/// TextKit 1 composer UITextView modeled after Multigravity's `DraftAwareUITextView`:
/// explicit `NSLayoutManager` avoids TextKit 2 viewport/selection churn with third-party
/// voice keyboards, native `placeholderLabel` avoids SwiftUI overlay mount/unmount on the
/// first character, and scroll adjustments are always deferred out of `layoutSubviews()`.
class ModexComposerTextView: UITextView {
  private let backingTextStorage: NSTextStorage
  let placeholderLabel = UILabel()
  var onPasteImages: (([UIImage]) -> Void)?
  var isExpandedMode: Bool = false
  var wantsInitialFirstResponder: Bool = false
  private var isTextLayoutDirty: Bool = true
  private var lastEnsuredLayoutBounds: CGSize = .zero
  private var lastEnsuredTextLength: Int = -1
  private var lastSize: CGSize = .zero
  private var lastContentHeight: CGFloat = 0
  private var isZeroOffsetResetScheduled: Bool = false
  private var isCaretScrollScheduled: Bool = false

  init() {
    let storage = NSTextStorage()
    let layoutMgr = NSLayoutManager()
    storage.addLayoutManager(layoutMgr)
    let container = NSTextContainer(
      size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    container.widthTracksTextView = true
    container.heightTracksTextView = false
    container.lineFragmentPadding = 0
    layoutMgr.addTextContainer(container)
    self.backingTextStorage = storage
    super.init(frame: .zero, textContainer: container)

    isScrollEnabled = true
    contentInsetAdjustmentBehavior = .never
    delaysContentTouches = false
    canCancelContentTouches = true
    showsHorizontalScrollIndicator = false
    isDirectionalLockEnabled = false
    clipsToBounds = true
    placeholderLabel.textColor = .tertiaryLabel
    placeholderLabel.numberOfLines = 1
    placeholderLabel.lineBreakMode = .byTruncatingTail
    placeholderLabel.isUserInteractionEnabled = false
    placeholderLabel.isAccessibilityElement = false
    addSubview(placeholderLabel)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var text: String! {
    didSet {
      let shouldHide = !(super.text ?? "").isEmpty
      if placeholderLabel.isHidden != shouldHide {
        placeholderLabel.isHidden = shouldHide
      }
    }
  }

  override var attributedText: NSAttributedString! {
    didSet {
      let shouldHide = (super.attributedText?.length ?? 0) > 0
      if placeholderLabel.isHidden != shouldHide {
        placeholderLabel.isHidden = shouldHide
      }
    }
  }

  func markTextLayoutDirty() {
    isTextLayoutDirty = true
  }

  func updatePlaceholder(text placeholder: String, fontSize: CGFloat) {
    var needsLayout = false
    if placeholderLabel.text != placeholder {
      placeholderLabel.text = placeholder
      needsLayout = true
    }
    if placeholderLabel.font?.pointSize != fontSize {
      placeholderLabel.font = .systemFont(ofSize: fontSize)
      needsLayout = true
    }
    let shouldHide = !(self.text ?? "").isEmpty
    if placeholderLabel.isHidden != shouldHide {
      placeholderLabel.isHidden = shouldHide
      needsLayout = true
    }
    if needsLayout {
      setNeedsLayout()
    }
  }

  func measuredTotalHeight(forWidth width: CGFloat) -> CGFloat {
    let safeWidth = (width.isFinite && width > 40) ? width : (bounds.width > 40 ? bounds.width : 280)
    let currentStr = text ?? ""
    if currentStr.isEmpty {
      let lineH = ceil(font?.lineHeight ?? 20.5)
      return lineH + textContainerInset.top + textContainerInset.bottom
    }
    let fit = sizeThatFits(CGSize(width: safeWidth, height: .greatestFiniteMagnitude))
    return ceil(fit.height)
  }

  override var intrinsicContentSize: CGSize {
    let refWidth = bounds.width > 40 ? bounds.width : 280
    let natural = measuredTotalHeight(forWidth: refWidth)
    if isExpandedMode {
      return CGSize(width: UIView.noIntrinsicMetric, height: natural)
    }
    return CGSize(width: UIView.noIntrinsicMetric, height: min(158, max(44, natural)))
  }

  private func scheduleZeroOffsetResetIfNeeded() {
    guard !isZeroOffsetResetScheduled else { return }
    isZeroOffsetResetScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.isZeroOffsetResetScheduled = false
      guard !self.alwaysBounceVertical,
        abs(self.contentOffset.y) > 0.5,
        !self.isTracking,
        !self.isDragging,
        !self.isDecelerating
      else { return }
      self.setContentOffset(.zero, animated: false)
    }
  }

  func scheduleCaretScrollIfNeeded() {
    guard !isCaretScrollScheduled else { return }
    isCaretScrollScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.isCaretScrollScheduled = false
      self.scrollSelectionToVisibleWithPadding(animated: false)
    }
  }

  func scrollSelectionToVisibleWithPadding(animated: Bool = false) {
    guard bounds.width > 1, bounds.height > 1 else { return }
    let currentStr = text ?? ""
    if currentStr.isEmpty {
      if !alwaysBounceVertical && abs(contentOffset.y) > 0.5
        && !isTracking && !isDragging && !isDecelerating
      {
        setContentOffset(.zero, animated: false)
      }
      return
    }
    guard !isTracking, !isDragging, !isDecelerating else { return }
    layoutManager.ensureLayout(for: textContainer)
    isTextLayoutDirty = false
    lastEnsuredTextLength = textStorage.length
    lastEnsuredLayoutBounds = bounds.size
    guard contentSize.height > bounds.height + 1 else { return }
    let nsLen = (currentStr as NSString).length
    if selectedRange.location >= nsLen && selectedRange.length == 0 {
      let maxOffsetY = max(0, contentSize.height - bounds.height)
      if maxOffsetY > 0.5 && contentOffset.y < maxOffsetY - 1 {
        setContentOffset(CGPoint(x: 0, y: maxOffsetY), animated: animated)
      }
      return
    }
    if let range = selectedTextRange, range.isEmpty {
      let caret = caretRect(for: range.end)
      if !caret.isNull && !caret.isInfinite {
        let padding = min(textContainerInset.bottom, max(0, (bounds.height - caret.height) / 2))
        scrollRectToVisible(caret.insetBy(dx: 0, dy: -padding), animated: animated)
        return
      }
    }
    scrollRangeToVisible(selectedRange)
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    guard window != nil, wantsInitialFirstResponder else { return }
    wantsInitialFirstResponder = false
    DispatchQueue.main.async { [weak self] in
      guard let self, self.window != nil, !self.isFirstResponder else { return }
      self.becomeFirstResponder()
    }
  }

  override func layoutSubviews() {
    if !isScrollEnabled {
      isScrollEnabled = true
    }
    super.layoutSubviews()

    let x = textContainerInset.left
    let y = textContainerInset.top
    let maxW = max(0, bounds.width - textContainerInset.left - textContainerInset.right)
    let lineH = ceil(placeholderLabel.font?.lineHeight ?? font?.lineHeight ?? 20)
    let wantLines = isExpandedMode ? 0 : 1
    if placeholderLabel.numberOfLines != wantLines {
      placeholderLabel.numberOfLines = wantLines
      placeholderLabel.lineBreakMode = isExpandedMode ? .byWordWrapping : .byTruncatingTail
    }
    let placeholderH: CGFloat
    if isExpandedMode && maxW > 0 {
      let maxH = max(lineH, bounds.height - y - textContainerInset.bottom)
      let fit = placeholderLabel.sizeThatFits(CGSize(width: maxW, height: maxH))
      placeholderH = min(maxH, max(lineH, ceil(fit.height)))
    } else {
      placeholderH = lineH
    }
    let targetFrame = CGRect(x: x, y: y, width: maxW, height: placeholderH)
    if placeholderLabel.frame != targetFrame {
      placeholderLabel.frame = targetFrame
    }
    let currentText = text ?? ""
    let shouldHidePlaceholder = !currentText.isEmpty
    if placeholderLabel.isHidden != shouldHidePlaceholder {
      placeholderLabel.isHidden = shouldHidePlaceholder
    }

    if bounds.width > 1 && bounds.height > 1 {
      let overflows: Bool
      if isExpandedMode {
        overflows = true
      } else if currentText.isEmpty {
        isTextLayoutDirty = false
        lastEnsuredTextLength = 0
        lastEnsuredLayoutBounds = bounds.size
        overflows = false
      } else {
        let currentLen = textStorage.length
        let needsEnsureLayout =
          isTextLayoutDirty
          || markedTextRange != nil
          || currentLen != lastEnsuredTextLength
          || abs(bounds.width - lastEnsuredLayoutBounds.width) > 0.5
        if needsEnsureLayout {
          layoutManager.ensureLayout(for: textContainer)
          isTextLayoutDirty = false
          lastEnsuredTextLength = currentLen
          lastEnsuredLayoutBounds = bounds.size
        }
        overflows = contentSize.height > bounds.height + 1.5
      }
      let allowBounce = isExpandedMode || overflows
      if alwaysBounceVertical != allowBounce {
        alwaysBounceVertical = allowBounce
      }
      if showsVerticalScrollIndicator != allowBounce {
        showsVerticalScrollIndicator = allowBounce
      }
      if !allowBounce && abs(contentOffset.y) > 0.5
        && !isTracking && !isDragging && !isDecelerating
      {
        // Never synchronously mutate contentOffset inside layoutSubviews.
        scheduleZeroOffsetResetIfNeeded()
      }
    }

    // Rewrapping can move the caret after a paste or resize. Defer scrolling to the next turn
    // so layoutSubviews never re-enters UIKit/SwiftUI layout or disrupts active marked text.
    guard bounds.size != lastSize || contentSize.height != lastContentHeight else { return }
    lastSize = bounds.size
    lastContentHeight = contentSize.height
    guard isFirstResponder, !isTracking, !isDragging, !isDecelerating,
      markedTextRange == nil, contentSize.height > bounds.height + 1,
      let range = selectedTextRange, range.isEmpty
    else { return }
    scheduleCaretScrollIfNeeded()
  }

  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
    if action == #selector(UIResponderStandardEditActions.paste(_:)),
      onPasteImages != nil,
      UIPasteboard.general.hasImages
    {
      return true
    }
    return super.canPerformAction(action, withSender: sender)
  }

  override func paste(_ sender: Any?) {
    if let onPasteImages,
      UIPasteboard.general.hasImages,
      !UIPasteboard.general.hasStrings
    {
      if let imgs = UIPasteboard.general.images, !imgs.isEmpty {
        onPasteImages(imgs)
        return
      }
      if let img = UIPasteboard.general.image {
        onPasteImages([img])
        return
      }
    }
    super.paste(sender)
  }
}

struct PendingSelection: Equatable {
  let id: UInt64
  let range: NSRange
}

struct ComposerText: UIViewRepresentable {
  // Recheck UIKit at tap time in case an input method has just started composing.
  @MainActor final class Editor {
    weak var view: UITextView?
    var canInsertPrediction: Bool {
      guard let view, view.window != nil, view.isEditable else { return false }
      return !view.hasText && view.markedTextRange == nil
    }
  }
  var editor: Editor? = nil
  @Binding var text: String
  @Binding var selection: DraftSelection
  @Binding var pendingSelection: PendingSelection?
  @Binding var focused: Bool
  let expanded: Bool
  let multiline: Bool
  let placeholder: String
  var trailingInset: CGFloat? = nil
  var onPasteImages: (([UIImage]) -> Void)? = nil

  private var targetFontSize: CGFloat {
    expanded ? 16.5 : 16
  }

  private var targetContainerInset: UIEdgeInsets {
    UIEdgeInsets(
      top: 12,
      left: 16,
      bottom: expanded ? 16 : 12,
      right: trailingInset ?? (!expanded && multiline ? 36 : 16)
    )
  }

  static func clampedRange(_ range: NSRange, utf16Length: Int) -> NSRange {
    let loc = min(max(0, range.location), utf16Length)
    let len = min(max(0, range.length), utf16Length - loc)
    return NSRange(location: loc, length: len)
  }

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeUIView(context: Context) -> ModexComposerTextView {
    let view = ModexComposerTextView()
    editor?.view = view
    view.accessibilityIdentifier = "chat.composer"
    view.accessibilityLabel = placeholder
    view.backgroundColor = .clear
    view.smartDashesType = .no
    view.smartQuotesType = .no
    view.textColor = .label
    view.font = .systemFont(ofSize: targetFontSize)
    view.textContainerInset = targetContainerInset
    view.isExpandedMode = expanded
    view.alwaysBounceVertical = expanded
    view.showsVerticalScrollIndicator = expanded
    view.delegate = context.coordinator
    view.onPasteImages = onPasteImages
    view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    view.setContentHuggingPriority(.defaultLow, for: .vertical)
    view.updatePlaceholder(text: placeholder, fontSize: targetFontSize)

    if !text.isEmpty {
      let nsLen = (text as NSString).length
      let requested = pendingSelection
      let initialRange: NSRange
      if let requested {
        initialRange = Self.clampedRange(requested.range, utf16Length: nsLen)
        context.coordinator.lastAppliedPendingSelectionID = requested.id
      } else if expanded || selection.range.location > 0 || selection.range.length > 0 {
        initialRange = Self.clampedRange(selection.range, utf16Length: nsLen)
      } else {
        initialRange = NSRange(location: nsLen, length: 0)
      }
      context.coordinator.updating = true
      view.text = text
      view.selectedRange = initialRange
      context.coordinator.updating = false
      view.markTextLayoutDirty()
      view.updatePlaceholder(text: placeholder, fontSize: targetFontSize)
      DispatchQueue.main.async { [weak coordinator = context.coordinator] in
        guard let coordinator else { return }
        if let requested, coordinator.owner.pendingSelection?.id == requested.id {
          coordinator.owner.pendingSelection = nil
        }
        let next = DraftSelection(range: initialRange, marked: false)
        if coordinator.owner.selection != next {
          coordinator.owner.selection = next
        }
      }
    }

    if focused {
      context.coordinator.lastParentFocused = true
      DispatchQueue.main.async { [weak view, weak coordinator = context.coordinator] in
        guard let view, let coordinator, coordinator.owner.focused else { return }
        if view.window != nil {
          if !view.isFirstResponder {
            view.becomeFirstResponder()
          }
          view.scrollSelectionToVisibleWithPadding()
        } else {
          view.wantsInitialFirstResponder = true
        }
      }
    }
    return view
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, uiView: ModexComposerTextView, context: Context
  ) -> CGSize? {
    guard let w = proposal.width, w > 0 else { return nil }
    if expanded { return CGSize(width: w, height: max(44, proposal.height ?? 160)) }
    let h = uiView.measuredTotalHeight(forWidth: w)
    // Keep the scrolling text view inside its frame when the keyboard or attachments reduce space.
    let limit = min(158, proposal.height ?? .infinity)
    return CGSize(width: w, height: max(44, min(ceil(h), limit)))
  }

  func updateUIView(_ view: ModexComposerTextView, context: Context) {
    applyUpdate(to: view, coordinator: context.coordinator)
  }

  func applyUpdate(to view: ModexComposerTextView, coordinator delegate: Coordinator) {
    delegate.owner = self
    view.onPasteImages = onPasteImages
    view.isExpandedMode = expanded
    if view.accessibilityLabel != placeholder {
      view.accessibilityLabel = placeholder
    }

    let size = targetFontSize
    view.updatePlaceholder(text: placeholder, fontSize: size)

    if view.markedTextRange == nil {
      if view.font?.pointSize != size {
        view.font = .systemFont(ofSize: size)
        view.markTextLayoutDirty()
        view.setNeedsLayout()
      }
      let inset = targetContainerInset
      if view.textContainerInset != inset {
        view.textContainerInset = inset
        view.markTextLayoutDirty()
        view.setNeedsLayout()
      }

      let currentText = view.text ?? ""
      let freshPending: PendingSelection? = {
        guard let requested = pendingSelection,
          requested.id != delegate.lastAppliedPendingSelectionID
        else { return nil }
        return requested
      }()
      if currentText != text {
        // External programmatic text change (starter card, @/ insert, share, dictation, clear).
        let nsLen = (text as NSString).length
        let targetRange = freshPending.map { Self.clampedRange($0.range, utf16Length: nsLen) }
          ?? NSRange(location: nsLen, length: 0)
        if let freshPending {
          delegate.lastAppliedPendingSelectionID = freshPending.id
        }
        delegate.updating = true
        view.text = text
        view.selectedRange = targetRange
        delegate.updating = false
        view.markTextLayoutDirty()
        view.placeholderLabel.isHidden = !text.isEmpty
        view.invalidateIntrinsicContentSize()
        view.setNeedsLayout()
        DispatchQueue.main.async { [weak view, weak delegate] in
          guard let delegate else { return }
          if let freshPending, delegate.owner.pendingSelection?.id == freshPending.id {
            delegate.owner.pendingSelection = nil
          }
          let next = DraftSelection(range: targetRange, marked: false)
          if delegate.owner.selection != next {
            delegate.owner.selection = next
          }
          view?.scrollSelectionToVisibleWithPadding()
        }
      } else if let freshPending {
        // Explicit programmatic caret jump without changing text.
        // Normal typing / third-party voice input NEVER writes `view.selectedRange`.
        delegate.lastAppliedPendingSelectionID = freshPending.id
        let nsLen = (currentText as NSString).length
        let targetRange = Self.clampedRange(freshPending.range, utf16Length: nsLen)
        if view.selectedRange != targetRange {
          delegate.updating = true
          view.selectedRange = targetRange
          delegate.updating = false
        }
        DispatchQueue.main.async { [weak view, weak delegate] in
          guard let delegate else { return }
          if delegate.owner.pendingSelection?.id == freshPending.id {
            delegate.owner.pendingSelection = nil
          }
          let next = DraftSelection(range: targetRange, marked: false)
          if delegate.owner.selection != next {
            delegate.owner.selection = next
          }
          view?.scrollSelectionToVisibleWithPadding()
        }
      }
    }

    let parentFocused = focused
    let focusChangedFromParent = parentFocused != delegate.lastParentFocused
    delegate.lastParentFocused = parentFocused
    if !parentFocused {
      view.wantsInitialFirstResponder = false
    }

    guard focusChangedFromParent else { return }
    if parentFocused && !view.isFirstResponder {
      DispatchQueue.main.async { [weak view, weak delegate] in
        guard let view, let delegate, delegate.owner.focused else { return }
        if view.window != nil {
          if !view.isFirstResponder {
            view.becomeFirstResponder()
          }
        } else {
          view.wantsInitialFirstResponder = true
        }
      }
    } else if !parentFocused && view.isFirstResponder {
      DispatchQueue.main.async { [weak view, weak delegate] in
        guard let view, let delegate, view.window != nil,
          !delegate.owner.focused, view.isFirstResponder
        else { return }
        view.resignFirstResponder()
      }
    }
  }

  final class Coordinator: NSObject, UITextViewDelegate {
    var owner: ComposerText
    var updating = false
    var lastParentFocused = false
    var lastAppliedPendingSelectionID: UInt64 = 0

    init(_ owner: ComposerText) { self.owner = owner }

    func textViewDidBeginEditing(_ view: UITextView) {
      let marked = view.markedTextRange != nil
      let sel = view.selectedRange
      DispatchQueue.main.async { [weak self, weak view] in
        guard let self, let view, view.isFirstResponder else { return }
        self.lastParentFocused = true
        if !self.owner.focused {
          self.owner.focused = true
        }
        let next = DraftSelection(range: sel, marked: marked)
        if self.owner.selection != next {
          self.owner.selection = next
        }
      }
    }

    func textViewDidEndEditing(_ view: UITextView) {
      DispatchQueue.main.async { [weak self, weak view] in
        guard let self, let view, !view.isFirstResponder else { return }
        self.lastParentFocused = false
        if self.owner.focused {
          self.owner.focused = false
        }
      }
    }

    func textViewDidChange(_ view: UITextView) {
      guard !updating else { return }
      let newText = view.text ?? ""
      if let composerView = view as? ModexComposerTextView {
        composerView.markTextLayoutDirty()
        let shouldHide = !newText.isEmpty
        if composerView.placeholderLabel.isHidden != shouldHide {
          composerView.placeholderLabel.isHidden = shouldHide
        }
      }
      if owner.pendingSelection != nil {
        owner.pendingSelection = nil
      }
      if owner.text != newText {
        owner.text = newText
      }
      let next = DraftSelection(range: view.selectedRange, marked: view.markedTextRange != nil)
      if owner.selection != next {
        owner.selection = next
      }
      view.invalidateIntrinsicContentSize()
      if let composerView = view as? ModexComposerTextView,
        composerView.markedTextRange == nil,
        composerView.contentSize.height > composerView.bounds.height + 1
      {
        composerView.scheduleCaretScrollIfNeeded()
      }
    }

    func textViewDidChangeSelection(_ view: UITextView) {
      guard !updating else { return }
      let marked = view.markedTextRange != nil
      let sel = view.selectedRange
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        let next = DraftSelection(range: sel, marked: marked)
        if self.owner.selection != next {
          self.owner.selection = next
        }
      }
    }
  }
}
