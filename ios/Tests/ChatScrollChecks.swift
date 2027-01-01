// Build with ChatScrollController.swift for the iOS Simulator and run via simctl spawn.
import UIKit

@main
@MainActor
struct ChatScrollChecks {
  static func main() async {
    checkTranscriptLayout()
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
    defer { withExtendedLifetime(window) {} }
    let scroll = UIScrollView(frame: window.bounds)
    window.addSubview(scroll)
    scroll.contentInsetAdjustmentBehavior = .never
    scroll.contentInset.bottom = 20
    scroll.contentSize = CGSize(width: 390, height: 3000)
    let hud = ModexScrollHUD()
    let pinner = ModexScrollPinner.Coordinator(
      hud: hud, orderedTurnIDs: ["last"], isPaging: false, isExpanded: false,
      onUserInterruptFollow: { preconditionFailure("Layout interrupted follow") })
    pinner.attach(to: scroll)
    defer { pinner.detach() }

    // Lazy rows shrink, then SwiftUI restores the old offset without a new size event.
    let oldBottom = scroll.contentOffset.y
    precondition(oldBottom == 2420)
    scroll.contentSize.height = 1500
    scroll.contentOffset.y = oldBottom
    await finishLayout()
    precondition(scroll.contentOffset.y == 920 && hud.isNearBottom)

    // A transient overshoot can resolve before the deferred correction runs.
    scroll.contentOffset.y = oldBottom
    scroll.contentOffset.y = 350
    await finishLayout()
    precondition(scroll.contentOffset.y == 350 && !hud.isNearBottom)
    scroll.contentOffset.y = 920
    scroll.contentOffset.y = 350
    await finishLayout()
    precondition(!hud.isNearBottom)

    // A resize in the same pass must take precedence over a transient overshoot.
    scroll.contentOffset.y = oldBottom
    scroll.bounds.size.height = 500
    scroll.contentOffset.y = 350
    await finishLayout()
    precondition(scroll.contentOffset.y == 1020)

    // Changing modes between the offset notification and the next run loop wins.
    for suspend in [
      { hud.enterUserBrowsing() }, { hud.isUserDragging = true },
      { pinner.isPaging = true }, { pinner.isExpanded = true }, { pinner.detach() },
    ] {
      hud.enterFollowingBottom()
      hud.isUserDragging = false
      pinner.isPaging = false
      pinner.isExpanded = false
      scroll.contentOffset.y = 1020
      scroll.contentOffset.y = oldBottom
      suspend()
      await finishLayout()
      precondition(scroll.contentOffset.y == oldBottom)
    }
    print("Chat scroll checks passed")
  }

  private static func checkTranscriptLayout() {
    func split(_ turnIDs: [String]) -> Int {
      ModexTranscriptLayout.eagerStart(in: turnIDs, turnID: { $0 })
    }

    precondition(split([]) == 0)
    precondition(split(["a", "a", "a", "b", "b", "b"]) == 0)
    // A running turn has a prompt and status before the first reply arrives.
    // Starting the reply must not move a tall prior message between stacks.
    let history = Array(repeating: "previous", count: 12)
    precondition(split(history + ["live", "live"]) == history.count)
    precondition(split(history + ["live", "live", "live"]) == history.count)
    precondition(split(history + ["live"]) == history.count)
    precondition(split(history + Array(repeating: "live", count: 10)) == history.count + 4)
  }

  private static func finishLayout() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
  }
}
