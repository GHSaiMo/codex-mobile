package page.modex.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ShareCardSliceTest {
    @Test
    fun steeredPromptAndPreSteerMultiBubble() {
        val entries =
            listOf(
                ShareCardSliceEntry("t20", "inProgress", 1700L, "u0", "user", "重启了，继续"),
                ShareCardSliceEntry("t20", "inProgress", 1700L, "r1", "reasoning", "checking md84"),
                ShareCardSliceEntry("t20", "inProgress", 1700L, "a1", "assistant", "MD84 正在打包..."),
                ShareCardSliceEntry("t20", "inProgress", 1700L, "cmp1", "compaction", "压缩上下文"),
                ShareCardSliceEntry("t20", "inProgress", 1700L, "act1", "activity", "运行命令"),
                ShareCardSliceEntry("t20", "inProgress", 1700L, "a2", "assistant", "老门东 MD84 已在 win235 和 NAS 各保存一份..."),
                ShareCardSliceEntry("t20", "inProgress", 1700L, "u1", "user", "基于你现在的进度和速度，你估计多久能完成计划的全城建模?"),
                ShareCardSliceEntry("t20", "inProgress", 1700L, "a3", "assistant", "按目前速度，我估计主地标精修并合入全城还要 24-36 小时..."),
            )

        // Post-steer reply must pick steered prompt `u1` (not `u0`).
        val postSteer = ShareCardSliceResolver.resolve(entries, "t20", "a3", "assistant")
        assertEquals(6, postSteer.questionIndex)
        assertEquals(listOf(7), postSteer.replyIndices)

        // Pre-steer reply `a2` must pick `u0` and include BOTH `a1` and `a2`.
        val preSteer = ShareCardSliceResolver.resolve(entries, "t20", "a2", "assistant")
        assertEquals(0, preSteer.questionIndex)
        assertEquals(listOf(2, 5), preSteer.replyIndices)

        // First reply `a1` stops at `a1`.
        val firstReply = ShareCardSliceResolver.resolve(entries, "t20", "a1", "assistant")
        assertEquals(0, firstReply.questionIndex)
        assertEquals(listOf(2), firstReply.replyIndices)
    }

    @Test
    fun steeredPromptWithMultiplePostSteerBubbles() {
        val entries =
            listOf(
                ShareCardSliceEntry("t20", "inProgress", 0L, "u0", "user", "重启了，继续"),
                ShareCardSliceEntry("t20", "inProgress", 0L, "a0", "assistant", "老进展"),
                ShareCardSliceEntry("t20", "inProgress", 0L, "u1", "user", "估计多久完成？"),
                ShareCardSliceEntry("t20", "inProgress", 0L, "a1", "assistant", "我先核对了一下各片区耗时。"),
                ShareCardSliceEntry("t20", "inProgress", 0L, "act1", "activity", "读取文件"),
                ShareCardSliceEntry("t20", "inProgress", 0L, "a2", "assistant", "总计还需要 30-48 小时。"),
                ShareCardSliceEntry("t20", "inProgress", 0L, "a3", "assistant", "后续补充"),
            )

        val res = ShareCardSliceResolver.resolve(entries, "t20", "a2", "assistant")
        assertEquals(2, res.questionIndex)
        assertEquals(listOf(3, 5), res.replyIndices)
    }

    @Test
    fun planAndGeneratedImageIncludedWhileToolsExcluded() {
        val entries =
            listOf(
                ShareCardSliceEntry("t1", itemId = "u1", role = "user", text = "给我画个图并出计划"),
                ShareCardSliceEntry("t1", itemId = "p1", role = "plan", text = "1. 收集数据\n2. 生成图"),
                ShareCardSliceEntry("t1", itemId = "iv1", role = "activity", text = "查看图像", hasImages = true),
                ShareCardSliceEntry("t1", itemId = "ig1", role = "activity", text = "生成图像", hasImages = true),
                ShareCardSliceEntry(
                    "t1",
                    itemId = "igFail",
                    role = "activity",
                    text = "生成图像",
                    hasImages = true,
                    activityFailed = true,
                ),
                ShareCardSliceEntry("t1", itemId = "empty", role = "assistant", text = "   \n  "),
                ShareCardSliceEntry("t1", itemId = "a1", role = "assistant", text = "图已生成完毕。"),
            )

        val res = ShareCardSliceResolver.resolve(entries, "t1", "a1", "assistant")
        assertEquals(0, res.questionIndex)
        assertEquals(listOf(1, 3, 6), res.replyIndices)
    }

    @Test
    fun pendingAsyncQuestionExcludedUnlessTarget() {
        val entries =
            listOf(
                ShareCardSliceEntry("t1", "inProgress", 0L, "u1", "user", "重构部署脚本"),
                ShareCardSliceEntry("t1", "inProgress", 0L, "q1", "assistant", "是否覆盖旧配置？"),
                ShareCardSliceEntry("t1", "inProgress", 0L, "a1", "assistant", "已先准备好草稿。"),
            )

        val res =
            ShareCardSliceResolver.resolve(
                entries,
                "t1",
                "a1",
                "assistant",
                pendingQuestionItemIDsByTurn = mapOf("t1" to setOf("q1")),
            )
        assertEquals(0, res.questionIndex)
        assertEquals(listOf(2), res.replyIndices)
    }

    @Test
    fun autonomousTurnDoesNotLeakPreviousTurnQA() {
        val entries =
            listOf(
                ShareCardSliceEntry("t1", itemId = "u1", role = "user", text = "前一轮无关问题"),
                ShareCardSliceEntry("t1", itemId = "a1", role = "assistant", text = "前一轮回答"),
                ShareCardSliceEntry("t2", itemId = "a2", role = "assistant", text = "定时巡检第一段"),
                ShareCardSliceEntry("t2", itemId = "a3", role = "assistant", text = "定时巡检总结"),
            )

        val res = ShareCardSliceResolver.resolve(entries, "t2", "a3", "assistant")
        assertNull(res.questionIndex)
        assertEquals(listOf(2, 3), res.replyIndices)
    }

    @Test
    fun crossTurnUnansweredPromptAttributedCleanly() {
        val entries =
            listOf(
                ShareCardSliceEntry("t1", itemId = "u1", role = "user", text = "只发了提问没有回复的轮次"),
                ShareCardSliceEntry("t2", itemId = "a1", role = "assistant", text = "下一轮直接回复第一段"),
                ShareCardSliceEntry("t2", itemId = "a2", role = "assistant", text = "下一轮直接回复第二段"),
            )

        val res = ShareCardSliceResolver.resolve(entries, "t2", "a2", "assistant")
        assertEquals(0, res.questionIndex)
        assertEquals(listOf(1, 2), res.replyIndices)
    }

    @Test
    fun userBubbleShareHasNoQuestionHeader() {
        val entries =
            listOf(
                ShareCardSliceEntry("t1", itemId = "u1", role = "user", text = "用户自己的长提问"),
                ShareCardSliceEntry("t1", itemId = "a1", role = "assistant", text = "回复"),
            )

        val res = ShareCardSliceResolver.resolve(entries, "t1", "u1", "user")
        assertNull(res.questionIndex)
        assertEquals(listOf(0), res.replyIndices)
    }

    @Test
    fun duplicateItemIdUsesExplicitTurnId() {
        val entries =
            listOf(
                ShareCardSliceEntry("t1", itemId = "u", role = "user", text = "第一轮提问"),
                ShareCardSliceEntry("t1", itemId = "msg-1", role = "assistant", text = "第一轮回复"),
                ShareCardSliceEntry("t2", itemId = "u", role = "user", text = "第二轮提问"),
                ShareCardSliceEntry("t2", itemId = "msg-1", role = "assistant", text = "第二轮回复"),
            )

        val res1 = ShareCardSliceResolver.resolve(entries, "t1", "msg-1", "assistant")
        assertEquals(0, res1.questionIndex)
        assertEquals(listOf(1), res1.replyIndices)

        val res2 = ShareCardSliceResolver.resolve(entries, "t2", "msg-1", "assistant")
        assertEquals(2, res2.questionIndex)
        assertEquals(listOf(3), res2.replyIndices)
    }

    @Test
    fun photoOnlyUserPromptRecognized() {
        val entries =
            listOf(
                ShareCardSliceEntry("t1", itemId = "u1", role = "user", text = "", hasImages = true),
                ShareCardSliceEntry("t1", itemId = "a1", role = "assistant", text = "这张图显示..."),
            )

        val res = ShareCardSliceResolver.resolve(entries, "t1", "a1", "assistant")
        assertEquals(0, res.questionIndex)
        assertEquals(listOf(1), res.replyIndices)
    }
}
