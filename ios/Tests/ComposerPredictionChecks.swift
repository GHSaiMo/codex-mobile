// Offline checks. Build with ios/CodexMobile/ComposerPrediction.swift.
import Foundation

@main
struct ComposerPredictionChecks {
  @MainActor
  static func main() {
    typealias Offer = ComposerPrediction
    let latest = Offer.Key(deviceID: "host", threadID: "thread", turnID: "one")
    let text = "试试  👩🏽‍💻\ne\u{301}，é。"

    func receive(_ current: Offer?, _ value: String?, for key: Offer.Key) -> Offer? {
      Offer.update(
        current, latest: key, threadID: key.threadID, turnID: key.turnID, suggestion: value)
    }

    let first = receive(nil, text, for: latest)!
    precondition(first.available && first.text.utf8.elementsEqual(text.utf8))
    precondition(receive(first, text, for: latest)?.id == first.id)

    // Late events must neither inject text nor retract another turn's suggestion.
    for (thread, turn) in [("other", "one"), ("thread", "old"), ("", "")] {
      precondition(
        Offer.update(nil, latest: latest, threadID: thread, turnID: turn, suggestion: text) == nil)
      precondition(
        Offer.update(first, latest: latest, threadID: thread, turnID: turn, suggestion: "")?.id
          == first.id)
    }

    // Both accepting and closing consume this offer, even on a reopened stream.
    first.dismiss()
    precondition(!first.available && receive(nil, text, for: latest) == nil)
    let otherHost = Offer.Key(deviceID: "host2", threadID: "thread", turnID: "one")
    precondition(receive(nil, text, for: otherHost) != nil)

    let next = Offer.Key(deviceID: "host", threadID: "thread", turnID: "two")
    let second = receive(nil, text, for: next)!
    // Disconnecting withdraws the text without recording a tap on ×.
    let withdrawn = receive(second, "", for: next)
    precondition(withdrawn == nil)
    precondition(receive(withdrawn, "", for: next) == nil)
    precondition(Offer.update(withdrawn, latest: next, threadID: "other", turnID: "two",
                              suggestion: text) == nil)
    var restored = receive(withdrawn, text, for: next)!
    precondition(restored.id != second.id && restored.text.utf8.elementsEqual(text.utf8))
    for _ in 0..<5 {
      let previous = restored.id
      restored = receive(nil, text, for: next)!
      precondition(restored.available && restored.id != previous)
    }
    restored.dismiss()
    precondition(receive(nil, "", for: next) == nil && receive(nil, text, for: next) == nil)

    let conflict = Offer.Key(deviceID: "host", threadID: "thread", turnID: "three")
    let third = receive(nil, text, for: conflict)!
    let normalized = text.precomposedStringWithCanonicalMapping
    precondition(text == normalized && !text.utf8.elementsEqual(normalized.utf8))
    precondition(receive(third, normalized, for: conflict) == nil && !third.available)

    let limit = String(repeating: "🌌", count: 2048)
    for (index, invalid) in [nil, " \n", limit + "x"].enumerated() {
      let key = Offer.Key(deviceID: "host", threadID: "thread", turnID: "limit-\(index)")
      let valid = receive(nil, limit, for: key)!
      precondition(receive(valid, invalid, for: key) == nil && !valid.available)
    }
    print("Composer prediction checks passed")
  }
}
