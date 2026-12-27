import Foundation

/// Pure transcript-slice model used by `MessageShareCard` so selection logic
/// can be verified offline without SwiftUI/UIKit dependencies.
struct ShareCardSliceEntry: Equatable, Sendable {
  let turnId: String
  let turnStatus: String
  let turnStartedAt: Int
  let itemId: String
  let role: String
  let text: String
  let hasImages: Bool
  let activityFailed: Bool

  init(
    turnId: String,
    turnStatus: String = "completed",
    turnStartedAt: Int = 0,
    itemId: String,
    role: String,
    text: String,
    hasImages: Bool = false,
    activityFailed: Bool = false
  ) {
    self.turnId = turnId
    self.turnStatus = turnStatus
    self.turnStartedAt = turnStartedAt
    self.itemId = itemId
    self.role = role
    self.text = text
    self.hasImages = hasImages
    self.activityFailed = activityFailed
  }
}

struct ShareCardResolvedIndices: Equatable, Sendable {
  let targetIndex: Int?
  let questionIndex: Int?
  let replyIndices: [Int]
}

enum ShareCardSliceResolver {
  static func isGeneratedImageActivity(_ entry: ShareCardSliceEntry) -> Bool {
    entry.role == "activity"
      && entry.text == "生成图像"
      && entry.hasImages
      && !entry.activityFailed
  }

  static func isVisibleReplyBubble(_ entry: ShareCardSliceEntry) -> Bool {
    if entry.role == "assistant" || entry.role == "plan" {
      return !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || entry.hasImages
    }
    return isGeneratedImageActivity(entry)
  }

  static func hasUserContent(_ entry: ShareCardSliceEntry) -> Bool {
    entry.role == "user"
      && (!entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || entry.hasImages)
  }

  /// Resolves the nearest preceding user prompt and every visible reply bubble
  /// from that prompt up to and including the tapped item.
  ///
  /// - Supports mid-turn steered user prompts inside long-running turns instead
  ///   of always picking `turn.items.first(where: { $0.role == "user" })`.
  /// - Never leaks an unrelated earlier turn's prompt when the current turn has
  ///   no user bubble and the previous turn already contains assistant replies.
  static func resolve(
    entries: [ShareCardSliceEntry],
    targetTurnId: String?,
    targetItemId: String,
    targetRole: String,
    pendingQuestionItemIDsByTurn: [String: Set<String>] = [:]
  ) -> ShareCardResolvedIndices {
    let targetIndex: Int? = {
      if let targetTurnId, !targetTurnId.isEmpty,
        let exact = entries.lastIndex(where: { $0.turnId == targetTurnId && $0.itemId == targetItemId })
      {
        return exact
      }
      return entries.lastIndex(where: { $0.itemId == targetItemId })
    }()

    guard let targetIdx = targetIndex else {
      return ShareCardResolvedIndices(targetIndex: nil, questionIndex: nil, replyIndices: [])
    }

    let target = entries[targetIdx]
    if target.role == "user" || targetRole == "user" {
      return ShareCardResolvedIndices(
        targetIndex: targetIdx,
        questionIndex: nil,
        replyIndices: [targetIdx]
      )
    }

    let turnStartIdx = entries.firstIndex(where: { $0.turnId == target.turnId }) ?? targetIdx

    // 1. Search backwards within the target turn first to find the nearest
    // preceding user prompt (handles both leading prompts and mid-turn steers).
    var questionBoundaryIdx: Int? = nil
    var questionIdx: Int? = nil
    if targetIdx > turnStartIdx {
      for idx in stride(from: targetIdx - 1, through: turnStartIdx, by: -1) {
        let candidate = entries[idx]
        if candidate.role == "user" {
          questionBoundaryIdx = idx
          questionIdx = hasUserContent(candidate) ? idx : nil
          break
        }
      }
    }

    // 2. If the target turn has no user bubble before `target`, check across
    // the immediately preceding items only while no prior assistant/plan reply
    // sits in between (avoids attaching an unrelated earlier Q&A turn).
    if questionBoundaryIdx == nil && turnStartIdx > 0 {
      for idx in stride(from: turnStartIdx - 1, through: 0, by: -1) {
        let candidate = entries[idx]
        if candidate.role == "user" {
          questionBoundaryIdx = idx
          questionIdx = hasUserContent(candidate) ? idx : nil
          break
        }
        if candidate.role == "assistant" || candidate.role == "plan" {
          break
        }
      }
    }

    let rangeStart = questionBoundaryIdx.map { $0 + 1 } ?? turnStartIdx
    var replyIndices: [Int] = []
    if rangeStart <= targetIdx {
      for idx in rangeStart...targetIdx {
        let entry = entries[idx]
        if idx == targetIdx {
          replyIndices.append(idx)
          continue
        }
        if entry.turnStatus == "inProgress",
          entry.role == "assistant",
          pendingQuestionItemIDsByTurn[entry.turnId]?.contains(entry.itemId) == true
        {
          continue
        }
        if isVisibleReplyBubble(entry) {
          replyIndices.append(idx)
        }
      }
    }

    return ShareCardResolvedIndices(
      targetIndex: targetIdx,
      questionIndex: questionIdx,
      replyIndices: replyIndices.isEmpty ? [targetIdx] : replyIndices
    )
  }
}
