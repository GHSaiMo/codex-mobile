package page.modex.app

/**
 * Pure transcript-slice model used by `ReplyCard` so question matching and
 * multi-bubble selection can be unit-tested offline on the JVM.
 */
data class ShareCardSliceEntry(
    val turnId: String,
    val turnStatus: String = "completed",
    val turnStartedAt: Long = 0L,
    val itemId: String,
    val role: String,
    val text: String,
    val hasImages: Boolean = false,
    val activityFailed: Boolean = false,
)

data class ShareCardResolvedIndices(
    val targetIndex: Int?,
    val questionIndex: Int?,
    val replyIndices: List<Int>,
)

object ShareCardSliceResolver {
    fun isGeneratedImageActivity(entry: ShareCardSliceEntry): Boolean =
        entry.role == "activity" &&
            entry.text == "生成图像" &&
            entry.hasImages &&
            !entry.activityFailed

    fun isVisibleReplyBubble(entry: ShareCardSliceEntry): Boolean {
        if (entry.role == "assistant" || entry.role == "plan") {
            return entry.text.isNotBlank() || entry.hasImages
        }
        return isGeneratedImageActivity(entry)
    }

    fun hasUserContent(entry: ShareCardSliceEntry): Boolean =
        entry.role == "user" && (entry.text.isNotBlank() || entry.hasImages)

    /**
     * Resolves the nearest preceding user prompt and every visible reply bubble
     * strictly after that prompt up to and including the tapped item.
     *
     * - Supports mid-turn steered user prompts inside long-running turns instead
     *   of always picking `turn.items.firstOrNull { role == "user" }`.
     * - Never leaks an unrelated earlier turn's prompt when the current turn has
     *   no user bubble and the previous turn already contains assistant replies.
     */
    fun resolve(
        entries: List<ShareCardSliceEntry>,
        targetTurnId: String?,
        targetItemId: String,
        targetRole: String,
        pendingQuestionItemIDsByTurn: Map<String, Set<String>> = emptyMap(),
    ): ShareCardResolvedIndices {
        val targetIdx =
            if (!targetTurnId.isNullOrEmpty()) {
                entries.indexOfLast { it.turnId == targetTurnId && it.itemId == targetItemId }
                    .takeIf { it >= 0 }
                    ?: entries.indexOfLast { it.itemId == targetItemId }.takeIf { it >= 0 }
            } else {
                entries.indexOfLast { it.itemId == targetItemId }.takeIf { it >= 0 }
            }

        if (targetIdx == null) {
            return ShareCardResolvedIndices(
                targetIndex = null,
                questionIndex = null,
                replyIndices = emptyList(),
            )
        }

        val target = entries[targetIdx]
        if (target.role == "user" || targetRole == "user") {
            return ShareCardResolvedIndices(
                targetIndex = targetIdx,
                questionIndex = null,
                replyIndices = listOf(targetIdx),
            )
        }

        val turnStartIdx =
            entries.indexOfFirst { it.turnId == target.turnId }.takeIf { it >= 0 } ?: targetIdx

        // 1. Search backwards within the target turn first (handles both leading prompts and steers).
        var questionBoundaryIdx: Int? = null
        var questionIdx: Int? = null
        for (idx in (targetIdx - 1) downTo turnStartIdx) {
            val candidate = entries[idx]
            if (candidate.role == "user") {
                questionBoundaryIdx = idx
                questionIdx = if (hasUserContent(candidate)) idx else null
                break
            }
        }

        // 2. If the target turn has no user bubble before `target`, check across immediately
        // preceding items only while no prior assistant/plan reply sits in between.
        if (questionBoundaryIdx == null && turnStartIdx > 0) {
            for (idx in (turnStartIdx - 1) downTo 0) {
                val candidate = entries[idx]
                if (candidate.role == "user") {
                    questionBoundaryIdx = idx
                    questionIdx = if (hasUserContent(candidate)) idx else null
                    break
                }
                if (candidate.role == "assistant" || candidate.role == "plan") {
                    break
                }
            }
        }

        val rangeStart = if (questionBoundaryIdx != null) questionBoundaryIdx + 1 else turnStartIdx
        val replyIndices = mutableListOf<Int>()
        for (idx in rangeStart..targetIdx) {
            val entry = entries[idx]
            if (idx == targetIdx) {
                replyIndices.add(idx)
                continue
            }
            if (
                entry.turnStatus == "inProgress" &&
                    entry.role == "assistant" &&
                    pendingQuestionItemIDsByTurn[entry.turnId]?.contains(entry.itemId) == true
            ) {
                continue
            }
            if (isVisibleReplyBubble(entry)) {
                replyIndices.add(idx)
            }
        }

        return ShareCardResolvedIndices(
            targetIndex = targetIdx,
            questionIndex = questionIdx,
            replyIndices = replyIndices.ifEmpty { listOf(targetIdx) },
        )
    }
}
