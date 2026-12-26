// Adapted from Multigravity for Android, MIT. See assets/Multigravity-LICENSE.txt.
package page.modex.app.markdown

import page.modex.app.loc

enum class TableColumnAlignment {
    LEADING,
    CENTER,
    TRAILING,
}

enum class MarkdownAlertType(val title: String) {
    NOTE("Note"),
    TIP("Tip"),
    IMPORTANT("Important"),
    WARNING("Warning"),
    CAUTION("Caution");

    val localizedTitle: String
        get() =
            when (this) {
                NOTE -> "备注".loc
                TIP -> "提示".loc
                IMPORTANT -> "重要".loc
                WARNING -> "警告".loc
                CAUTION -> "注意".loc
            }

    companion object {
        fun fromTag(tag: String): MarkdownAlertType? {
            return entries.firstOrNull { it.name.equals(tag.trim(), ignoreCase = true) }
        }
    }
}

enum class TaskCheckState {
    UNCHECKED,
    CHECKED,
    IN_PROGRESS,
}

data class ParsedTaskItem(
    val state: TaskCheckState?,
    val content: String,
)

/**
 * Parses GFM task-list checkbox prefixes (`[ ]`, `[x]`, `[X]`, `[/]`, `[-]`) from a list item.
 */
fun parseTaskListItem(raw: String): ParsedTaskItem {
    val trimmedStart = raw.trimStart()
    return when {
        trimmedStart == "[ ]" -> ParsedTaskItem(TaskCheckState.UNCHECKED, "")
        trimmedStart.startsWith("[ ] ") ->
            ParsedTaskItem(TaskCheckState.UNCHECKED, trimmedStart.drop(4))
        trimmedStart == "[x]" || trimmedStart == "[X]" ->
            ParsedTaskItem(TaskCheckState.CHECKED, "")
        trimmedStart.startsWith("[x] ") || trimmedStart.startsWith("[X] ") ->
            ParsedTaskItem(TaskCheckState.CHECKED, trimmedStart.drop(4))
        trimmedStart == "[/]" || trimmedStart == "[-]" ->
            ParsedTaskItem(TaskCheckState.IN_PROGRESS, "")
        trimmedStart.startsWith("[/] ") || trimmedStart.startsWith("[-] ") ->
            ParsedTaskItem(TaskCheckState.IN_PROGRESS, trimmedStart.drop(4))
        else -> ParsedTaskItem(null, raw)
    }
}

sealed class MarkdownBlock {
    abstract val id: String

    data class Frontmatter(override val id: String, val rawContent: String, val lineCount: Int) :
        MarkdownBlock()

    data class Heading(override val id: String, val level: Int, val text: String) : MarkdownBlock()

    data class Divider(override val id: String) : MarkdownBlock()

    data class CodeBlock(
        override val id: String,
        val lang: String,
        val code: String,
        val isClosed: Boolean = true,
    ) : MarkdownBlock()

    data class MathBlock(override val id: String, val latex: String) : MarkdownBlock()

    data class Table(
        override val id: String,
        val headers: List<String>,
        val rows: List<List<String>>,
        val alignments: List<TableColumnAlignment>,
    ) : MarkdownBlock()

    data class BulletList(
        override val id: String,
        val items: List<String>,
        val indents: List<Int> = emptyList(),
    ) : MarkdownBlock()

    data class OrderedList(
        override val id: String,
        val startIndex: Int,
        val items: List<String>,
    ) : MarkdownBlock()

    data class Alert(
        override val id: String,
        val type: MarkdownAlertType,
        val content: String,
    ) : MarkdownBlock()

    data class Blockquote(override val id: String, val content: String) : MarkdownBlock()

    data class Details(
        override val id: String,
        val summary: String,
        val content: String,
        val isOpen: Boolean = false,
        val isClosed: Boolean = true,
    ) : MarkdownBlock()

    data class Paragraph(override val id: String, val text: String) : MarkdownBlock()

    data class Image(override val id: String, val alt: String, val url: String) : MarkdownBlock()

    data class AgentEmbed(override val id: String, val src: String) : MarkdownBlock()

    data class PluginCard(override val id: String, val pluginId: String) : MarkdownBlock()

    data class AutomationCard(override val id: String, val sidecarId: String) : MarkdownBlock()

    data class Carousel(override val id: String, val slides: List<MarkdownCarouselSlide>) :
        MarkdownBlock()
}

data class MarkdownCarouselSlide(
    val id: String,
    val title: String? = null,
    val content: String,
)
