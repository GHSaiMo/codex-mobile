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

struct ComposerText: UIViewRepresentable {
  @Binding var text: String
  @Binding var selection: DraftSelection
  @Binding var focused: Bool
  let expanded: Bool
  let multiline: Bool
  let placeholder: String
  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeUIView(context: Context) -> UITextView {
    let view = UITextView()
    view.accessibilityIdentifier = "chat.composer"
    view.backgroundColor = .clear
    view.autocorrectionType = .no
    view.autocapitalizationType = .none
    view.smartDashesType = .no
    view.smartQuotesType = .no
    view.textContainer.lineFragmentPadding = 0
    view.textColor = .label
    view.delegate = context.coordinator
    view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return view
  }
  func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
    guard let w = proposal.width, w > 0 else { return nil }
    if expanded { return CGSize(width: w, height: max(44, proposal.height ?? 160)) }
    let h = uiView.sizeThatFits(CGSize(width: w, height: CGFloat.greatestFiniteMagnitude)).height
    return CGSize(width: w, height: min(158, max(44, ceil(h))))
  }
  func updateUIView(_ view: UITextView, context: Context) {
    let delegate = context.coordinator
    delegate.owner = self
    delegate.updating = true
    defer { delegate.updating = false }
    view.accessibilityLabel = placeholder
    if view.markedTextRange == nil {
      let size: CGFloat = expanded ? 16.5 : 16
      if view.font?.pointSize != size { view.font = .systemFont(ofSize: size) }
      view.textContainerInset = UIEdgeInsets(
        top: 12, left: 16, bottom: expanded ? 16 : 12, right: !expanded && multiline ? 36 : 16)
      if view.text != text { view.text = text }
      if view.selectedRange != selection.range, Range(selection.range, in: text) != nil {
        view.selectedRange = selection.range
        view.scrollRangeToVisible(selection.range)
      }
    }
    guard focused != view.isFirstResponder else { return }
    DispatchQueue.main.async { [weak view, weak delegate] in
      guard let view, let delegate, view.window != nil else { return }
      if delegate.owner.focused { view.becomeFirstResponder() } else { view.resignFirstResponder() }
    }
  }
  final class Coordinator: NSObject, UITextViewDelegate {
    var owner: ComposerText
    var updating = false
    init(_ owner: ComposerText) { self.owner = owner }
    func textViewDidBeginEditing(_ view: UITextView) { owner.focused = true }
    func textViewDidEndEditing(_ view: UITextView) { owner.focused = false }
    func textViewDidChange(_ view: UITextView) {
      guard !updating else { return }
      owner.text = view.text
      textViewDidChangeSelection(view)
      view.invalidateIntrinsicContentSize()
    }
    func textViewDidChangeSelection(_ view: UITextView) {
      guard !updating, view.text == owner.text else { return }
      let next = DraftSelection(range: view.selectedRange, marked: view.markedTextRange != nil)
      if owner.selection != next { owner.selection = next }
    }
  }
}
