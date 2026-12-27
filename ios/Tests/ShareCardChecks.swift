// Offline checks for MessageShareCard slice resolution (steered prompts, multi-bubble replies,
// plan bubbles, pending async questions, cross-turn isolation, and user-bubble sharing).
// Build & run with ShareCardSlice.swift.
import Foundation

@main
struct ShareCardChecks {
  static func main() {
    checkSteeredPromptAndPreSteerMultiBubble()
    checkSteeredPromptWithMultiplePostSteerBubbles()
    checkPlanAndGeneratedImageInclusionAndToolExclusion()
    checkPendingAsyncQuestionExcludedUnlessTarget()
    checkAutonomousTurnDoesNotLeakPreviousTurnQA()
    checkCrossTurnUnansweredPromptAttribution()
    checkUserBubbleShareHasNoQuestionHeader()
    checkDuplicateItemIDUsesExplicitTurnID()
    checkPhotoOnlyUserPromptRecognized()
    print("ShareCard checks passed")
  }

  /// Exact reproduction of the reported long-running persistent turn:
  /// Turn 20 starts with "重启了，继续", outputs multiple commentary bubbles + compaction,
  /// then user steers with a new question and assistant replies.
  static func checkSteeredPromptAndPreSteerMultiBubble() {
    let entries: [ShareCardSliceEntry] = [
      .init(turnId: "t20", turnStatus: "inProgress", turnStartedAt: 1700, itemId: "u0", role: "user", text: "重启了，继续"),
      .init(turnId: "t20", turnStatus: "inProgress", turnStartedAt: 1700, itemId: "r1", role: "reasoning", text: "checking md84"),
      .init(turnId: "t20", turnStatus: "inProgress", turnStartedAt: 1700, itemId: "a1", role: "assistant", text: "MD84 正在打包..."),
      .init(turnId: "t20", turnStatus: "inProgress", turnStartedAt: 1700, itemId: "cmp1", role: "compaction", text: "压缩上下文"),
      .init(turnId: "t20", turnStatus: "inProgress", turnStartedAt: 1700, itemId: "act1", role: "activity", text: "运行命令"),
      .init(turnId: "t20", turnStatus: "inProgress", turnStartedAt: 1700, itemId: "a2", role: "assistant", text: "老门东 MD84 已在 win235 和 NAS 各保存一份..."),
      .init(turnId: "t20", turnStatus: "inProgress", turnStartedAt: 1700, itemId: "u1", role: "user", text: "基于你现在的进度和速度，你估计多久能完成计划的全城建模?"),
      .init(turnId: "t20", turnStatus: "inProgress", turnStartedAt: 1700, itemId: "a3", role: "assistant", text: "按目前速度，我估计主地标精修并合入全城还要 24-36 小时..."),
    ]

    // 1. Sharing the post-steer reply `a3` must pick steered question `u1` (NOT `u0`).
    let postSteer = ShareCardSliceResolver.resolve(
      entries: entries, targetTurnId: "t20", targetItemId: "a3", targetRole: "assistant")
    precondition(postSteer.questionIndex == 6)
    precondition(postSteer.replyIndices == [7])

    // 2. Sharing the pre-steer reply `a2` must pick `u0` and include BOTH `a1` and `a2`
    //    while skipping reasoning, compaction, and tool activities.
    let preSteer = ShareCardSliceResolver.resolve(
      entries: entries, targetTurnId: "t20", targetItemId: "a2", targetRole: "assistant")
    precondition(preSteer.questionIndex == 0)
    precondition(preSteer.replyIndices == [2, 5])

    // 3. Sharing the first reply `a1` stops at `a1` (does not include `a2`).
    let firstReply = ShareCardSliceResolver.resolve(
      entries: entries, targetTurnId: "t20", targetItemId: "a1", targetRole: "assistant")
    precondition(firstReply.questionIndex == 0)
    precondition(firstReply.replyIndices == [2])
  }

  static func checkSteeredPromptWithMultiplePostSteerBubbles() {
    let entries: [ShareCardSliceEntry] = [
      .init(turnId: "t20", turnStatus: "inProgress", itemId: "u0", role: "user", text: "重启了，继续"),
      .init(turnId: "t20", turnStatus: "inProgress", itemId: "a0", role: "assistant", text: "老进展"),
      .init(turnId: "t20", turnStatus: "inProgress", itemId: "u1", role: "user", text: "估计多久完成？"),
      .init(turnId: "t20", turnStatus: "inProgress", itemId: "a1", role: "assistant", text: "我先核对了一下各片区耗时。"),
      .init(turnId: "t20", turnStatus: "inProgress", itemId: "act1", role: "activity", text: "读取文件"),
      .init(turnId: "t20", turnStatus: "inProgress", itemId: "a2", role: "assistant", text: "总计还需要 30-48 小时。"),
      .init(turnId: "t20", turnStatus: "inProgress", itemId: "a3", role: "assistant", text: "后续补充"),
    ]

    let res = ShareCardSliceResolver.resolve(
      entries: entries, targetTurnId: "t20", targetItemId: "a2", targetRole: "assistant")
    precondition(res.questionIndex == 2)
    precondition(res.replyIndices == [3, 5])
  }

  static func checkPlanAndGeneratedImageInclusionAndToolExclusion() {
    let entries: [ShareCardSliceEntry] = [
      .init(turnId: "t1", itemId: "u1", role: "user", text: "给我画个图并出计划"),
      .init(turnId: "t1", itemId: "p1", role: "plan", text: "1. 收集数据\n2. 生成图"),
      .init(turnId: "t1", itemId: "iv1", role: "activity", text: "查看图像", hasImages: true),
      .init(turnId: "t1", itemId: "ig1", role: "activity", text: "生成图像", hasImages: true),
      .init(turnId: "t1", itemId: "igFail", role: "activity", text: "生成图像", hasImages: true, activityFailed: true),
      .init(turnId: "t1", itemId: "empty", role: "assistant", text: "   \n  "),
      .init(turnId: "t1", itemId: "a1", role: "assistant", text: "图已生成完毕。"),
    ]

    let res = ShareCardSliceResolver.resolve(
      entries: entries, targetTurnId: "t1", targetItemId: "a1", targetRole: "assistant")
    precondition(res.questionIndex == 0)
    // Includes plan `p1` (1), generated image `ig1` (3), and final assistant `a1` (6).
    // Excludes imageView `iv1` (2), failed imageGeneration `igFail` (4), and whitespace-only `empty` (5).
    precondition(res.replyIndices == [1, 3, 6])
  }

  static func checkPendingAsyncQuestionExcludedUnlessTarget() {
    let entries: [ShareCardSliceEntry] = [
      .init(turnId: "t1", turnStatus: "inProgress", itemId: "u1", role: "user", text: "重构部署脚本"),
      .init(turnId: "t1", turnStatus: "inProgress", itemId: "q1", role: "assistant", text: "是否覆盖旧配置？"),
      .init(turnId: "t1", turnStatus: "inProgress", itemId: "a1", role: "assistant", text: "已先准备好草稿。"),
    ]

    let res = ShareCardSliceResolver.resolve(
      entries: entries,
      targetTurnId: "t1",
      targetItemId: "a1",
      targetRole: "assistant",
      pendingQuestionItemIDsByTurn: ["t1": ["q1"]]
    )
    precondition(res.questionIndex == 0)
    precondition(res.replyIndices == [2])
  }

  static func checkAutonomousTurnDoesNotLeakPreviousTurnQA() {
    let entries: [ShareCardSliceEntry] = [
      .init(turnId: "t1", itemId: "u1", role: "user", text: "前一轮无关问题"),
      .init(turnId: "t1", itemId: "a1", role: "assistant", text: "前一轮回答"),
      .init(turnId: "t2", itemId: "a2", role: "assistant", text: "定时巡检第一段"),
      .init(turnId: "t2", itemId: "a3", role: "assistant", text: "定时巡检总结"),
    ]

    let res = ShareCardSliceResolver.resolve(
      entries: entries, targetTurnId: "t2", targetItemId: "a3", targetRole: "assistant")
    precondition(res.questionIndex == nil)
    precondition(res.replyIndices == [2, 3])
  }

  static func checkCrossTurnUnansweredPromptAttribution() {
    let entries: [ShareCardSliceEntry] = [
      .init(turnId: "t1", itemId: "u1", role: "user", text: "只发了提问没有回复的轮次"),
      .init(turnId: "t2", itemId: "a1", role: "assistant", text: "下一轮直接回复第一段"),
      .init(turnId: "t2", itemId: "a2", role: "assistant", text: "下一轮直接回复第二段"),
    ]

    let res = ShareCardSliceResolver.resolve(
      entries: entries, targetTurnId: "t2", targetItemId: "a2", targetRole: "assistant")
    precondition(res.questionIndex == 0)
    precondition(res.replyIndices == [1, 2])
  }

  static func checkUserBubbleShareHasNoQuestionHeader() {
    let entries: [ShareCardSliceEntry] = [
      .init(turnId: "t1", itemId: "u1", role: "user", text: "用户自己的长提问"),
      .init(turnId: "t1", itemId: "a1", role: "assistant", text: "回复"),
    ]

    let res = ShareCardSliceResolver.resolve(
      entries: entries, targetTurnId: "t1", targetItemId: "u1", targetRole: "user")
    precondition(res.questionIndex == nil)
    precondition(res.replyIndices == [0])
  }

  static func checkDuplicateItemIDUsesExplicitTurnID() {
    let entries: [ShareCardSliceEntry] = [
      .init(turnId: "t1", itemId: "u", role: "user", text: "第一轮提问"),
      .init(turnId: "t1", itemId: "msg-1", role: "assistant", text: "第一轮回复"),
      .init(turnId: "t2", itemId: "u", role: "user", text: "第二轮提问"),
      .init(turnId: "t2", itemId: "msg-1", role: "assistant", text: "第二轮回复"),
    ]

    let res1 = ShareCardSliceResolver.resolve(
      entries: entries, targetTurnId: "t1", targetItemId: "msg-1", targetRole: "assistant")
    precondition(res1.questionIndex == 0)
    precondition(res1.replyIndices == [1])

    let res2 = ShareCardSliceResolver.resolve(
      entries: entries, targetTurnId: "t2", targetItemId: "msg-1", targetRole: "assistant")
    precondition(res2.questionIndex == 2)
    precondition(res2.replyIndices == [3])
  }

  static func checkPhotoOnlyUserPromptRecognized() {
    let entries: [ShareCardSliceEntry] = [
      .init(turnId: "t1", itemId: "u1", role: "user", text: "", hasImages: true),
      .init(turnId: "t1", itemId: "a1", role: "assistant", text: "这张图显示..."),
    ]

    let res = ShareCardSliceResolver.resolve(
      entries: entries, targetTurnId: "t1", targetItemId: "a1", targetRole: "assistant")
    precondition(res.questionIndex == 0)
    precondition(res.replyIndices == [1])
  }
}
