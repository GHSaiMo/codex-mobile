package page.modex.app

/**
 * An event stream always starts with an authoritative snapshot. Subsequent turn events can contain
 * only a subset of items. Match on both turn and item IDs.
 */
data class Turn(
    val id: String,
    val status: String,
    val startedAt: Long,
    val items: List<Obj>,
    val errorKind: String = "",
    val hasMoreItems: Boolean = false,
    val itemsCursor: String = "",
) {
    val live
        get() = status == "inProgress"

    // Parallel views can complete out of order. A sync anchored at the last
    // item could skip the reference for an earlier, still pending view.
    val hasPendingImageView
        get() = live && items.any {
            it.str("role") == "activity" &&
                it.str("text") in setOf("查看图像", "生成图像") &&
                it["images"].rows().isEmpty()
        }

    val prompt
        get() = items.firstOrNull { it.str("role") == "user" }?.str("text").orEmpty()

    val reply
        get() =
            items.lastOrNull { it.str("role") in setOf("assistant", "plan") }?.str("text").orEmpty()

    fun toObj(): Obj =
        fields(
            "id" to id,
            "status" to status,
            "startedAt" to startedAt,
            "items" to items,
            "errorKind" to errorKind.takeIf { it.isNotBlank() },
            "hasMoreItems" to true.takeIf { hasMoreItems },
            "itemsCursor" to itemsCursor.takeIf { it.isNotBlank() },
        )

    companion object {
        fun from(o: Obj) =
            Turn(
                id = o.id,
                status = o.str("status"),
                startedAt = o.int("startedAt") ?: 0,
                items = o["items"].rows(),
                errorKind = o.str("errorKind"),
                hasMoreItems = o.flag("hasMoreItems"),
                itemsCursor = o.str("itemsCursor"),
            )
    }

    fun merging(item: Obj, replaceStart: Boolean = false, append: Boolean = false): Turn {
        val role = item.str("role")
        if (item.id.isEmpty() || role.isEmpty()) return this
        val index = items.indexOfFirst { it.id == item.id }
        val prior = items.getOrNull(index)
        if (prior != null && role != prior.str("role")) return this
        if (replaceStart) {
            if (!live || role !in setOf("assistant", "plan")) return this
        } else if (append) {
            if (!live || role !in setOf("assistant", "plan", "reasoning", "activity")) return this
        }
        val updated = items.toMutableList()
        if (replaceStart && index >= 0) updated.removeAt(index)
        if (replaceStart && item.str("text").isEmpty()) return copy(items = updated)
        if (index < 0 || replaceStart) {
            updated.add(item)
        } else if (append && prior != null) {
            updated[index] =
                if (role == "activity") {
                    mergeActivityDelta(prior, item)
                } else {
                    Obj(prior + fields("text" to prior.str("text") + item.str("text")))
                }
        } else if (prior != null && role == "activity") {
            updated[index] = mergeActivityItem(prior, item)
        } else {
            updated[index] = item
        }
        return copy(items = updated)
    }

    private fun mergeActivityDelta(prior: Obj, delta: Obj): Obj {
        val merged = LinkedHashMap<String, Value>(prior)
        val priorOut = prior.str("toolOutput")
        val chunkOut = delta.str("toolOutput")
        if (chunkOut.isNotEmpty()) {
            merged["toolOutput"] = valueOf(priorOut + chunkOut)
        }
        val priorText = prior.str("text")
        val deltaText = delta.str("text")
        if (priorText.isEmpty() && deltaText.isNotEmpty()) {
            merged["text"] = valueOf(deltaText)
        }
        for (key in listOf("toolKind", "toolDetail", "toolQuery", "status")) {
            val v = delta.str(key)
            if (v.isNotEmpty()) merged[key] = valueOf(v)
        }
        delta.int("toolExitCode")?.let { merged["toolExitCode"] = valueOf(it) }
        delta.int("toolDurationMs")?.let { merged["toolDurationMs"] = valueOf(it) }
        if ("changes" in delta) merged["changes"] = delta.getValue("changes")
        return Obj(merged)
    }

    private fun mergeActivityItem(prior: Obj, incoming: Obj): Obj {
        val merged = LinkedHashMap<String, Value>(prior)
        val priorOutput = prior.str("toolOutput")
        val incomingDeferred = incoming.flag("outputDeferred")
        for ((k, v) in incoming) {
            if (k == "toolOutput") {
                val nextOut = incoming.str("toolOutput")
                if (nextOut.isNotEmpty()) merged[k] = v
            } else if (k == "outputDeferred" && incomingDeferred && priorOutput.isNotEmpty()) {
                merged[k] = valueOf(false)
            } else {
                merged[k] = v
            }
        }
        return Obj(merged)
    }
}

internal suspend fun collectOutline(initial: String, load: suspend (String) -> Obj): List<Obj>? {
    var cursor = initial
    val visited = mutableSetOf<String>()
    val entries = mutableListOf<Obj>()
    while (cursor.isNotBlank() && visited.size < 32 && visited.add(cursor)) {
        val page = load(cursor)
        if ("items" !in page || page["items"].rows().any { it.id.isBlank() }) return null
        entries += page["items"].rows()
        cursor = page.str("cursor")
    }
    return if (cursor.isBlank()) entries.distinctBy { it.id }.asReversed() else null
}

data class Timeline(
    val turns: List<Turn> = emptyList(),
    val cursor: String = "",
    val online: Boolean = false,
    val settings: Obj = Empty,
    val features: Set<String> = emptySet(),
    val steps: Map<String, List<Obj>> = emptyMap(),
    val reviews: List<Obj> = emptyList(),
    val usage: Obj = Empty,
    val queueVersion: Int = 0,
    val detailsVersion: Int = 0,
    val liveTitle: String = "",
    val forkParentId: String = "",
    val archived: Boolean = false,
    val itemsRevision: String = "",
) {
    val current
        get() = turns.lastOrNull()?.id.orEmpty()

    val live
        get() = turns.lastOrNull()?.live == true

    fun disconnected() =
        copy(online = false, reviews = emptyList(), usage = Empty, features = emptySet())

    fun toCachedSnapshotObj(): Obj =
        fields(
            "kind" to "snapshot",
            "itemsRevision" to itemsRevision.takeIf { it.isNotBlank() },
            "history" to
                fields(
                    "turns" to turns.map { it.toObj() },
                    "cursor" to cursor,
                    "itemsRevision" to itemsRevision.takeIf { it.isNotBlank() },
                ),
            "settings" to settings.takeIf { it.isNotEmpty() },
            "title" to liveTitle.takeIf { it.isNotBlank() },
            "forkParentId" to forkParentId.takeIf { it.isNotBlank() },
        )

    fun archived(page: Obj): Timeline {
        val loaded = page["turns"].rows().map(Turn::from).filter { it.id.isNotBlank() }.distinctBy { it.id }
        return Timeline(
            turns = loaded,
            cursor = page.str("cursor"),
            online = true,
            archived = true,
            liveTitle = liveTitle,
            forkParentId = page.str("forkParentId").ifBlank { forkParentId },
        )
    }

    fun hydratedFromCache(cachedSnapshot: Obj): Timeline {
        val history = cachedSnapshot["history"].obj()
        val cachedTurns =
            history["turns"].rows().map(Turn::from).filter { it.id.isNotBlank() }.distinctBy { it.id }
        if (cachedTurns.isEmpty()) return this
        return copy(
            turns = cachedTurns,
            cursor = history.str("cursor"),
            settings = cachedSnapshot["settings"].obj().takeIf { it.isNotEmpty() } ?: settings,
            liveTitle = cachedSnapshot.str("title").ifBlank { liveTitle },
            forkParentId = cachedSnapshot.str("forkParentId").ifBlank { forkParentId },
            itemsRevision =
                cachedSnapshot.str("itemsRevision").ifBlank { history.str("itemsRevision") },
        )
    }

    fun truncatedBefore(turnId: String): Timeline {
        val idx = turns.indexOfFirst { it.id == turnId }
        if (idx < 0) return this
        return copy(
            turns = turns.take(idx),
            reviews = emptyList(),
            steps = steps.filterKeys { key -> turns.take(idx).any { it.id == key } },
            detailsVersion = detailsVersion + 1,
            itemsRevision = "",
        )
    }

    fun older(page: Obj, expected: String): Timeline {
        if (cursor != expected || expected.isBlank()) return this
        val earlier = page["turns"].rows().map(Turn::from).filter { it.id.isNotBlank() }
        val known = turns.map { it.id }.toSet()
        return copy(
            turns = earlier.filterNot { it.id in known }.distinctBy { it.id } + turns,
            cursor = page.str("cursor").takeUnless { it == expected }.orEmpty(),
        )
    }

    fun withOlderTurnItems(turnId: String, page: Obj, replaceSummary: Boolean): Timeline {
        val idx = turns.indexOfFirst { it.id == turnId }
        if (idx < 0) return this
        val currentTurn = turns[idx]
        val pageItems = page["items"].rows().filter { it.id.isNotBlank() }
        val pageIds = pageItems.mapTo(HashSet()) { it.id }
        val hasMore = page.flag("hasMore")
        val nextCursor = page.str("cursor")
        val mergedItems =
            if (replaceSummary) {
                buildList {
                    if (hasMore) {
                        currentTurn.items
                            .firstOrNull { it.str("role") == "user" && it.id !in pageIds }
                            ?.let { add(it) }
                    }
                    addAll(pageItems)
                    currentTurn.items
                        .filter { it.id.endsWith("-error") && it.id !in pageIds }
                        .forEach { add(it) }
                }
            } else {
                val leadingUsers = mutableListOf<Obj>()
                var tailStart = 0
                val first = currentTurn.items.firstOrNull()
                if (first != null && first.str("role") == "user" && first.id !in pageIds) {
                    leadingUsers.add(first)
                    tailStart = 1
                }
                val existingTail =
                    if (tailStart < currentTurn.items.size) currentTurn.items.subList(tailStart, currentTurn.items.size)
                    else emptyList()
                val existingIds = existingTail.mapTo(HashSet()) { it.id }
                val freshOlder = pageItems.filterNot { it.id in existingIds }
                leadingUsers + freshOlder + existingTail
            }
        val next = turns.toMutableList()
        next[idx] =
            currentTurn.copy(
                items = mergedItems,
                hasMoreItems = hasMore,
                itemsCursor = nextCursor,
            )
        return copy(turns = next)
    }

    fun reconcileTurnItems(turnId: String, page: Obj): Timeline {
        val idx = turns.indexOfLast { it.id == turnId }
        if (idx < 0 || turns[idx].live) return this
        val currentTurn = turns[idx]
        val pageItems = page["items"].rows().filter { it.id.isNotBlank() }
        val pageIds = pageItems.mapTo(HashSet()) { it.id }
        val existingOutputs =
            currentTurn.items
                .mapNotNull { item ->
                    val out = item.str("toolOutput")
                    if (out.isNotEmpty()) item.id to out else null
                }
                .toMap()
        val hydratedPageItems =
            pageItems.map { item ->
                val existingOut = existingOutputs[item.id]
                if (item.flag("outputDeferred") && !existingOut.isNullOrEmpty()) {
                    Obj(item + fields("toolOutput" to existingOut, "outputDeferred" to false))
                } else {
                    item
                }
            }
        val hasMore = page.flag("hasMore")
        val merged =
            buildList {
                if (hasMore) {
                    currentTurn.items
                        .firstOrNull { it.str("role") == "user" && it.id !in pageIds }
                        ?.let { add(it) }
                }
                addAll(hydratedPageItems)
                currentTurn.items
                    .filter { it.id.endsWith("-error") && it.id !in pageIds }
                    .forEach { add(it) }
            }
        val next = turns.toMutableList()
        next[idx] =
            currentTurn.copy(
                items = merged,
                hasMoreItems = hasMore,
                itemsCursor = page.str("cursor"),
            )
        return copy(turns = next)
    }

    fun withItemOutput(turnId: String, itemId: String, fullItem: Obj): Timeline {
        val tIdx = turns.indexOfFirst { it.id == turnId }
        if (tIdx < 0) return this
        val currentTurn = turns[tIdx]
        val iIdx = currentTurn.items.indexOfFirst { it.id == itemId }
        if (iIdx < 0) return this
        val merged = LinkedHashMap<String, Value>(currentTurn.items[iIdx])
        val out = fullItem.str("toolOutput")
        merged["toolOutput"] = valueOf(out)
        merged["outputDeferred"] = valueOf(false)
        val detail = fullItem.str("toolDetail")
        if (detail.isNotEmpty()) merged["toolDetail"] = valueOf(detail)
        val updatedItems = currentTurn.items.toMutableList()
        updatedItems[iIdx] = Obj(merged)
        val nextTurns = turns.toMutableList()
        nextTurns[tIdx] = currentTurn.copy(items = updatedItems)
        return copy(turns = nextTurns)
    }

    fun reconcile(page: Obj): Timeline {
        val finished =
            page["turns"].rows().map(Turn::from).filter { !it.live }.associateBy { it.id }
        return copy(turns = turns.map { old -> if (old.live) old else finished[old.id] ?: old })
    }

    private fun extractCapabilities(event: Obj): Set<String> {
        val caps =
            setOf(
                "canCompact",
                "canReadWorkspace",
                "canReadDocuments",
                "canSearchFiles",
                "canReadChanges",
                "canFork",
                "canSwitchMode",
                "isFork",
            )
        return caps.filter(event::flag).toSet()
    }

    private fun snapshot(event: Obj): Timeline {
        val history = event["history"].obj()
        if ("turns" !in history) fail(Fault.INVALID)
        val latest = history["turns"].rows().map(Turn::from).distinctBy { it.id }
        if (latest.any { it.id.isEmpty() }) fail(Fault.INVALID)
        val offset = turns.indexOfFirst { it.id == latest.firstOrNull()?.id }
        val keep = offset > 0 && history.str("cursor").isNotBlank()
        val rev = event.str("itemsRevision").ifBlank { history.str("itemsRevision") }
        return Timeline(
            turns = if (keep) turns.take(offset) + latest else latest,
            cursor = if (keep) cursor else history.str("cursor"),
            online = true,
            settings = event["settings"].obj(),
            features = extractCapabilities(event),
            queueVersion = queueVersion + 1,
            detailsVersion = detailsVersion + 1,
            liveTitle = event.str("title").ifBlank { liveTitle },
            forkParentId = event.str("forkParentId"),
            archived = false,
            itemsRevision = rev,
        )
    }

    private fun sync(event: Obj): Timeline {
        val wasOnline = online
        val unchanged = event.flag("unchanged")
        val nextRev = event.str("itemsRevision").ifBlank { itemsRevision }
        var nextTurns = turns
        if (!unchanged && "turn" in event) {
            val delta = Turn.from(event["turn"].obj())
            if (delta.id.isNotBlank()) {
                val idx = nextTurns.indexOfFirst { it.id == delta.id }
                val mutable = nextTurns.toMutableList()
                if (idx >= 0) {
                    val prior = nextTurns[idx]
                    val merged = delta.items.fold(prior) { acc, item -> acc.merging(item) }
                    mutable[idx] =
                        merged.copy(
                            status = delta.status.ifBlank { prior.status },
                            startedAt = delta.startedAt.takeIf { it > 0 } ?: prior.startedAt,
                            errorKind = delta.errorKind.ifBlank { prior.errorKind },
                        )
                } else {
                    mutable.add(delta)
                }
                nextTurns = mutable
            }
        }
        return copy(
            turns = nextTurns,
            online = true,
            settings = event["settings"].obj().takeIf { it.isNotEmpty() } ?: settings,
            features = extractCapabilities(event),
            reviews = emptyList(),
            queueVersion = queueVersion + 1,
            detailsVersion = detailsVersion + if (!wasOnline || !unchanged) 1 else 0,
            liveTitle = event.str("title").ifBlank { liveTitle },
            forkParentId = event.str("forkParentId").ifBlank { forkParentId },
            archived = false,
            itemsRevision = nextRev,
        )
    }

    private fun withTurn(turn: Turn): Timeline {
        if (turn.id.isEmpty()) return this
        val index = turns.indexOfFirst { it.id == turn.id }
        val next = turns.toMutableList()
        if (index < 0) {
            next.add(turn)
        } else {
            val prior = turns[index]
            if (!prior.live && turn.live) return this
            val merged = turn.items.fold(prior) { t, item -> t.merging(item) }
            next[index] =
                merged.copy(
                    status = turn.status,
                    startedAt = turn.startedAt.takeIf { it > 0 } ?: prior.startedAt,
                    errorKind = turn.errorKind.ifBlank { prior.errorKind },
                )
        }
        val latest = next.last()
        return copy(
            turns = next,
            reviews = reviews.filter { latest.live && it.str("turn") == latest.id },
            detailsVersion = detailsVersion + if (turn.live) 0 else 1,
        )
    }

    fun receive(event: Obj): Timeline {
        val kind = event.str("kind")
        val tid = event.str("turnId")
        if (kind == "snapshot") return snapshot(event)
        if (kind == "sync") return sync(event)
        if (!online) return this
        return when (kind) {
            "turn" -> withTurn(Turn.from(event["turn"].obj()))
            "delta",
            "item",
            "textStart" -> {
                if (tid.isBlank()) return this
                val next = turns.toMutableList()
                val index = turns.indexOfFirst { it.id == tid }
                val incoming = event["item"].obj()
                if (incoming.id.isBlank() || incoming.str("role").isBlank()) return this
                if (index < 0) {
                    if (live || kind == "textStart" && incoming.str("text").isEmpty()) return this
                    next += Turn(tid, "inProgress", 0, emptyList())
                } else if (!next[index].live) return this
                val i = if (index < 0) next.lastIndex else index
                next[i] =
                    next[i].merging(
                        incoming,
                        kind == "textStart" || event.flag("textStart"),
                        kind == "delta",
                    )
                copy(turns = next)
            }
            "review" -> {
                val r = event["review"].obj()
                if (!live || r.str("turn") != current || r.id.isEmpty()) this
                else copy(reviews = reviews.filterNot { it.id == r.id } + r)
            }
            "resolved" -> copy(reviews = reviews.filterNot { it.id == event.str("reviewID") })
            "settings" -> {
                val updated = event["settings"].obj()
                copy(
                    settings = updated,
                    usage = if (settings.str("model") == updated.str("model")) usage else Empty,
                )
            }
            "plan" ->
                if (tid == current) copy(steps = steps + (tid to event["steps"].rows())) else this
            "usage" -> if (tid.isEmpty() || tid == current) copy(usage = event) else this
            "queue" -> copy(queueVersion = queueVersion + 1)
            "goal" -> copy(detailsVersion = detailsVersion + 1)
            "changed" -> {
                val updatedTitle = event.str("title").trim()
                copy(
                    liveTitle = updatedTitle.ifBlank { liveTitle },
                    detailsVersion = detailsVersion + 1,
                )
            }
            else -> this
        }
    }

    fun validate(kind: String, expected: String) {
        if (!online || archived || expected != current) fail(Fault.CHANGED)
        when (kind) {
            "steer",
            "interrupt",
            "review",
            "enqueue" -> if (!live || expected.isBlank()) fail(Fault.CHANGED)
            "start",
            "startQueued" -> if (live) fail(Fault.CHANGED)
            "compact",
            "fork",
            "revert" -> if (live || expected.isBlank()) fail(Fault.CHANGED)
        }
    }
}
