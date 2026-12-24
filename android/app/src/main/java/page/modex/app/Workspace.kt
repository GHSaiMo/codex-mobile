package page.modex.app

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.unit.*
import kotlinx.coroutines.CancellationException

@Composable fun Workspace(room: Room, close: () -> Unit) = ProjectFiles(room, false, close)

@Composable fun Changes(room: Room, close: () -> Unit) = ProjectFiles(room, true, close)

@Composable
private fun ProjectFiles(room: Room, changes: Boolean, close: () -> Unit) {
    val modes = buildList {
        if (room.feature("canReadChanges")) add("本会话改动")
        if (room.feature("canReadWorkspace")) add("搜索代码")
        if (room.feature("canSearchFiles")) add("搜索文件")
    }
    var mode by
        remember(modes) {
            mutableStateOf(
                modes.firstOrNull { changes || it != "本会话改动" } ?: modes.firstOrNull().orEmpty()
            )
        }
    Sheet("工作区改动与搜索", close) {
        if (modes.size > 1)
            Segment(modes, mode, Modifier.padding(horizontal = 16.dp, vertical = 6.dp)) {
                mode = it
            }
        when (mode) {
            "" -> EmptyView("暂时无法查看", "请检查对话权限与连接。", RI.Lock)
            "本会话改动" -> ChangeIndex(room)
            else -> key(mode) { WorkspaceSearch(room, mode == "搜索代码", close) }
        }
    }
}

private data class SearchRequest(val term: String, val regex: Boolean, val exactCase: Boolean)

@Composable
private fun WorkspaceSearch(room: Room, code: Boolean, close: () -> Unit) {
    val full = room.feature("canReadWorkspace")
    var q by remember { mutableStateOf("") }
    var regex by remember { mutableStateOf(false) }
    var matchCase by remember { mutableStateOf(false) }
    var request by remember { mutableStateOf<SearchRequest?>(null) }
    var selected by remember { mutableStateOf<Obj?>(null) }
    val focus = LocalFocusManager.current
    val ctx = LocalContext.current
    val term = q.trim()
    val valid = term.toByteArray().size <= 128 && (term.isNotBlank() || !code && full)
    Column(Modifier.fillMaxSize().padding(horizontal = 16.dp)) {
        Row(
            Modifier.padding(vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Input(
                q,
                {
                    q = it
                    request = null
                },
                if (code) "搜索代码" else "文件名或路径",
                Modifier.weight(1f),
                search = true,
                background = paint.card,
            )
            RoundButton(RI.Search, "搜索", enabled = valid) {
                focus.clearFocus()
                request = SearchRequest(term, regex, matchCase)
            }
        }
        if (code)
            Row(
                Modifier.padding(bottom = 7.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Pill("Aa  区分大小写", matchCase) {
                    matchCase = !matchCase
                    request = null
                }
                Pill(".*  正则表达式", regex) {
                    regex = !regex
                    request = null
                }
            }
        val req = request
        if (req == null)
            EmptyView(
                if (code) "在项目中查找代码" else "在项目中查找文件",
                when {
                    term.toByteArray().size > 128 -> "搜索内容最多 128 字节。"
                    code -> "支持区分大小写和正则表达式。"
                    full -> "留空搜索可浏览项目文件。"
                    else -> "当前授权仅允许检索文件名，可将路径添加到输入框。"
                },
                if (code) RI.Code else RI.FolderOpen,
            )
        else
            Fetch(
                req,
                {
                    if (!full)
                        fields(
                            "names" to room.s.read("files", "thread" to room.id, "q" to req.term)
                        )
                    else
                        room.s.read(
                            "workspace",
                            "thread" to room.id,
                            "kind" to (if (code) "code" else "files"),
                            "q" to req.term,
                            "case" to (if (req.exactCase) "1" else ""),
                            "regex" to (if (req.regex) "1" else ""),
                        )
                },
            ) { result ->
                val data = result.obj()
                val matches =
                    if (full) data["items"].rows()
                    else data.strings("names").map { fields("relativePath" to it) }
                if (matches.isEmpty()) EmptyView("没有匹配结果", "换一个关键词再试。", RI.SearchOff)
                else
                    LazyColumn(
                        Modifier.fillMaxSize(),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                        contentPadding = PaddingValues(bottom = 22.dp),
                    ) {
                        item {
                            Foot(
                                "${matches.size} 项" + if (data.flag("partial")) " · 仅显示部分结果" else ""
                            )
                        }
                        items(matches) { hit ->
                            val path = hit.str("relativePath")
                            val no = hit.int("lineNumber")?.let { " · 第 $it 行" }.orEmpty()
                            Panel {
                                Line(
                                    path.substringAfterLast('/') + no,
                                    icon = if (code) RI.Code else RI.Description,
                                    sub = path,
                                    click = if (full) ({ selected = hit }) else null,
                                )
                                if (hit.str("snippet").isNotEmpty())
                                    Label(
                                        hit.str("snippet"),
                                        13,
                                        paint.sub,
                                        modifier = Modifier.padding(horizontal = 14.dp),
                                        mono = true,
                                        lines = 4,
                                    )
                                Row(
                                    Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                ) {
                                    Pill("复制路径", icon = RI.ContentCopy) { ctx.copyText(path) }
                                    Pill("添加到输入框", icon = RI.AlternateEmail) {
                                        room.draft =
                                            room.draft.trimEnd().let {
                                                if (it.isEmpty()) "" else "$it "
                                            } + "@$path "
                                        close()
                                    }
                                }
                            }
                        }
                    }
            }
    }
    selected?.let { hit ->
        DocumentSheet(room, Document(hit.str("relativePath"), "", ""), hit) { selected = null }
    }
}

private val Obj.changeTitle
    get() = str("name") + str("moveTo").takeIf { it.isNotBlank() }?.let { " → $it" }.orEmpty()

@Composable
private fun ChangeIndex(room: Room) {
    var rows by remember { mutableStateOf<List<Obj>>(emptyList()) }
    var cursor by remember { mutableStateOf("") }
    var partial by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(true) }
    var open by remember { mutableStateOf<Obj?>(null) }
    var serial by remember { mutableIntStateOf(0) }
    var error by remember { mutableStateOf("") }
    LaunchedEffect(serial) {
        busy = true
        error = ""
        try {
            val page =
                room.s
                    .read(
                        "changes",
                        "thread" to room.id,
                        "scope" to "conversation",
                        "cursor" to cursor,
                    )
                    .obj()
            rows =
                (rows + page["items"].rows()).distinctBy {
                    Triple(it.str("turn"), it.str("item"), it.id)
                }
            partial = partial || page.flag("partial")
            cursor = page.str("cursor").takeUnless { it == cursor }.orEmpty()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = e.notice()
        } finally {
            busy = false
        }
    }
    LazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (partial) item { Foot("仅展示已加载的部分改动。") }
        if (rows.isEmpty() && !busy && error.isBlank())
            item { EmptyView("暂无改动", "这里显示 Codex 在本会话内完成的文件修改。", RI.Difference) }
        items(rows) { row ->
            Panel {
                Line(
                    row.changeTitle,
                    icon = RI.Difference,
                    sub = if (row.flag("truncated")) "内容已截短" else "",
                    end = {
                        Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                            Label("+${row.str("added")}", 13, paint.green, true)
                            Label("−${row.str("removed")}", 13, paint.red, true)
                        }
                    },
                ) {
                    open = row
                }
            }
        }
        item {
            when {
                busy -> Busy()
                error.isNotEmpty() -> EmptyView("无法读取改动", error, RI.CloudOff) { serial++ }
                cursor.isNotBlank() ->
                    Solid("加载更多", Modifier.fillMaxWidth(), filled = false) { serial++ }
            }
        }
    }
    open?.let { ref ->
        ChangeDetail(room, ref.str("turn"), ref.str("item"), ref.id) { open = null }
    }
}

@Composable
fun ChangeDetail(
    room: Room,
    turn: String,
    item: String,
    fileKey: String? = null,
    dismiss: () -> Unit,
) {
    Sheet("文件改动", dismiss) {
        if (!room.feature("canReadChanges")) EmptyView("此时无法查看改动", icon = RI.Lock)
        else
            Fetch(
                Triple(turn, item, fileKey),
                {
                    val change =
                        room.s
                            .read("changes", "thread" to room.id, "turn" to turn, "item" to item)
                            .obj()
                    if (
                        fileKey != null &&
                            (change.str("status") != "completed" ||
                                change["files"].rows().none { it.str("key") == fileKey })
                    )
                        fail(Fault.CHANGED)
                    change
                },
            ) { data ->
                val change = data.obj()
                if ((change.int("omitted") ?: 0) > 0) Foot("还有 ${change.str("omitted")} 个文件未显示。")
                DiffBody(
                    change["files"].rows().filter { fileKey == null || it.str("key") == fileKey }
                )
            }
    }
}

internal data class DiffLine(val line: Int?, val type: Char, val text: String)

private val hunk = Regex("^@@ -(\\d{1,9})(?:,\\d+)? \\+(\\d{1,9})(?:,\\d+)? @@")

internal fun patchLines(file: Obj): List<DiffLine> {
    val kind = file.str("kind")
    var old = 1
    var new = 1
    var inHunk = false
    val diff = file.str("diff").replace("\r\n", "\n")
    if (diff.isEmpty()) return emptyList()
    return diff.removeSuffix("\n").split('\n').map { value ->
        val match = if (kind == "update") hunk.find(value) else null
        when {
            kind == "add" -> DiffLine(new++, '+', value)
            kind == "delete" -> DiffLine(old++, '-', value)
            match != null -> {
                old = match.groupValues[1].toInt()
                new = match.groupValues[2].toInt()
                inHunk = true
                DiffLine(null, '@', value)
            }
            inHunk && value.startsWith('+') -> DiffLine(new++, '+', value.drop(1))
            inHunk && value.startsWith('-') -> DiffLine(old++, '-', value.drop(1))
            inHunk && value.startsWith(' ') -> {
                old++
                DiffLine(new++, ' ', value.drop(1))
            }
            else -> DiffLine(null, ' ', value)
        }
    }
}

@Composable
fun DiffBody(files: List<Obj>) {
    val ctx = LocalContext.current
    val grouped = remember(files) { files.map { it to patchLines(it) } }
    LazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 4.dp),
    ) {
        if (files.isEmpty()) item { EmptyView("没有可展示的改动", icon = RI.Difference) }
        grouped.forEach { (file, lines) ->
            item {
                Panel(Modifier.padding(vertical = 7.dp)) {
                    Line(
                        file.changeTitle,
                        sub =
                            listOf(
                                    when (file.str("kind")) {
                                        "add" -> "新增"
                                        "delete" -> "删除"
                                        else -> "修改"
                                    },
                                    "+${lines.count { it.type == '+' }}",
                                    "−${lines.count { it.type == '-' }}",
                                )
                                .joinToString("  "),
                        end = {
                            Pill("复制", icon = RI.ContentCopy) { ctx.copyText(file.str("diff")) }
                        },
                    )
                    if (file.flag("truncated")) Foot("改动仅显示部分内容，请在电脑查看完整版本。")
                }
            }
            items(lines) { line ->
                val tint =
                    when (line.type) {
                        '+' -> paint.green
                        '-' -> paint.red
                        '@' -> paint.blue
                        else -> paint.sub
                    }
                Row(
                    Modifier.fillMaxWidth()
                        .background(if (line.type == ' ') paint.card else tint.copy(.12f))
                        .padding(horizontal = 6.dp, vertical = 2.dp)
                ) {
                    Label(
                        line.line?.toString().orEmpty(),
                        11,
                        paint.muted,
                        modifier = Modifier.width(36.dp),
                        mono = true,
                    )
                    Label(
                        if (line.type == '@') "" else line.type.toString(),
                        13,
                        tint,
                        true,
                        modifier = Modifier.width(14.dp),
                    )
                    SelectionContainer { Label(line.text, 13, mono = true) }
                }
            }
        }
    }
}
