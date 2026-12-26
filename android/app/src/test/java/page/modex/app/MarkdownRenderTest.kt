package page.modex.app

import android.content.ComponentCallbacks2
import androidx.compose.ui.graphics.Color
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import page.modex.app.markdown.CodeSyntaxHighlighter
import page.modex.app.markdown.KaTeXRenderEngine
import page.modex.app.markdown.LaTeXDocumentConverter
import page.modex.app.markdown.MERMAID_DARK_THEME_VARIABLES_JS
import page.modex.app.markdown.MERMAID_LIGHT_THEME_VARIABLES_JS
import page.modex.app.markdown.MERMAID_SCRIPT_URL
import page.modex.app.markdown.MERMAID_STRICT_CSP_META_TAG
import page.modex.app.markdown.MarkdownAlertType
import page.modex.app.markdown.MarkdownBlock
import page.modex.app.markdown.MarkdownParser
import page.modex.app.markdown.MathSymbolProcessor
import page.modex.app.markdown.MermaidRenderEngine
import page.modex.app.markdown.TableColumnAlignment
import page.modex.app.markdown.TaskCheckState
import page.modex.app.markdown.buildMermaidHtml
import page.modex.app.markdown.escapeJsStringForInlineScript
import page.modex.app.markdown.isAllowedMermaidAssetUrl
import page.modex.app.markdown.parseTaskListItem

class MarkdownRenderTest {

    // -------------------------------------------------------------------------
    // 1. MathSymbolProcessor
    // -------------------------------------------------------------------------

    @Test
    fun mathSymbolProcessor_splitsInlineMathAndProtectsCurrencyShellAndCodeSpans() {
        val text =
            "Price is \$100 to \$200, env \$HOME/bin, code `\$x^2\$`, inline \$\\alpha + \\beta\$ and \\(E = mc^2\\)."
        val segments = MathSymbolProcessor.splitInlineMathPreservingCodeSpans(text)
        val mathSegments = segments.filterIsInstance<MathSymbolProcessor.InlineMathSegment.Math>()

        assertEquals(2, mathSegments.size)
        assertEquals("\\alpha + \\beta", mathSegments[0].latex)
        assertFalse(mathSegments[0].isDisplay)
        assertEquals("E = mc^2", mathSegments[1].latex)
        assertFalse(mathSegments[1].isDisplay)

        // Plain prose without math triggers zero complex inline formulas (fast-path).
        assertTrue(MathSymbolProcessor.complexInlineFormulas("Plain text without math.").isEmpty())
        assertTrue(MathSymbolProcessor.complexInlineFormulas("Cost is \$15 and \$30 today.").isEmpty())
        assertTrue(MathSymbolProcessor.complexInlineFormulas("Check `\$x + y\$` in code.").isEmpty())
    }

    @Test
    fun mathSymbolProcessor_sanitizesAndConvertsUnicodeCleanly() {
        val sanitized =
            MathSymbolProcessor.sanitizeForKaTeX(
                """$$\begin{multline} \mathbbm{R} + \mathds{N} \label{eq:1} \eqref{eq:2} \end{multline}$$"""
            )
        assertFalse(sanitized.contains("\\label"))
        assertFalse(sanitized.contains("multline"))
        assertTrue(sanitized.contains("\\begin{gather}"))
        assertTrue(sanitized.contains("\\mathbb{R}"))
        assertTrue(sanitized.contains("\\mathbb{N}"))
        assertTrue(sanitized.contains("(\\text{eq:2})"))

        val unicode = MathSymbolProcessor.cleanMathExpression("""\frac{\alpha + \beta}{2} \le \infty""")
        assertTrue(unicode.contains("α"))
        assertTrue(unicode.contains("β"))
        assertTrue(unicode.contains("≤"))
        assertTrue(unicode.contains("∞"))
        assertTrue(unicode.contains("/"))
    }

    @Test
    fun mathSymbolProcessor_splitsLongBreakableInlineLatexSafely() {
        val longExpr = """a_1 + a_2 + a_3 + b_1 + b_2 = c_1 + c_2"""
        val chunks = MathSymbolProcessor.splitBreakableInlineLatex(longExpr)
        assertTrue("Long top-level sum should split into wrap-safe chunks", chunks.size >= 2)
        assertTrue(
            "Binary/relation trailing chunks should append {} for TeX spacing",
            chunks.first().renderLatex.endsWith("{}"),
        )

        // Grouped expressions inside \frac{...}{...} must never split mid-group.
        val grouped = """\frac{a_1 + a_2 + a_3 + a_4}{b_1 + b_2 + b_3 + b_4}"""
        assertEquals(1, MathSymbolProcessor.splitBreakableInlineLatex(grouped).size)
    }

    // -------------------------------------------------------------------------
    // 2. LaTeXDocumentConverter
    // -------------------------------------------------------------------------

    @Test
    fun latexDocumentConverter_classifiesPureFormulaDocumentAndPlainCode() {
        val pureFrac = LaTeXDocumentConverter.classifyLatexCodeBlock("""\frac{a^2 + b^2}{c^2}""")
        assertTrue(pureFrac is LaTeXDocumentConverter.LatexCodeBlockKind.PureFormula)

        val pureAlign =
            LaTeXDocumentConverter.classifyLatexCodeBlock(
                """
                \begin{align*}
                x &= 1 + 2 \\
                y &= 3 + 4
                \end{align*}
                """.trimIndent()
            )
        assertTrue(pureAlign is LaTeXDocumentConverter.LatexCodeBlockKind.PureFormula)

        val docWithMath =
            LaTeXDocumentConverter.classifyLatexCodeBlock(
                """
                \documentclass{article}
                \begin{document}
                \section{Energy}
                Einstein wrote ${'$'}E = mc^2${'$'} and
                \begin{equation}
                F = ma
                \end{equation}
                \end{document}
                """.trimIndent()
            )
        assertTrue(docWithMath is LaTeXDocumentConverter.LatexCodeBlockKind.DocumentWithMath)

        val plainDocNoMath =
            LaTeXDocumentConverter.classifyLatexCodeBlock(
                """
                \documentclass{article}
                \begin{document}
                \section{Hello}
                Just plain prose without formulas.
                \end{document}
                """.trimIndent()
            )
        assertTrue(plainDocNoMath is LaTeXDocumentConverter.LatexCodeBlockKind.PlainCode)
    }

    @Test
    fun latexDocumentConverter_toMarkdownPreservesMathAndBlocksUnsafeHref() {
        val tex =
            """
            \documentclass{article}
            \title{Modex Notes}
            \begin{document}
            \section{Overview}
            \textbf{Bold} with ${'$'}x^2 + 1${'$'} and \href{javascript:alert(1)}{Click} and \href{https://modex.page}{Modex}.
            \begin{itemize}
              \item First item
              \item Second item
            \end{itemize}
            \end{document}
            """.trimIndent()

        val md = LaTeXDocumentConverter.toMarkdown(tex)
        assertTrue(md.contains("# Modex Notes"))
        assertTrue(md.contains("## Overview"))
        assertTrue(md.contains("**Bold**"))
        assertTrue(md.contains("${'$'}x^2 + 1${'$'}"))
        assertTrue(md.contains("[Modex](https://modex.page)"))
        assertFalse("Unsafe javascript: href must never become a Markdown link", md.contains("javascript:"))
        assertTrue(md.contains("- First item"))
        assertTrue(md.contains("- Second item"))
    }

    // -------------------------------------------------------------------------
    // 3. MarkdownParser & Task Checkboxes
    // -------------------------------------------------------------------------

    @Test
    fun markdownParser_emitsMathBlocksMermaidCheckboxesFrontmatterAlertsCarouselsAndTables() {
        val doc =
            """
            ---
            title: Spec
            version: 2
            ---

            # Heading 1

            $$
            \int_0^1 x^2 \, dx = \frac{1}{3}
            $$

            \[ a^2 + b^2 = c^2 \]

            \begin{align}
            x &= 1 \\
            y &= 2
            \end{align}

            ```mermaid
            graph TD
              A[Start] --> B[End]
            ```

            - [ ] Pending task
            - [x] Finished task
              - [/] Nested in-progress task

            > [!IMPORTANT]
            > Keep zero magenta across themes.

            | Name | Score |
            | :--- | ---: |
            | Alpha | 100 |

            ```carousel
            <!-- slide: First -->
            Slide 1 body
            <!-- slide: Second -->
            Slide 2 body
            ```
            """.trimIndent()

        val blocks = MarkdownParser.parse(doc)

        assertTrue(blocks.first() is MarkdownBlock.Frontmatter)
        assertEquals(1, blocks.filterIsInstance<MarkdownBlock.Heading>().size)

        val mathBlocks = blocks.filterIsInstance<MarkdownBlock.MathBlock>()
        assertEquals(3, mathBlocks.size)
        assertTrue(mathBlocks[0].latex.contains("\\int_0^1"))
        assertEquals("a^2 + b^2 = c^2", mathBlocks[1].latex)
        assertTrue(mathBlocks[2].latex.startsWith("\\begin{align}"))

        val mermaidBlocks =
            blocks.filterIsInstance<MarkdownBlock.CodeBlock>().filter { it.lang == "mermaid" }
        assertEquals(1, mermaidBlocks.size)
        assertTrue(mermaidBlocks[0].isClosed)
        assertTrue(mermaidBlocks[0].code.contains("A[Start] --> B[End]"))

        val bullet = blocks.filterIsInstance<MarkdownBlock.BulletList>().single()
        assertEquals(3, bullet.items.size)
        val t0 = parseTaskListItem(bullet.items[0])
        val t1 = parseTaskListItem(bullet.items[1])
        val t2 = parseTaskListItem(bullet.items[2])
        assertEquals(TaskCheckState.UNCHECKED, t0.state)
        assertEquals("Pending task", t0.content)
        assertEquals(TaskCheckState.CHECKED, t1.state)
        assertEquals("Finished task", t1.content)
        assertEquals(TaskCheckState.IN_PROGRESS, t2.state)
        assertEquals("Nested in-progress task", t2.content)
        assertEquals(1, bullet.indents[2])

        val alert = blocks.filterIsInstance<MarkdownBlock.Alert>().single()
        assertEquals(MarkdownAlertType.IMPORTANT, alert.type)
        assertTrue(alert.content.contains("Keep zero magenta"))

        val table = blocks.filterIsInstance<MarkdownBlock.Table>().single()
        assertEquals(listOf("Name", "Score"), table.headers)
        assertEquals(
            listOf(TableColumnAlignment.LEADING, TableColumnAlignment.TRAILING),
            table.alignments,
        )

        val carousel = blocks.filterIsInstance<MarkdownBlock.Carousel>().single()
        assertEquals(2, carousel.slides.size)
        assertEquals("First", carousel.slides[0].title)
        assertEquals("Second", carousel.slides[1].title)
    }

    // -------------------------------------------------------------------------
    // 4. KaTeX & Mermaid Security (CSP, WebViewAssetLoader Allowlist, Breakout)
    // -------------------------------------------------------------------------

    @Test
    fun katexRendererHtml_enforcesStrictCspAppAssetsOriginAndZeroInlineScripts() {
        val html = KaTeXRenderEngine.RENDERER_HTML
        assertTrue(html.contains(KaTeXRenderEngine.KATEX_STRICT_CSP_META_TAG))
        assertTrue(KaTeXRenderEngine.KATEX_STRICT_CSP_META_TAG.contains("default-src 'none';"))
        assertTrue(
            KaTeXRenderEngine.KATEX_STRICT_CSP_META_TAG.contains(
                "script-src 'self' https://appassets.androidplatform.net;"
            )
        )
        assertFalse(html.contains("file://", ignoreCase = true))
        assertTrue(
            html.contains("""href="https://appassets.androidplatform.net/assets/katex/katex.min.css"""")
        )
        assertTrue(
            html.contains("""src="https://appassets.androidplatform.net/assets/katex/katex.min.js"""")
        )
        assertTrue(
            html.contains("""src="https://appassets.androidplatform.net/assets/katex/mhchem.min.js"""")
        )
        assertTrue(
            html.contains("""src="https://appassets.androidplatform.net/assets/katex/bootstrap.js"""")
        )

        val scriptTags =
            Regex("""<script\b[^>]*>""", RegexOption.IGNORE_CASE).findAll(html).map { it.value }.toList()
        assertEquals(3, scriptTags.size)
        scriptTags.forEach { tag ->
            assertTrue(
                "Every KaTeX script tag must load from appassets origin: $tag",
                tag.contains("""src="https://appassets.androidplatform.net/assets/katex/"""),
            )
        }
        assertEquals(2, Regex("""trust:\s*false""").findAll(KaTeXRenderEngine.BOOTSTRAP_JS).count())
    }

    @Test
    fun katexAssetAllowlist_permitsOnlyBundledKatexAssetsAndDeniesTraversalOrExternalHosts() {
        val css =
            KaTeXRenderEngine.resolveKaTeXAsset(
                "https",
                "appassets.androidplatform.net",
                "/assets/katex/katex.min.css",
            )
        assertNotNull(css)
        assertEquals("katex/katex.min.css", css!!.assetPath)
        assertEquals("text/css", css.mimeType)

        val js =
            KaTeXRenderEngine.resolveKaTeXAsset(
                "https",
                "appassets.androidplatform.net",
                "/assets/katex/katex.min.js",
            )
        assertNotNull(js)
        assertEquals("katex/katex.min.js", js!!.assetPath)

        val mhchem =
            KaTeXRenderEngine.resolveKaTeXAsset(
                "https",
                "appassets.androidplatform.net",
                "/assets/katex/mhchem.min.js",
            )
        assertNotNull(mhchem)
        assertEquals("katex/mhchem.min.js", mhchem!!.assetPath)

        val bootstrap =
            KaTeXRenderEngine.resolveKaTeXAsset(
                "https",
                "appassets.androidplatform.net",
                "/assets/katex/bootstrap.js",
            )
        assertNotNull(bootstrap)
        assertNull(bootstrap!!.assetPath)
        assertNotNull(bootstrap.inlineBody)

        val font =
            KaTeXRenderEngine.resolveKaTeXAsset(
                "https",
                "appassets.androidplatform.net",
                "/assets/katex/fonts/KaTeX_Main-Regular.woff2",
            )
        assertNotNull(font)
        assertEquals("katex/fonts/KaTeX_Main-Regular.woff2", font!!.assetPath)
        assertEquals("font/woff2", font.mimeType)

        val denied =
            listOf(
                Triple("http", "appassets.androidplatform.net", "/assets/katex/katex.min.js"),
                Triple("file", "", "/android_asset/katex/katex.min.js"),
                Triple("https", "evil.example.com", "/assets/katex/katex.min.js"),
                Triple("https", "appassets.androidplatform.net", "/assets/mermaid.min.js"),
                Triple("https", "appassets.androidplatform.net", "/assets/i18n/en.json"),
                Triple("https", "appassets.androidplatform.net", "/assets/katex/LICENSE"),
                Triple("https", "appassets.androidplatform.net", "/assets/katex/../mermaid.min.js"),
                Triple(
                    "https",
                    "appassets.androidplatform.net",
                    "/assets/katex/fonts/%2e%2e/katex.min.js",
                ),
                Triple(
                    "https",
                    "appassets.androidplatform.net",
                    "/assets/katex/fonts/KaTeX_Main-Regular.js",
                ),
                Triple("https", "appassets.androidplatform.net", "/assets/katex/katex.min.js?q=1"),
                Triple("https", "appassets.androidplatform.net", "/assets/katex/katex.min.js#h"),
                Triple("https", "appassets.androidplatform.net", "/assets/katex/katex.min.js\u0000"),
            )
        for ((scheme, host, path) in denied) {
            assertNull(
                "Expected 403 denial for $scheme://$host$path",
                KaTeXRenderEngine.resolveKaTeXAsset(scheme, host, path),
            )
        }
    }

    @Test
    fun katexCallEscapingCacheAndTrimGuards_areSafe() {
        val malicious = """\text{</script><script>alert(1)</script>}""" + "\u2028\u2029"
        val singleCall =
            KaTeXRenderEngine.buildRenderFormulaCall(
                reqId = 42L,
                latex = malicious,
                displayMode = true,
                fontSizeSp = Float.NaN,
                colorHex = "#000000</script>",
            )
        assertFalse(singleCall.contains("</script>", ignoreCase = true))
        assertFalse(singleCall.contains('<'))
        assertFalse(singleCall.contains('>'))
        assertFalse(singleCall.contains('\u2028'))
        assertFalse(singleCall.contains('\u2029'))
        assertFalse(singleCall.contains("NaN"))
        assertTrue(singleCall.contains("14.0"))

        val batchCall =
            KaTeXRenderEngine.buildRenderBatchCall(
                reqId = 99L,
                items =
                    listOf(
                        KaTeXRenderEngine.BatchJsItem(malicious, true, 16f),
                        KaTeXRenderEngine.BatchJsItem("x^2", false, Float.POSITIVE_INFINITY),
                    ),
            )
        assertFalse(batchCall.contains("</script>", ignoreCase = true))
        assertFalse(batchCall.contains("Infinity"))

        val rows = KaTeXRenderEngine.parseBatchRowsPayload("1,4,6,120,38,9.50;0;D;S")
        assertEquals(4, rows.size)
        assertTrue(rows[0].ok)
        assertEquals(120f, rows[0].widthCss, 0.01f)
        assertFalse(rows[1].ok || rows[1].deferred || rows[1].fallbackSingle)
        assertTrue(rows[2].deferred)
        assertTrue(rows[3].fallbackSingle)

        assertFalse(KaTeXRenderEngine.shouldAllowDiskCacheRead(isMainThread = true))
        assertTrue(KaTeXRenderEngine.shouldAllowDiskCacheRead(isMainThread = false))
        assertTrue(
            KaTeXRenderEngine.shouldCacheNegativeResult(
                rendered = false,
                isSyntaxError = true,
                webViewAlive = true,
                crashGenUnchanged = true,
            )
        )
        assertFalse(
            KaTeXRenderEngine.shouldCacheNegativeResult(
                rendered = false,
                isSyntaxError = false,
                webViewAlive = true,
                crashGenUnchanged = true,
            )
        )
        assertTrue(KaTeXRenderEngine.isValidReadyPageUrl("https://appassets.androidplatform.net/assets/katex/"))
        assertFalse(KaTeXRenderEngine.isValidReadyPageUrl("about:blank"))
        assertFalse(KaTeXRenderEngine.isValidReadyPageUrl("chrome-error://chromewebdata/"))

        @Suppress("DEPRECATION")
        assertTrue(KaTeXRenderEngine.shouldReleaseWebViewOnTrim(ComponentCallbacks2.TRIM_MEMORY_COMPLETE))
        @Suppress("DEPRECATION")
        assertFalse(KaTeXRenderEngine.shouldReleaseWebViewOnTrim(ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN))
    }

    @Test
    fun mermaidSecurityCspAllowlistBreakoutAndLifecyclePolicies_areSafe() {
        assertTrue(
            isAllowedMermaidAssetUrl(
                "https",
                "appassets.androidplatform.net",
                "/assets/mermaid.min.js",
            )
        )
        assertFalse(
            isAllowedMermaidAssetUrl(
                "http",
                "appassets.androidplatform.net",
                "/assets/mermaid.min.js",
            )
        )
        assertFalse(
            isAllowedMermaidAssetUrl(
                "https",
                "evil.example.com",
                "/assets/mermaid.min.js",
            )
        )
        assertFalse(
            isAllowedMermaidAssetUrl(
                "https",
                "appassets.androidplatform.net",
                "/assets/katex/katex.min.js",
            )
        )
        assertFalse(
            isAllowedMermaidAssetUrl(
                "https",
                "appassets.androidplatform.net",
                "/assets/../mermaid.min.js",
            )
        )

        val payload = """graph TD; A["</script><script>alert(1)</script>"] --> B"""
        val html = buildMermaidHtml(code = payload, isDark = true, isFullscreen = false)
        assertTrue(html.contains(MERMAID_STRICT_CSP_META_TAG))
        assertTrue(MermaidRenderEngine.OFFSCREEN_HOST_HTML.contains(MERMAID_STRICT_CSP_META_TAG))
        assertTrue(html.contains("""<script src="$MERMAID_SCRIPT_URL"></script>"""))
        assertFalse(html.contains("file:///android_asset"))
        assertTrue(html.contains("""\u003c/script\u003e\u003cscript\u003ealert(1)\u003c/script\u003e"""))
        assertFalse(html.contains("<script>alert(1)</script>"))
        assertEquals(2, Regex("</script>", RegexOption.IGNORE_CASE).findAll(html).count())

        val escaped = escapeJsStringForInlineScript("a</script>\u2028\u2029")
        assertFalse(escaped.contains('<') || escaped.contains('>') || escaped.contains('\u2028'))

        assertEquals(25_000L, MermaidRenderEngine.WEBVIEW_IDLE_RELEASE_MS)
        assertTrue(MermaidRenderEngine.canReleaseIdleWebView(true, 0, 0))
        assertFalse(MermaidRenderEngine.canReleaseIdleWebView(true, 1, 0))
        @Suppress("DEPRECATION")
        assertTrue(
            MermaidRenderEngine.shouldReleaseWebViewOnTrim(ComponentCallbacks2.TRIM_MEMORY_BACKGROUND)
        )
        @Suppress("DEPRECATION")
        assertFalse(
            MermaidRenderEngine.shouldReleaseWebViewOnTrim(ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN)
        )
    }

    // -------------------------------------------------------------------------
    // 5. Inline Math Layout, Syntax Highlighting & Zero-Magenta Color Redline
    // -------------------------------------------------------------------------

    @Test
    fun inlineMathLayout_alignsBaselineAndCapsWideFormulas() {
        val wide =
            computeInlineMathLayout(
                widthDp = 500f,
                heightDp = 28f,
                baselineFromBottomDp = 8f,
                bodyFontSizeDp = 15f,
                maxWidthDp = 250f,
            )
        assertEquals(250f, wide.placeholderWidthDp, 0.01f)
        assertTrue(wide.placeholderHeightDp < 24f)

        val tall =
            computeInlineMathLayout(
                widthDp = 96f,
                heightDp = 34f,
                baselineFromBottomDp = 13f,
                bodyFontSizeDp = 15f,
                maxWidthDp = 320f,
            )
        assertTrue(tall.padTopDp >= 1.5f)
        assertTrue(tall.padBottomDp >= 1.5f)
    }

    @Test
    fun syntaxHighlighterAndMermaidThemes_enforceZeroMagentaPurplePinkRedline() {
        // Verify syntax highlighting produces span styles across languages.
        val kotlinHighlighted =
            CodeSyntaxHighlighter.highlight(
                code = """val answer = 42 // comment""",
                language = "kotlin",
                isDark = true,
                cacheResult = false,
            )
        assertTrue(kotlinHighlighted.spanStyles.isNotEmpty())

        val plainHighlighted =
            CodeSyntaxHighlighter.highlight(
                code = "plain output",
                language = "txt",
                isDark = false,
                cacheResult = false,
            )
        assertTrue(plainHighlighted.spanStyles.isEmpty())

        fun assertNotMagentaPurpleOrPink(label: String, r: Int, g: Int, b: Int) {
            // Purple/violet/magenta/pink hues have both red and blue significantly elevated over green
            // (specifically B > G and R > G + 6). Pure Indigo has R <= G < B; pure Red/Amber has G >= B or low B.
            val isPurpleOrMagenta = (b > g + 8) && (r > g + 6)
            val isPink = (r > 180) && (b > 130) && (r > g + 35) && (b > g + 15)
            assertFalse(
                "Color redline violation (purple/magenta/pink) for $label: rgb($r,$g,$b)",
                isPurpleOrMagenta || isPink,
            )
        }

        fun assertComposeColorSafe(label: String, c: Color) {
            assertNotMagentaPurpleOrPink(
                label,
                (c.red * 255f).toInt(),
                (c.green * 255f).toInt(),
                (c.blue * 255f).toInt(),
            )
        }

        for ((name, pal) in
            listOf(
                "dark" to CodeSyntaxHighlighter.darkPalette,
                "light" to CodeSyntaxHighlighter.lightPalette,
            )) {
            assertComposeColorSafe("$name.keyword", pal.keyword)
            assertComposeColorSafe("$name.string", pal.string)
            assertComposeColorSafe("$name.comment", pal.comment)
            assertComposeColorSafe("$name.number", pal.number)
            assertComposeColorSafe("$name.typeName", pal.typeName)
            assertComposeColorSafe("$name.function", pal.function)
            assertComposeColorSafe("$name.property", pal.property)
            assertComposeColorSafe("$name.diffAdd", pal.diffAdd)
            assertComposeColorSafe("$name.diffDel", pal.diffDel)
        }

        val languages =
            listOf(
                "",
                "kotlin",
                "swift",
                "java",
                "python",
                "typescript",
                "tsx",
                "javascript",
                "jsx",
                "go",
                "rust",
                "c",
                "cpp",
                "csharp",
                "bash",
                "zsh",
                "sql",
                "graphql",
                "json",
                "yaml",
                "toml",
                "html",
                "xml",
                "css",
                "scss",
                "diff",
                "markdown",
                "latex",
                "math",
                "mermaid",
                "dockerfile",
                "proto",
                "terraform",
                "txt",
            )
        for (lang in languages) {
            for (dark in listOf(false, true)) {
                val style = CodeSyntaxHighlighter.resolveLanguageStyle(lang, dark)
                assertComposeColorSafe("lang=$lang(dark=$dark)", style.color)
            }
        }

        val hexRegex = Regex("""#([0-9a-fA-F]{6})\b""")
        for ((themeName, js) in
            listOf(
                "mermaid.dark" to MERMAID_DARK_THEME_VARIABLES_JS,
                "mermaid.light" to MERMAID_LIGHT_THEME_VARIABLES_JS,
            )) {
            val matches = hexRegex.findAll(js).toList()
            assertTrue("$themeName must define explicit hex theme colors", matches.size >= 20)
            for (m in matches) {
                val hex = m.groupValues[1]
                val rgb = hex.toInt(16)
                val r = (rgb shr 16) and 0xFF
                val g = (rgb shr 8) and 0xFF
                val b = rgb and 0xFF
                assertNotMagentaPurpleOrPink("$themeName:#$hex", r, g, b)
            }
        }
    }

    @Test
    fun offlineKatexAndMermaidAssets_areBundledInApkAssets() {
        val candidates =
            listOf(
                File("src/main/assets"),
                File("app/src/main/assets"),
                File("android/app/src/main/assets"),
            )
        val assetsDir = candidates.firstOrNull { it.isDirectory }
        assertNotNull("Expected Android assets directory", assetsDir)

        assertTrue(File(assetsDir, "mermaid.min.js").isFile)
        assertTrue(File(assetsDir, "katex/katex.min.js").isFile)
        assertTrue(File(assetsDir, "katex/katex.min.css").isFile)
        assertTrue(File(assetsDir, "katex/mhchem.min.js").isFile)
        assertTrue(File(assetsDir, "katex/LICENSE").isFile)

        val fontsDir = File(assetsDir, "katex/fonts")
        assertTrue(fontsDir.isDirectory)
        val woff2Count = fontsDir.listFiles()?.count { it.isFile && it.name.endsWith(".woff2") } ?: 0
        assertEquals("Expected all 20 KaTeX woff2 font files", 20, woff2Count)
    }
}
