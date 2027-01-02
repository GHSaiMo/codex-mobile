package page.modex.app

import java.io.File
import java.nio.charset.Charset
import java.nio.file.Files
import java.util.Locale
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

class L10nTest {
    private val originalLocale: Locale = Locale.getDefault()

    @After
    fun tearDown() {
        Locale.setDefault(originalLocale)
        L10n.setOverrideDirectoryForTest(null)
        L10n.setLanguage(L10n.AppLang.SYSTEM)
        L10n.clearPackCache()
    }

    private fun resolveAndroidMainDir(): File {
        val candidates =
            listOf(
                File("src/main"),
                File("app/src/main"),
                File("android/app/src/main"),
            )
        return candidates.firstOrNull { File(it, "assets/i18n/en.json").isFile }
            ?: error(
                "Could not locate android/app/src/main from working directory ${File(".").absolutePath}"
            )
    }

    private fun loadPackFile(code: String): File {
        val file = File(resolveAndroidMainDir(), "assets/i18n/$code.json")
        assertTrue("Missing locale pack: ${file.path}", file.isFile && file.canRead())
        return file
    }

    /**
     * Strict RFC-8259 top-level JSON object key scanner that catches duplicate keys even when
     * `Json.parseToJsonElement` would silently keep the last occurrence.
     */
    private fun extractTopLevelJsonKeys(raw: String): List<String> {
        val keys = ArrayList<String>(2048)
        var i = 0
        val n = raw.length

        fun skipWs() {
            while (i < n && raw[i].isWhitespace()) i++
        }

        fun readJsonString(): String {
            assertTrue("Expected '\"' at offset $i", i < n && raw[i] == '"')
            val start = i
            i++
            while (i < n) {
                val c = raw[i]
                if (c == '\\') {
                    i += 2
                } else if (c == '"') {
                    i++
                    val literal = raw.substring(start, i)
                    return (Json.parseToJsonElement(literal) as JsonPrimitive).content
                } else {
                    i++
                }
            }
            error("Unterminated JSON string starting at offset $start")
        }

        fun skipJsonValue() {
            skipWs()
            assertTrue("Unexpected EOF while reading JSON value", i < n)
            when (raw[i]) {
                '"' -> readJsonString()
                '{' -> {
                    i++
                    skipWs()
                    if (i < n && raw[i] == '}') {
                        i++
                        return
                    }
                    while (i < n) {
                        skipWs()
                        readJsonString()
                        skipWs()
                        assertTrue("Expected ':' in nested object", i < n && raw[i] == ':')
                        i++
                        skipJsonValue()
                        skipWs()
                        if (i < n && raw[i] == ',') {
                            i++
                        } else if (i < n && raw[i] == '}') {
                            i++
                            return
                        } else {
                            error("Malformed nested JSON object at offset $i")
                        }
                    }
                }
                '[' -> {
                    i++
                    skipWs()
                    if (i < n && raw[i] == ']') {
                        i++
                        return
                    }
                    while (i < n) {
                        skipJsonValue()
                        skipWs()
                        if (i < n && raw[i] == ',') {
                            i++
                        } else if (i < n && raw[i] == ']') {
                            i++
                            return
                        } else {
                            error("Malformed JSON array at offset $i")
                        }
                    }
                }
                else -> {
                    while (i < n && raw[i] !in charArrayOf(',', '}', ']') && !raw[i].isWhitespace()) {
                        i++
                    }
                }
            }
        }

        skipWs()
        assertTrue("JSON pack must start with '{'", i < n && raw[i] == '{')
        i++
        skipWs()
        if (i < n && raw[i] == '}') return keys
        while (i < n) {
            skipWs()
            keys.add(readJsonString())
            skipWs()
            assertTrue("Expected ':' after key at offset $i", i < n && raw[i] == ':')
            i++
            skipJsonValue()
            skipWs()
            if (i < n && raw[i] == ',') {
                i++
            } else if (i < n && raw[i] == '}') {
                i++
                break
            } else {
                error("Malformed top-level JSON object at offset $i")
            }
        }
        return keys
    }

    private fun parsePack(code: String): Pair<List<String>, Map<String, String>> {
        val raw = loadPackFile(code).readText(Charsets.UTF_8)
        val rawKeys = extractTopLevelJsonKeys(raw)
        val root = Json.parseToJsonElement(raw) as? JsonObject
        assertNotNull("$code.json root must be a JSON object", root)
        val map = LinkedHashMap<String, String>(root!!.size)
        for ((k, v) in root) {
            val prim = v as? JsonPrimitive
            assertNotNull("$code.json value for '$k' must be a JSON string", prim)
            assertTrue("$code.json value for '$k' must be a string literal", prim!!.isString)
            val str = prim.contentOrNull
            assertNotNull("$code.json value for '$k' must not be null", str)
            if (k.isNotEmpty()) {
                assertTrue("$code.json value for '$k' must not be empty", str!!.isNotEmpty())
            }
            map[k] = str!!
        }
        return rawKeys to map
    }

    private data class LocOccurrence(
        val file: String,
        val line: Int,
        val value: String,
        val hasArgs: Boolean,
        val hasInterpolation: Boolean,
    )

    private fun scanKotlinLocLiterals(): List<LocOccurrence> {
        val srcRoot = File(resolveAndroidMainDir(), "java/page/modex/app")
        assertTrue("Missing Kotlin source root: ${srcRoot.path}", srcRoot.isDirectory)
        val ktFiles =
            srcRoot
                .walkTopDown()
                .filter { it.isFile && it.extension == "kt" }
                .sortedBy { it.path }
                .toList()
        assertTrue("Expected Kotlin source files under ${srcRoot.path}", ktFiles.size >= 50)

        val out = ArrayList<LocOccurrence>(2500)
        for (file in ktFiles) {
            val rel = file.relativeTo(srcRoot).path
            val text = file.readText(Charsets.UTF_8)
            var i = 0
            val n = text.length
            var line = 1
            while (i < n) {
                val c = text[i]
                if (c == '\n') {
                    line++
                    i++
                    continue
                }
                // Line comment
                if (c == '/' && i + 1 < n && text[i + 1] == '/') {
                    while (i < n && text[i] != '\n') i++
                    continue
                }
                // Nested block comment
                if (c == '/' && i + 1 < n && text[i + 1] == '*') {
                    var depth = 1
                    i += 2
                    while (i < n && depth > 0) {
                        if (text[i] == '\n') {
                            line++
                            i++
                        } else if (text[i] == '/' && i + 1 < n && text[i + 1] == '*') {
                            depth++
                            i += 2
                        } else if (text[i] == '*' && i + 1 < n && text[i + 1] == '/') {
                            depth--
                            i += 2
                        } else {
                            i++
                        }
                    }
                    continue
                }
                // Char literal
                if (c == '\'') {
                    i++
                    if (i < n && text[i] == '\\') i += 2 else if (i < n) i++
                    if (i < n && text[i] == '\'') i++
                    continue
                }
                // Triple-quoted string
                if (i + 2 < n && text[i] == '"' && text[i + 1] == '"' && text[i + 2] == '"') {
                    val startLine = line
                    i += 3
                    val sb = StringBuilder()
                    var hasInterp = false
                    while (i < n) {
                        if (i + 2 < n && text[i] == '"' && text[i + 1] == '"' && text[i + 2] == '"') {
                            while (i + 3 < n && text[i + 3] == '"') {
                                sb.append('"')
                                i++
                            }
                            i += 3
                            break
                        }
                        if (text[i] == '\n') line++
                        if (
                            text[i] == '$' &&
                                i + 1 < n &&
                                (text[i + 1] == '{' || text[i + 1].isLetter() || text[i + 1] == '_')
                        ) {
                            hasInterp = true
                        }
                        sb.append(text[i])
                        i++
                    }
                    checkLocSuffix(text, i, rel, startLine, sb.toString(), hasInterp, out)
                    continue
                }
                // Standard string literal
                if (c == '"') {
                    val startLine = line
                    i++
                    val sb = StringBuilder()
                    var hasInterp = false
                    while (i < n) {
                        val ch = text[i]
                        if (ch == '\n') {
                            line++
                            sb.append(ch)
                            i++
                        } else if (ch == '\\' && i + 1 < n) {
                            when (val nxt = text[i + 1]) {
                                'n' -> sb.append('\n')
                                't' -> sb.append('\t')
                                'r' -> sb.append('\r')
                                '"' -> sb.append('"')
                                '\\' -> sb.append('\\')
                                '$' -> sb.append('$')
                                'b' -> sb.append('\b')
                                '\'' -> sb.append('\'')
                                'u' -> {
                                    if (i + 5 < n) {
                                        val hex = text.substring(i + 2, i + 6)
                                        val code = hex.toIntOrNull(16)
                                        if (code != null) {
                                            sb.append(code.toChar())
                                            i += 4
                                        } else {
                                            sb.append("\\u")
                                        }
                                    } else {
                                        sb.append("\\u")
                                    }
                                }
                                else -> sb.append('\\').append(nxt)
                            }
                            i += 2
                        } else if (ch == '"') {
                            i++
                            break
                        } else if (
                            ch == '$' &&
                                i + 1 < n &&
                                (text[i + 1] == '{' || text[i + 1].isLetter() || text[i + 1] == '_')
                        ) {
                            hasInterp = true
                            if (text[i + 1] == '{') {
                                var depth = 1
                                sb.append("\${")
                                i += 2
                                while (i < n && depth > 0) {
                                    when (text[i]) {
                                        '{' -> depth++
                                        '}' -> depth--
                                        '\n' -> line++
                                    }
                                    sb.append(text[i])
                                    i++
                                }
                            } else {
                                sb.append(ch)
                                i++
                            }
                        } else {
                            sb.append(ch)
                            i++
                        }
                    }
                    checkLocSuffix(text, i, rel, startLine, sb.toString(), hasInterp, out)
                    continue
                }
                i++
            }
        }
        return out
    }

    private fun checkLocSuffix(
        text: String,
        pos: Int,
        rel: String,
        line: Int,
        value: String,
        hasInterp: Boolean,
        out: MutableList<LocOccurrence>,
    ) {
        if (pos + 4 > text.length) return
        if (!text.startsWith(".loc", pos)) return
        val after = pos + 4
        if (after < text.length && (text[after].isLetterOrDigit() || text[after] == '_')) return
        var j = after
        while (j < text.length && text[j].isWhitespace()) j++
        val hasArgs = j < text.length && text[j] == '('
        out.add(LocOccurrence(rel, line, value, hasArgs, hasInterp))
    }

    // Matches Java String.format specifiers (avoiding false positives on prose like "≥20% 剩余")
    private val formatSpecRegex =
        Regex("""%(?:(\d+)\$)?([-+#0,(]*|\s(?=[0-9.]*[dfegoxDFEGX]))(\d*)(?:\.(\d+))?([sdfoxegcbahntSDFOXEGCAHNT%])""")

    private data class FormatSpec(val argIndex: Int, val conversion: Char)

    private fun extractFormatSpecs(template: String): List<FormatSpec> {
        val specs = ArrayList<FormatSpec>()
        var autoIdx = 0
        for (m in formatSpecRegex.findAll(template)) {
            val conv = m.groupValues[5].single()
            if (conv == '%') continue
            val explicitIdx = m.groupValues[1].toIntOrNull()
            val idx = explicitIdx ?: ++autoIdx
            specs.add(FormatSpec(idx, conv.lowercaseChar()))
        }
        return specs.sortedWith(compareBy({ it.argIndex }, { it.conversion }))
    }

    private fun buildSampleArgs(specs: List<FormatSpec>): Array<Any> {
        val maxIdx = specs.maxOfOrNull { it.argIndex } ?: return emptyArray()
        val byIndex = HashMap<Int, Char>()
        for (spec in specs) {
            byIndex.putIfAbsent(spec.argIndex, spec.conversion)
        }
        return Array(maxIdx) { zeroBased ->
            when (byIndex[zeroBased + 1]) {
                'd', 'o', 'x' -> 42
                'f', 'e', 'g', 'a' -> 12.5
                'b' -> true
                'c' -> 'A'
                else -> "sample"
            }
        }
    }

    @Test
    fun jsonPacksAreValidWithZeroDuplicateKeysAndExactKeyAlignment() {
        val codes = listOf("en", "zh-Hant", "ja")
        val maps = LinkedHashMap<String, Map<String, String>>()

        for (code in codes) {
            val (rawKeys, parsed) = parsePack(code)
            val seen = HashSet<String>(rawKeys.size)
            val duplicates = rawKeys.filter { !seen.add(it) }
            assertEquals("Duplicate JSON keys in $code.json: $duplicates", emptyList<String>(), duplicates)
            assertEquals("$code.json raw key count should match parsed map size", rawKeys.size, parsed.size)
            assertTrue("$code.json should contain all Modex localization keys", parsed.size >= 1600)
            maps[code] = parsed
        }

        val enKeys = maps.getValue("en").keys
        val hantKeys = maps.getValue("zh-Hant").keys
        val jaKeys = maps.getValue("ja").keys

        assertEquals("zh-Hant missing keys compared to en", emptySet<String>(), enKeys - hantKeys)
        assertEquals("zh-Hant extra keys compared to en", emptySet<String>(), hantKeys - enKeys)
        assertEquals("ja missing keys compared to en", emptySet<String>(), enKeys - jaKeys)
        assertEquals("ja extra keys compared to en", emptySet<String>(), jaKeys - enKeys)
        assertEquals(enKeys.size, hantKeys.size)
        assertEquals(enKeys.size, jaKeys.size)
    }

    @Test
    fun allKotlinLocLiteralsAndDynamicKeysExistInAllPacks() {
        val occurrences = scanKotlinLocLiterals()
        assertTrue("Expected >1500 .loc occurrences across Android Kotlin files", occurrences.size > 1500)

        val interpolated = occurrences.filter { it.hasInterpolation }
        assertEquals(
            "Do not use Kotlin string interpolation before .loc (use .loc(args) instead): $interpolated",
            emptyList<LocOccurrence>(),
            interpolated,
        )

        val staticKeys = occurrences.map { it.value }.toSet()
        val dynamicKeys =
            buildSet {
                // Fault enum notes displayed via e.notice().loc / Fault.X.note.loc
                Fault.entries.forEach { add(it.note) }
                // FontSizeScale, UserBubbleStyle, ShareCardPreset display names
                FontSizeScale.entries.forEach { add(it.displayName) }
                UserBubbleStyle.entries.forEach { add(it.displayName) }
                ShareCardPreset.entries.forEach { add(it.displayName) }
                // Usage Chart & UsageExportTheme titles
                addAll(listOf("近 14 日趋势", "近 20 周热力图", "暮云", "晴空", "极夜"))
                // Home grouping/status, Settings keys, Workspace modes, Transcript tool names
                addAll(
                    listOf(
                        "全部",
                        "运行中",
                        "待处理",
                        "异常",
                        "未读",
                        "空闲",
                        "不分组",
                        "项目",
                        "状态",
                        "跟随系统",
                        "浅色",
                        "深色",
                        "首选模型",
                        "次选模型",
                        "可用模型",
                        "仅电脑端",
                        "随对话开放",
                        "仅名称",
                        "单行摘要",
                        "展开",
                        "省略",
                        "追加到本轮",
                        "排队等待",
                        "运行命令",
                        "读取文件",
                        "浏览目录",
                        "搜索代码",
                        "查看图像",
                        "生成图像",
                        "搜索网页",
                        "等待",
                        "子代理任务",
                        "工具调用",
                        "本会话改动",
                        "搜索文件",
                        "报告",
                        "海报",
                        "代码审查",
                        "定位修复",
                        "架构拆解",
                        "快速问答",
                    )
                )
            }

        val requiredKeys = staticKeys + dynamicKeys
        val packs =
            mapOf(
                "en" to parsePack("en").second,
                "zh-Hant" to parsePack("zh-Hant").second,
                "ja" to parsePack("ja").second,
            )

        for ((code, dict) in packs) {
            val missing = requiredKeys - dict.keys
            assertEquals(
                "$code.json is missing ${missing.size} required keys: ${missing.take(20)}",
                emptySet<String>(),
                missing,
            )
        }
    }

    @Test
    fun allFormatTemplatesHaveExactSpecifierParityAndFormatSafely() {
        val locales =
            listOf(
                "en" to Locale.US,
                "zh-Hant" to Locale.TRADITIONAL_CHINESE,
                "ja" to Locale.JAPANESE,
            )
        val packs = locales.associate { (code, _) -> code to parsePack(code).second }
        val allKeys = packs.getValue("en").keys

        var formatKeyCount = 0
        for (sourceKey in allKeys) {
            val srcSpecs = extractFormatSpecs(sourceKey)
            if (srcSpecs.isEmpty()) continue
            formatKeyCount++
            val sampleArgs = buildSampleArgs(srcSpecs)

            // Verify source itself formats cleanly
            val zhFormatted = String.format(Locale.SIMPLIFIED_CHINESE, sourceKey, *sampleArgs)
            assertTrue(zhFormatted.isNotEmpty())

            for ((code, locale) in locales) {
                val translated = packs.getValue(code).getValue(sourceKey)
                val targetSpecs = extractFormatSpecs(translated)
                assertEquals(
                    "Format specifier mismatch in $code.json for key '$sourceKey' -> '$translated'",
                    srcSpecs,
                    targetSpecs,
                )
                val formatted =
                    try {
                        String.format(locale, translated, *sampleArgs)
                    } catch (e: Exception) {
                        throw AssertionError(
                            "String.format failed in $code.json for key '$sourceKey' -> '$translated': ${e.message}",
                            e,
                        )
                    }
                assertTrue("Formatted output must not be empty for $code:'$sourceKey'", formatted.isNotEmpty())
            }
        }
        assertTrue("Expected >150 format-containing keys verified", formatKeyCount > 150)
    }

    @Test
    fun qualityAuditNoSimplifiedLeaksInZhHantNoCjkInEnNoBrandLeaks() {
        val en = parsePack("en").second
        val hant = parsePack("zh-Hant").second
        val ja = parsePack("ja").second

        val cjkRegex = Regex("""[\u4E00-\u9FFF]""")
        val enWithCjk = en.entries.filter { cjkRegex.containsMatchIn(it.value) }
        assertEquals("en.json must not contain CJK characters: $enWithCjk", emptyList<Any>(), enWithCjk)

        // Every CJK character in zh-Hant.json must be encodable in Big5 (standard Traditional Chinese)
        val big5Encoder = Charset.forName("Big5").newEncoder()
        val nonTradHits = ArrayList<String>()
        for ((k, v) in hant) {
            val badChars = v.filter { it in '\u4E00'..'\u9FFF' && !big5Encoder.canEncode(it) }
            if (badChars.isNotEmpty()) {
                nonTradHits.add("$k -> $v (bad: $badChars)")
            }
        }
        assertEquals(
            "zh-Hant.json contains non-Traditional CJK characters: $nonTradHits",
            emptyList<String>(),
            nonTradHits,
        )

        val allowedAttributionKeys =
            setOf(
                "Copyright (c) 2026 Antigravity Mobile Contributors — 分组设置、配对主机管理、Markdown 渲染引擎、长图/报告导出与工具看板组件改编自 Multigravity。",
                "Modex 使用 Multigravity 的原生交互与部分界面实现，并遵循以下开源组件许可协议。",
            )
        val forbiddenTokens = listOf("Multigravity", "Antigravity", "iOS", "iPhone", "iPad")
        for ((code, dict) in listOf("en" to en, "zh-Hant" to hant, "ja" to ja)) {
            for ((k, v) in dict) {
                if (k in allowedAttributionKeys) continue
                for (token in forbiddenTokens) {
                    if (v.contains(token, ignoreCase = true) && !k.contains(token, ignoreCase = true)) {
                        fail("Unexpected '$token' in $code.json for key '$k' -> '$v'")
                    }
                }
            }
        }
    }

    @Test
    fun appLangNormalizationAndSystemResolutionWorkAcrossLocales() {
        // Explicit preference normalization
        assertEquals(L10n.AppLang.SYSTEM, L10n.AppLang.fromPref(null))
        assertEquals(L10n.AppLang.SYSTEM, L10n.AppLang.fromPref(""))
        assertEquals(L10n.AppLang.SYSTEM, L10n.AppLang.fromPref("system"))
        assertEquals(L10n.AppLang.SYSTEM, L10n.AppLang.fromPref("fr-FR"))
        assertEquals(L10n.AppLang.ZH, L10n.AppLang.fromPref("zh"))
        assertEquals(L10n.AppLang.ZH, L10n.AppLang.fromPref("zh-CN"))
        assertEquals(L10n.AppLang.ZH, L10n.AppLang.fromPref("zh_CN"))
        assertEquals(L10n.AppLang.ZH, L10n.AppLang.fromPref("zh-Hans"))
        assertEquals(L10n.AppLang.ZH, L10n.AppLang.fromPref("zh-Hans-CN"))
        assertEquals(L10n.AppLang.ZH_HANT, L10n.AppLang.fromPref("zh-Hant"))
        assertEquals(L10n.AppLang.ZH_HANT, L10n.AppLang.fromPref("zh-TW"))
        assertEquals(L10n.AppLang.ZH_HANT, L10n.AppLang.fromPref("zh_TW"))
        assertEquals(L10n.AppLang.ZH_HANT, L10n.AppLang.fromPref("zh-HK"))
        assertEquals(L10n.AppLang.ZH_HANT, L10n.AppLang.fromPref("zh-MO"))
        assertEquals(L10n.AppLang.ZH_HANT, L10n.AppLang.fromPref("zh-Hant-TW"))
        assertEquals(L10n.AppLang.ZH_HANT, L10n.AppLang.fromPref("traditional"))
        assertEquals(L10n.AppLang.EN, L10n.AppLang.fromPref("en"))
        assertEquals(L10n.AppLang.EN, L10n.AppLang.fromPref("en-US"))
        assertEquals(L10n.AppLang.EN, L10n.AppLang.fromPref("en_GB"))
        assertEquals(L10n.AppLang.JA, L10n.AppLang.fromPref("ja"))
        assertEquals(L10n.AppLang.JA, L10n.AppLang.fromPref("ja-JP"))

        // System locale resolution
        L10n.setLanguage(L10n.AppLang.SYSTEM)

        Locale.setDefault(Locale.SIMPLIFIED_CHINESE)
        assertEquals(L10n.AppLang.ZH, L10n.currentLang)
        assertTrue(L10n.isSimplifiedChinese)
        assertTrue(L10n.isChinese)

        Locale.setDefault(Locale.forLanguageTag("zh-Hans-TW"))
        assertEquals(L10n.AppLang.ZH, L10n.currentLang)

        Locale.setDefault(Locale.TAIWAN)
        assertEquals(L10n.AppLang.ZH_HANT, L10n.currentLang)
        assertTrue(L10n.isTraditionalChinese)
        assertTrue(L10n.isChinese)

        Locale.setDefault(Locale.forLanguageTag("zh-HK"))
        assertEquals(L10n.AppLang.ZH_HANT, L10n.currentLang)

        Locale.setDefault(Locale.forLanguageTag("zh-Hant"))
        assertEquals(L10n.AppLang.ZH_HANT, L10n.currentLang)

        Locale.setDefault(Locale.JAPAN)
        assertEquals(L10n.AppLang.JA, L10n.currentLang)
        assertTrue(L10n.isJapanese)

        Locale.setDefault(Locale.US)
        assertEquals(L10n.AppLang.EN, L10n.currentLang)
        assertTrue(L10n.isEnglish)

        // Unsupported system locales fall back to English (never Chinese)
        Locale.setDefault(Locale.FRANCE)
        assertEquals(L10n.AppLang.EN, L10n.currentLang)
        assertEquals("Settings", "设置".loc)
    }

    @Test
    fun zhHansPassthroughUsesZeroDiskIoAndLazyLoadsSinglePackOnly() {
        // 1. Simplified Chinese returns source verbatim without loading any JSON pack
        L10n.clearPackCache()
        L10n.setLanguage(L10n.AppLang.ZH)
        assertEquals("设置", "设置".loc)
        assertEquals("执行计划  2/5", "执行计划  %1\$d/%2\$d".loc(2, 5))
        assertEquals(
            "ZH passthrough must perform zero JSON pack loading",
            emptySet<L10n.AppLang>(),
            L10n.loadedLangsForTest(),
        )

        // 2. English loads ONLY en.json
        L10n.clearPackCache()
        L10n.setLanguage(L10n.AppLang.EN)
        assertEquals("Settings", "设置".loc)
        assertEquals("Execution Plan  2/5", "执行计划  %1\$d/%2\$d".loc(2, 5))
        assertEquals("Context usage high (85%)", "上下文占用较高 (%d%%)".loc(85))
        assertEquals("Computer time UTC+08:00", localizedZoneName(8 * 3600L))
        assertEquals(setOf(L10n.AppLang.EN), L10n.loadedLangsForTest())

        // 3. Traditional Chinese loads ONLY zh-Hant.json
        L10n.clearPackCache()
        L10n.setLanguage(L10n.AppLang.ZH_HANT)
        assertEquals("設定", "设置".loc)
        assertEquals("執行計畫  2/5", "执行计划  %1\$d/%2\$d".loc(2, 5))
        assertEquals("電腦時間 UTC+08:00", localizedZoneName(8 * 3600L))
        assertEquals(setOf(L10n.AppLang.ZH_HANT), L10n.loadedLangsForTest())

        // 4. Japanese loads ONLY ja.json (no EN fallback needed when key exists in ja.json)
        L10n.clearPackCache()
        L10n.setLanguage(L10n.AppLang.JA)
        assertEquals("設定", "设置".loc)
        assertEquals("実行プラン  2/5", "执行计划  %1\$d/%2\$d".loc(2, 5))
        assertEquals("「demo」をアンインストールしますか？", "%s「%s」？".loc("卸载".loc, "demo"))
        assertEquals("PC 時刻 UTC+08:00", localizedZoneName(8 * 3600L))
        assertEquals(setOf(L10n.AppLang.JA), L10n.loadedLangsForTest())
    }

    @Test
    fun overrideDirectoryAndClearPackCacheHotReload() {
        val tmpDir = Files.createTempDirectory("modex-l10n-override-").toFile()
        try {
            File(tmpDir, "en.json").writeText("""{"设置": "Custom Preferences"}""", Charsets.UTF_8)
            L10n.setOverrideDirectoryForTest(tmpDir)
            L10n.setLanguage(L10n.AppLang.EN)
            assertEquals("Custom Preferences", "设置".loc)

            File(tmpDir, "en.json").writeText("""{"设置": "Updated Preferences"}""", Charsets.UTF_8)
            // Cached until clearPackCache
            assertEquals("Custom Preferences", "设置".loc)
            L10n.clearPackCache(L10n.AppLang.EN)
            assertEquals("Updated Preferences", "设置".loc)

            // Removing override restores bundled asset
            L10n.setOverrideDirectoryForTest(null)
            assertEquals("Settings", "设置".loc)
        } finally {
            tmpDir.deleteRecursively()
        }
    }

    @Test
    fun allFaultNotesAndNoticeCallsUseLocalization() {
        val srcRoot = File(resolveAndroidMainDir(), "java/page/modex/app")
        val noteRegex = Regex("""\b(?:Fault\.[A-Z_]+|fault)\.note\b(?!\.loc\b)""")
        val noticeRegex = Regex("""\.notice\(\)(?!\.loc\b)""")
        val offenders = mutableListOf<String>()
        srcRoot
            .walkTopDown()
            .filter { it.isFile && it.extension == "kt" && it.name != "Protocol.kt" }
            .sortedBy { it.path }
            .forEach { file ->
                val rel = file.relativeTo(srcRoot).path
                file.readLines(Charsets.UTF_8).forEachIndexed { idx, line ->
                    val trimmed = line.trim()
                    if (trimmed.startsWith("//") || trimmed.startsWith("*")) return@forEachIndexed
                    if (noteRegex.containsMatchIn(line) || noticeRegex.containsMatchIn(line)) {
                        offenders.add("$rel:${idx + 1}: $trimmed")
                    }
                }
            }
        assertEquals(
            "Found unlocalized Fault.note / .notice() display calls: $offenders",
            emptyList<String>(),
            offenders,
        )
    }
}
