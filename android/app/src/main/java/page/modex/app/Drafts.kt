package page.modex.app

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue

/** An unsent message never carries a turn ID, approval, delivery mode or queued action. */
internal data class MessageDraft(
    val text: String = "",
    val quotes: List<String> = emptyList(),
    val photos: List<Photo> = emptyList(),
    val files: List<AttachmentFile> = emptyList(),
    val skills: List<Obj> = emptyList(),
    val checkPermission: Boolean = false,
) {
    val empty
        get() = text.isBlank() && quotes.isEmpty() && photos.isEmpty() && files.isEmpty() && skills.isEmpty()

    // Conservative string storage estimate plus a bounded 170 x 170 ARGB thumbnail.
    val weight
        get() =
            2L *
                (text.length +
                    quotes.sumOf { it.length.toLong() } +
                    skills.sumOf { it.toString().length.toLong() } +
                    files.sumOf { (it.name.length + (it.line?.length ?: 0)).toLong() } +
                    photos.sumOf { it.jpeg.length.toLong() }) + 170L * 170 * 4 * photos.size
}

/** Per-session memory only. Authorization changes and host switches replace the entire Session. */
internal class Drafts(private val limit: Int = 8, private val bytes: Long = 16L * 1024 * 1024) {
    private var saved by mutableStateOf<Map<String, MessageDraft>>(emptyMap())

    private fun key(row: Obj): String =
        if (row.flag("local")) "project/" + row.str("project") else "thread/" + row.id

    fun contains(row: Obj) = key(row) in saved

    fun newIn(project: String) = "project/$project" in saved

    fun forget(row: Obj) {
        saved = saved - key(row)
    }

    fun take(row: Obj): MessageDraft {
        val cached = saved[key(row)] ?: return MessageDraft()
        forget(row)
        return cached
    }

    fun save(row: Obj, draft: MessageDraft) {
        val name = key(row)
        val entries = LinkedHashMap(saved)
        entries.remove(name)
        if (!draft.empty) entries[name] = draft
        var occupied = entries.values.sumOf { it.weight }
        while (entries.size > 1 && (entries.size > limit || occupied > bytes)) {
            val first = entries.keys.first()
            occupied -= entries.remove(first)!!.weight
        }
        saved = entries
    }
}
