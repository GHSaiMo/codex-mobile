// Adapted from Multigravity for Android, MIT. See assets/Multigravity-LICENSE.txt.
package page.modex.app.markdown

import android.util.LruCache
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Notes
import androidx.compose.material.icons.rounded.*
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import java.util.concurrent.atomic.AtomicBoolean
import page.modex.app.ModexCache

/**
 * Per-language code header metadata (strictly zero magenta/purple/pink — uses Indigo, Blue,
 * Teal/Cyan, Emerald, Amber/Orange, and Slate).
 */
data class CodeLanguageStyle(
    val displayName: String,
    val color: Color,
    val icon: ImageVector,
)

/**
 * Zero-magenta syntax highlighting color palette (strictly Indigo, Blue, Teal/Cyan, Emerald,
 * Amber/Orange, Red for diff deletions, and Slate).
 */
data class SyntaxPalette(
    val keyword: Color,
    val string: Color,
    val comment: Color,
    val number: Color,
    val typeName: Color,
    val function: Color,
    val property: Color,
    val diffAdd: Color,
    val diffDel: Color,
)

/**
 * Zero-dependency offline syntax highlighter with bounded LRU memoization and zero-magenta
 * language header styles. Produces adaptive Light/Dark [AnnotatedString] spans without WebViews
 * or remote assets.
 */
object CodeSyntaxHighlighter {
    private const val MAX_HIGHLIGHT_LENGTH = 24_000
    internal const val ASYNC_HIGHLIGHT_CHAR_THRESHOLD = 400
    private const val MAX_CACHE_CHARS = 512_000

    private data class CacheEntry(
        val source: String,
        val annotated: AnnotatedString,
    )

    private val trimHookRegistered = AtomicBoolean(false)

    private val cache =
        object : LruCache<String, CacheEntry>(MAX_CACHE_CHARS) {
            override fun sizeOf(key: String, value: CacheEntry): Int =
                value.source.length.coerceAtLeast(64)
        }

    // All cool colors obey R <= G < B (pure Indigo/Blue/Teal/Slate — zero purple/violet/magenta/pink).
    val darkPalette =
        SyntaxPalette(
            keyword = Color(0xFF818CF8), // Indigo 400
            string = Color(0xFF34D399), // Emerald 400
            comment = Color(0xFF64748B), // Slate 500
            number = Color(0xFFFBBF24), // Amber 400
            typeName = Color(0xFF2DD4BF), // Teal 400
            function = Color(0xFF60A5FA), // Blue 400
            property = Color(0xFF38BDF8), // Sky/Cyan 400
            diffAdd = Color(0xFF3CD781), // Modex Green
            diffDel = Color(0xFFFF726B), // Modex Red
        )

    val lightPalette =
        SyntaxPalette(
            keyword = Color(0xFF4A4FD9), // Modex Brand Indigo
            string = Color(0xFF047857), // Emerald 700
            comment = Color(0xFF64748B), // Slate 500
            number = Color(0xFFB45309), // Amber 700
            typeName = Color(0xFF0F766E), // Teal 700
            function = Color(0xFF0369A1), // Blue 700
            property = Color(0xFF0E7490), // Cyan 700
            diffAdd = Color(0xFF1BAF58), // Modex Green
            diffDel = Color(0xFFDF3038), // Modex Red
        )

    fun paletteFor(isDark: Boolean): SyntaxPalette = if (isDark) darkPalette else lightPalette

    fun init() {
        ensureTrimHookRegistered()
    }

    private fun ensureTrimHookRegistered() {
        if (trimHookRegistered.compareAndSet(false, true)) {
            ModexCache.registerExtraCache(
                id = "code_syntax",
                sizeProvider = { 0L },
                clearMemory = { trimMemory() },
                trimMemory = { level -> trimMemory(level) },
                clearAll = { trimMemory() },
            )
        }
    }

    fun resolveLanguageStyle(rawLanguage: String, isDark: Boolean): CodeLanguageStyle {
        val indigo = if (isDark) Color(0xFF818CF8) else Color(0xFF4A4FD9)
        val blue = if (isDark) Color(0xFF5CABFF) else Color(0xFF0576E9)
        val teal = if (isDark) Color(0xFF2DD4BF) else Color(0xFF0D9488)
        val emerald = if (isDark) Color(0xFF3CD781) else Color(0xFF1BAF58)
        val amber = if (isDark) Color(0xFFFBBF24) else Color(0xFFD97706)
        val orange = if (isDark) Color(0xFFFFAB51) else Color(0xFFDD710B)
        val slate = if (isDark) Color(0xFF94A3B8) else Color(0xFF64748B)

        val token = rawLanguage.trim().split(WHITESPACE_REGEX).firstOrNull().orEmpty()
        val lower = token.lowercase().substringAfterLast('/').substringAfterLast('\\')
        val ext = if (lower.contains('.')) lower.substringAfterLast('.') else lower

        return when (lower) {
            "" -> CodeLanguageStyle("", slate, Icons.Rounded.Code)
            "dockerfile", "docker", "docker-compose.yml", "docker-compose.yaml" ->
                CodeLanguageStyle("Dockerfile", blue, Icons.Rounded.Dns)
            "makefile", "cmake", "cmakelists.txt", "gradle", "build.gradle", "build.gradle.kts" ->
                CodeLanguageStyle(
                    when {
                        lower.contains("gradle") -> "Gradle"
                        lower.contains("cmake") -> "CMake"
                        else -> "Makefile"
                    },
                    teal,
                    Icons.Rounded.Build,
                )
            "命令", "command" -> CodeLanguageStyle(token, emerald, Icons.Rounded.Terminal)
            else ->
                when (ext) {
                    "kt", "kts", "kotlin" -> CodeLanguageStyle("Kotlin", indigo, Icons.Rounded.Code)
                    "java" -> CodeLanguageStyle("Java", orange, Icons.Rounded.Code)
                    "swift" -> CodeLanguageStyle("Swift", orange, Icons.Rounded.Code)
                    "py", "pyw", "python" -> CodeLanguageStyle("Python", blue, Icons.Rounded.Code)
                    "ts", "mts", "cts", "typescript" ->
                        CodeLanguageStyle("TypeScript", blue, Icons.Rounded.Code)
                    "tsx" -> CodeLanguageStyle("TSX", teal, Icons.Rounded.Code)
                    "js", "mjs", "cjs", "javascript" ->
                        CodeLanguageStyle("JavaScript", amber, Icons.Rounded.Code)
                    "jsx" -> CodeLanguageStyle("JSX", teal, Icons.Rounded.Code)
                    "go", "golang" -> CodeLanguageStyle("Go", teal, Icons.Rounded.Code)
                    "rs", "rust" -> CodeLanguageStyle("Rust", orange, Icons.Rounded.Memory)
                    "c", "h" -> CodeLanguageStyle("C", slate, Icons.Rounded.Memory)
                    "cpp", "c++", "cc", "cxx", "hpp", "hxx" ->
                        CodeLanguageStyle("C++", blue, Icons.Rounded.Memory)
                    "cs", "c#", "csharp" -> CodeLanguageStyle("C#", emerald, Icons.Rounded.Code)
                    "dart" -> CodeLanguageStyle("Dart", blue, Icons.Rounded.Code)
                    "rb", "ruby" -> CodeLanguageStyle("Ruby", orange, Icons.Rounded.Code)
                    "php" -> CodeLanguageStyle("PHP", indigo, Icons.Rounded.Code)
                    "r", "rmd", "rmarkdown" -> CodeLanguageStyle("R", blue, Icons.Rounded.Functions)
                    "lua" -> CodeLanguageStyle("Lua", blue, Icons.Rounded.Code)
                    "zig" -> CodeLanguageStyle("Zig", amber, Icons.Rounded.Memory)
                    "sh", "bash", "zsh", "shell", "fish", "ps1", "pwsh", "powershell", "bat", "cmd" ->
                        CodeLanguageStyle(
                            when (ext) {
                                "bash" -> "Bash"
                                "zsh" -> "Zsh"
                                "fish" -> "Fish"
                                "ps1", "pwsh", "powershell" -> "PowerShell"
                                "bat", "cmd" -> "Batch"
                                else -> "Shell"
                            },
                            emerald,
                            Icons.Rounded.Terminal,
                        )
                    "sql", "mysql", "pgsql", "postgres", "postgresql", "sqlite", "sqlite3" ->
                        CodeLanguageStyle("SQL", amber, Icons.Rounded.Storage)
                    "graphql", "gql" -> CodeLanguageStyle("GraphQL", indigo, Icons.Rounded.Hub)
                    "json", "jsonc", "jsonl", "json5" ->
                        CodeLanguageStyle("JSON", amber, Icons.Rounded.DataObject)
                    "yaml", "yml" -> CodeLanguageStyle("YAML", teal, Icons.Rounded.Tune)
                    "toml", "ini", "cfg", "conf", "properties", "env" ->
                        CodeLanguageStyle(ext.uppercase(), slate, Icons.Rounded.Settings)
                    "html", "htm" -> CodeLanguageStyle("HTML", orange, Icons.Rounded.Html)
                    "xml", "svg" -> CodeLanguageStyle(ext.uppercase(), teal, Icons.Rounded.Code)
                    "css", "scss", "sass", "less" ->
                        CodeLanguageStyle(ext.uppercase(), blue, Icons.Rounded.Palette)
                    "diff", "patch" -> CodeLanguageStyle("Diff", emerald, Icons.Rounded.Difference)
                    "md", "markdown", "mdx" ->
                        CodeLanguageStyle("Markdown", blue, Icons.Rounded.Description)
                    "tex", "latex", "tex-raw" ->
                        CodeLanguageStyle("LaTeX", emerald, Icons.Rounded.Functions)
                    "math", "katex" -> CodeLanguageStyle("Math", indigo, Icons.Rounded.Functions)
                    "mermaid", "diagram" ->
                        CodeLanguageStyle("MERMAID", teal, Icons.Rounded.AccountTree)
                    "proto", "protobuf" ->
                        CodeLanguageStyle("Protobuf", indigo, Icons.Rounded.DataObject)
                    "tf", "tfvars", "hcl", "terraform" ->
                        CodeLanguageStyle("Terraform", indigo, Icons.Rounded.CloudQueue)
                    "vue" -> CodeLanguageStyle("Vue", emerald, Icons.Rounded.Code)
                    "svelte" -> CodeLanguageStyle("Svelte", orange, Icons.Rounded.Code)
                    "txt", "text", "plain", "plaintext", "log", "output" ->
                        CodeLanguageStyle(token.uppercase(), slate, Icons.AutoMirrored.Rounded.Notes)
                    else -> CodeLanguageStyle(token.uppercase(), slate, Icons.Rounded.Code)
                }
        }
    }

    private val WHITESPACE_REGEX = Regex("""\s+""")

    private val rRegex =
        Regex(
            """(#[^\n]*)|("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*')|(```\{[rR][^}]*\}|```)|\b(0x[0-9a-fA-F]+|\d+(?:\.\d+)?(?:[eE][+-]?\d+)?[iL]?)\b|(<-|->|<<-|->>|\|>|%>%)|\b(function|if|else|repeat|while|for|in|next|break|return|TRUE|FALSE|NULL|NA|NA_integer_|NA_real_|NA_character_|NA_complex_|Inf|NaN|library|require|source|switch|tryCatch|stop|warning|message)\b|\b([a-zA-Z.][a-zA-Z0-9._]*)(?=\s*\()"""
        )

    private val jsonRegex =
        Regex(
            """("(?:\\.|[^"\\])*")\s*:|("(?:\\.|[^"\\])*")|\b(true|false|null)\b|(-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)"""
        )

    private val yamlRegex =
        Regex(
            """(#[^\n]*)|^(\s*[\w.-]+)\s*:|("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')|\b(true|false|null|yes|no)\b|(\b-?\d+(?:\.\d+)?\b)""",
            RegexOption.MULTILINE,
        )

    private val markupRegex =
        Regex(
            """(<!--[\s\S]*?-->)|(</?[\w:-]+)|(\s[\w:-]+)(?==)|("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')"""
        )

    private val shellRegex =
        Regex(
            """(#[^\n]*)|("(?:\\.|[^"\\\n])*"|'[^'\n]*')|(\$\{[A-Za-z_]\w*\}|\$[A-Za-z_]\w*|\$[0-9?*@#])|\b(if|then|else|elif|fi|for|while|until|do|done|case|esac|in|function|return|exit|export|local|readonly|set|unset|shift|source|eval|exec|true|false)\b|(\s--?[A-Za-z0-9_-]+)"""
        )

    private val sqlRegex =
        Regex(
            """(--[^\n]*|/\*[\s\S]*?\*/)|('(?:''|[^'])*'|"(?:\\.|[^"\\])*")|\b(\d+(?:\.\d+)?)\b|\b(SELECT|FROM|WHERE|JOIN|LEFT|RIGHT|INNER|OUTER|FULL|CROSS|ON|AS|AND|OR|NOT|IN|IS|NULL|LIKE|ILIKE|BETWEEN|CASE|WHEN|THEN|ELSE|END|GROUP|BY|ORDER|ASC|DESC|HAVING|LIMIT|OFFSET|INSERT|INTO|VALUES|UPDATE|SET|DELETE|CREATE|ALTER|DROP|TABLE|INDEX|VIEW|PRIMARY|KEY|FOREIGN|REFERENCES|UNIQUE|DEFAULT|DISTINCT|UNION|ALL|WITH|RETURNING|EXISTS|COUNT|SUM|AVG|MIN|MAX)\b""",
            RegexOption.IGNORE_CASE,
        )

    private val latexRegex =
        Regex(
            """((?<!\\)%[^\n]*)|(\\[A-Za-z@]+\*?)|(\$\$|\$|\\\[|\\\]|\\\(|\\\))|([{}])"""
        )

    private val codeRegex =
        Regex(
            """(//[^\n]*|/\*[\s\S]*?\*/|#(?!!\[)[^\n]*)|("${'"'}${'"'}[\s\S]*?"${'"'}${'"'}|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`(?:\\.|[^`\\])*`)|(@[A-Za-z_]\w*)|\b(0x[0-9a-fA-F_]+|0b[01_]+|\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)\b|\b(func|fn|fun|def|function|return|if|else|elif|when|for|while|loop|match|switch|case|default|break|continue|struct|class|enum|interface|trait|protocol|extension|impl|type|typealias|import|from|export|package|module|pub|public|private|internal|protected|static|final|const|let|var|val|mut|async|await|try|catch|throw|throws|defer|go|select|chan|range|in|as|is|nil|null|None|True|False|true|false|self|Self|super|this|new|guard|where|actor|nonisolated|some|any|override|open|suspend|data|sealed|companion|object)\b|\b([A-Z][A-Za-z0-9_]*)\b|\b([a-zA-Z_]\w*)(?=\s*\()"""
        )

    fun cachedHighlight(code: String, language: String, isDark: Boolean): AnnotatedString? {
        if (code.isEmpty() || code.length > MAX_HIGHLIGHT_LENGTH) {
            return AnnotatedString(code)
        }
        val normLang = normalizeLanguage(language)
        if (normLang == "text") {
            return AnnotatedString(code)
        }
        val key = "$isDark:$normLang:${code.length}:${code.hashCode()}"
        synchronized(cache) {
            return cache.get(key)?.takeIf { it.source == code }?.annotated
        }
    }

    fun highlight(
        code: String,
        language: String,
        isDark: Boolean,
        cacheResult: Boolean = true,
    ): AnnotatedString {
        if (code.isEmpty() || code.length > MAX_HIGHLIGHT_LENGTH) {
            return AnnotatedString(code)
        }
        val normLang = normalizeLanguage(language)
        if (normLang == "text") {
            return AnnotatedString(code)
        }

        ensureTrimHookRegistered()
        val key = "$isDark:$normLang:${code.length}:${code.hashCode()}"
        synchronized(cache) {
            cache.get(key)?.let { if (it.source == code) return it.annotated }
        }

        val palette = paletteFor(isDark)
        val result = buildAnnotatedString {
            append(code)
            when (normLang) {
                "diff" -> {
                    var idx = 0
                    while (idx < code.length) {
                        val nl = code.indexOf('\n', idx)
                        val end = if (nl == -1) code.length else nl + 1
                        when (code[idx]) {
                            '+' -> addStyle(SpanStyle(color = palette.diffAdd), idx, end)
                            '-' -> addStyle(SpanStyle(color = palette.diffDel), idx, end)
                            '@' -> addStyle(SpanStyle(color = palette.function), idx, end)
                        }
                        idx = end
                    }
                }
                "r" -> {
                    for (m in rRegex.findAll(code)) {
                        val g = m.groups
                        when {
                            g[1] != null -> addStyle(SpanStyle(color = palette.comment), g[1]!!.range.first, g[1]!!.range.last + 1)
                            g[2] != null -> addStyle(SpanStyle(color = palette.string), g[2]!!.range.first, g[2]!!.range.last + 1)
                            g[3] != null -> addStyle(SpanStyle(color = palette.property), g[3]!!.range.first, g[3]!!.range.last + 1)
                            g[4] != null -> addStyle(SpanStyle(color = palette.number), g[4]!!.range.first, g[4]!!.range.last + 1)
                            g[5] != null -> addStyle(SpanStyle(color = palette.keyword), g[5]!!.range.first, g[5]!!.range.last + 1)
                            g[6] != null -> addStyle(SpanStyle(color = palette.keyword), g[6]!!.range.first, g[6]!!.range.last + 1)
                            g[7] != null -> addStyle(SpanStyle(color = palette.function), g[7]!!.range.first, g[7]!!.range.last + 1)
                        }
                    }
                }
                "json" -> {
                    for (m in jsonRegex.findAll(code)) {
                        val g = m.groups
                        when {
                            g[1] != null -> addStyle(SpanStyle(color = palette.property), g[1]!!.range.first, g[1]!!.range.last + 1)
                            g[2] != null -> addStyle(SpanStyle(color = palette.string), g[2]!!.range.first, g[2]!!.range.last + 1)
                            g[3] != null -> addStyle(SpanStyle(color = palette.keyword), g[3]!!.range.first, g[3]!!.range.last + 1)
                            g[4] != null -> addStyle(SpanStyle(color = palette.number), g[4]!!.range.first, g[4]!!.range.last + 1)
                        }
                    }
                }
                "yaml" -> {
                    for (m in yamlRegex.findAll(code)) {
                        val g = m.groups
                        when {
                            g[1] != null -> addStyle(SpanStyle(color = palette.comment), g[1]!!.range.first, g[1]!!.range.last + 1)
                            g[2] != null -> addStyle(SpanStyle(color = palette.property), g[2]!!.range.first, g[2]!!.range.last + 1)
                            g[3] != null -> addStyle(SpanStyle(color = palette.string), g[3]!!.range.first, g[3]!!.range.last + 1)
                            g[4] != null -> addStyle(SpanStyle(color = palette.keyword), g[4]!!.range.first, g[4]!!.range.last + 1)
                            g[5] != null -> addStyle(SpanStyle(color = palette.number), g[5]!!.range.first, g[5]!!.range.last + 1)
                        }
                    }
                }
                "markup" -> {
                    for (m in markupRegex.findAll(code)) {
                        val g = m.groups
                        when {
                            g[1] != null -> addStyle(SpanStyle(color = palette.comment), g[1]!!.range.first, g[1]!!.range.last + 1)
                            g[2] != null -> addStyle(SpanStyle(color = palette.keyword), g[2]!!.range.first, g[2]!!.range.last + 1)
                            g[3] != null -> addStyle(SpanStyle(color = palette.property), g[3]!!.range.first, g[3]!!.range.last + 1)
                            g[4] != null -> addStyle(SpanStyle(color = palette.string), g[4]!!.range.first, g[4]!!.range.last + 1)
                        }
                    }
                }
                "shell" -> {
                    for (m in shellRegex.findAll(code)) {
                        val g = m.groups
                        when {
                            g[1] != null -> addStyle(SpanStyle(color = palette.comment), g[1]!!.range.first, g[1]!!.range.last + 1)
                            g[2] != null -> addStyle(SpanStyle(color = palette.string), g[2]!!.range.first, g[2]!!.range.last + 1)
                            g[3] != null -> addStyle(SpanStyle(color = palette.property), g[3]!!.range.first, g[3]!!.range.last + 1)
                            g[4] != null -> addStyle(SpanStyle(color = palette.keyword), g[4]!!.range.first, g[4]!!.range.last + 1)
                            g[5] != null -> addStyle(SpanStyle(color = palette.typeName), g[5]!!.range.first, g[5]!!.range.last + 1)
                        }
                    }
                }
                "sql" -> {
                    for (m in sqlRegex.findAll(code)) {
                        val g = m.groups
                        when {
                            g[1] != null -> addStyle(SpanStyle(color = palette.comment), g[1]!!.range.first, g[1]!!.range.last + 1)
                            g[2] != null -> addStyle(SpanStyle(color = palette.string), g[2]!!.range.first, g[2]!!.range.last + 1)
                            g[3] != null -> addStyle(SpanStyle(color = palette.number), g[3]!!.range.first, g[3]!!.range.last + 1)
                            g[4] != null -> addStyle(SpanStyle(color = palette.keyword), g[4]!!.range.first, g[4]!!.range.last + 1)
                        }
                    }
                }
                "latex" -> {
                    for (m in latexRegex.findAll(code)) {
                        val g = m.groups
                        when {
                            g[1] != null -> addStyle(SpanStyle(color = palette.comment), g[1]!!.range.first, g[1]!!.range.last + 1)
                            g[2] != null -> addStyle(SpanStyle(color = palette.keyword), g[2]!!.range.first, g[2]!!.range.last + 1)
                            g[3] != null -> addStyle(SpanStyle(color = palette.number), g[3]!!.range.first, g[3]!!.range.last + 1)
                            g[4] != null -> addStyle(SpanStyle(color = palette.typeName), g[4]!!.range.first, g[4]!!.range.last + 1)
                        }
                    }
                }
                else -> {
                    for (m in codeRegex.findAll(code)) {
                        val g = m.groups
                        when {
                            g[1] != null -> addStyle(SpanStyle(color = palette.comment), g[1]!!.range.first, g[1]!!.range.last + 1)
                            g[2] != null -> addStyle(SpanStyle(color = palette.string), g[2]!!.range.first, g[2]!!.range.last + 1)
                            g[3] != null -> addStyle(SpanStyle(color = palette.function), g[3]!!.range.first, g[3]!!.range.last + 1)
                            g[4] != null -> addStyle(SpanStyle(color = palette.number), g[4]!!.range.first, g[4]!!.range.last + 1)
                            g[5] != null -> addStyle(SpanStyle(color = palette.keyword), g[5]!!.range.first, g[5]!!.range.last + 1)
                            g[6] != null -> addStyle(SpanStyle(color = palette.typeName), g[6]!!.range.first, g[6]!!.range.last + 1)
                            g[7] != null -> addStyle(SpanStyle(color = palette.function), g[7]!!.range.first, g[7]!!.range.last + 1)
                        }
                    }
                }
            }
        }

        if (cacheResult) {
            synchronized(cache) { cache.put(key, CacheEntry(code, result)) }
        }
        return result
    }

    fun trimMemory() {
        synchronized(cache) { cache.evictAll() }
    }

    fun trimMemory(level: Int) {
        when (ModexCache.classifyTrimMemoryAction(level)) {
            ModexCache.TrimAction.FULL -> synchronized(cache) { cache.evictAll() }
            ModexCache.TrimAction.HALF ->
                synchronized(cache) { cache.trimToSize(cache.maxSize() / 2) }
            ModexCache.TrimAction.NONE -> Unit
        }
    }

    internal fun normalizeLanguage(raw: String): String {
        val primary = raw.trim().split(WHITESPACE_REGEX).firstOrNull().orEmpty().lowercase()
        return when (primary) {
            "txt", "text", "plain", "plaintext", "output", "log" -> "text"
            "json", "jsonc", "jsonl", "json5" -> "json"
            "yaml", "yml", "toml" -> "yaml"
            "diff", "patch" -> "diff"
            "html", "htm", "xml", "svg" -> "markup"
            "r", "rmd", "rmarkdown", "rprofile", "renviron", "namespace" -> "r"
            "sh", "bash", "zsh", "shell", "fish", "命令", "command" -> "shell"
            "sql", "mysql", "pgsql", "postgres", "postgresql", "sqlite", "sqlite3" -> "sql"
            "tex", "latex", "tex-raw", "math", "katex" -> "latex"
            else -> "code"
        }
    }
}
