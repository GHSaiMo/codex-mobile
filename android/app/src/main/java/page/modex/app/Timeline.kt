package page.modex.app

/**
 * An event stream always starts with an authoritative snapshot. Subsequent turn events can contain
 * only a subset of items. Match on both turn and item IDs.
 */
data class Turn(val id: String, val status: String, val startedAt: Long, val items: List<Obj>) {
    val live
        get() = status == "inProgress"

    val prompt
        get() = items.firstOrNull { it.str("role") == "user" }?.str("text").orEmpty()

    val reply
        get() = items.lastOrNull { it.str("role") == "assistant" }?.str("text").orEmpty()

    companion object {
        fun from(o: Obj) = Turn(o.id, o.str("status"), o.int("startedAt") ?: 0, o["items"].rows())
    }

    fun merging(item: Obj, replaceStart: Boolean = false, append: Boolean = false): Turn {
        val role = item.str("role")
        if (item.id.isEmpty() || role.isEmpty()) return this
        val index = items.indexOfFirst { it.id == item.id }
        val prior = items.getOrNull(index)
        if (prior != null && role != prior.str("role")) return this
        if (replaceStart || append) {
            if (!live || role !in listOf("assistant", "plan")) return this
        }
        val updated = items.toMutableList()
        if (replaceStart && index >= 0) updated.removeAt(index)
        if (replaceStart && item.str("text").isEmpty()) return copy(items = updated)
        if (index < 0 || replaceStart) updated.add(item)
        else if (append && prior != null) {
            updated[index] = Obj(prior + fields("text" to prior.str("text") + item.str("text")))
        } else updated[index] = item
        return copy(items = updated)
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
) {
    val current
        get() = turns.lastOrNull()?.id.orEmpty()

    val live
        get() = turns.lastOrNull()?.live == true

    fun disconnected() =
        copy(online = false, reviews = emptyList(), usage = Empty, features = emptySet())

    fun older(page: Obj, expected: String): Timeline {
        if (cursor != expected || expected.isBlank()) return this
        val earlier = page["turns"].rows().map(Turn::from).filter { it.id.isNotBlank() }
        val known = turns.map { it.id }.toSet()
        return copy(
            turns = earlier.filterNot { it.id in known }.distinctBy { it.id } + turns,
            cursor = page.str("cursor").takeUnless { it == expected }.orEmpty(),
        )
    }

    fun reconcile(page: Obj): Timeline {
        val finished =
            page["turns"].rows().map(Turn::from).filter { !it.live }.associateBy { it.id }
        return copy(turns = turns.map { old -> if (old.live) old else finished[old.id] ?: old })
    }

    private fun snapshot(event: Obj): Timeline {
        val history = event["history"].obj()
        if ("turns" !in history) fail(Fault.INVALID)
        val latest = history["turns"].rows().map(Turn::from).distinctBy { it.id }
        if (latest.any { it.id.isEmpty() }) fail(Fault.INVALID)
        val offset = turns.indexOfFirst { it.id == latest.firstOrNull()?.id }
        val keep = offset > 0 && history.str("cursor").isNotBlank()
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
        return Timeline(
            turns = if (keep) turns.take(offset) + latest else latest,
            cursor = if (keep) cursor else history.str("cursor"),
            online = true,
            settings = event["settings"].obj(),
            features = caps.filter(event::flag).toSet(),
            queueVersion = queueVersion + 1,
            detailsVersion = detailsVersion + 1,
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
            else -> this
        }
    }

    fun validate(kind: String, expected: String) {
        if (!online || expected != current) fail(Fault.CHANGED)
        when (kind) {
            "steer",
            "interrupt",
            "review",
            "enqueue" -> if (!live || expected.isBlank()) fail(Fault.CHANGED)
            "start",
            "startQueued" -> if (live) fail(Fault.CHANGED)
            "compact",
            "fork" -> if (live || expected.isBlank()) fail(Fault.CHANGED)
        }
    }
}
