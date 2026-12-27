// Adapted from Multigravity for Android, MIT. See assets/Multigravity-LICENSE.txt.
package page.modex.app.markdown

import android.annotation.SuppressLint
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.ViewGroup
import android.webkit.JavascriptInterface
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.spring
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.DisableSelection
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.AccountTree
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.Fullscreen
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Warning
import androidx.compose.material.icons.rounded.ZoomIn
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.webkit.WebViewAssetLoader
import java.io.ByteArrayInputStream
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.delay
import page.modex.app.LocalFontScale
import page.modex.app.RI
import page.modex.app.copyText
import page.modex.app.loc
import page.modex.app.paint

enum class MermaidViewMode {
    DIAGRAM,
    CODE;

    val label: String
        get() =
            when (this) {
                DIAGRAM -> "图表".loc
                CODE -> "代码".loc
            }
}

/**
 * Interactive Mermaid architecture / sequence / flowchart card powered by the shared offscreen
 * [MermaidRenderEngine] with `"图表"`/`"代码"` toggle, Copy button, syntax-error fallback, and
 * fullscreen interactive pinch-zoom Dialog.
 */
@Composable
fun MermaidDiagramView(
    code: String,
    selectable: Boolean = true,
    modifier: Modifier = Modifier,
) {
    val c = paint
    val context = LocalContext.current
    val bodyScale = LocalFontScale.current.coerceIn(0.75f, 1.5f)
    val isDark = c.dark

    var viewMode by remember(code) { mutableStateOf(MermaidViewMode.DIAGRAM) }
    var diagramHeightDp by remember(code) { mutableStateOf(220.dp) }
    var renderError by remember(code, isDark) { mutableStateOf<String?>(null) }
    var isFullscreen by remember { mutableStateOf(false) }
    var isCopied by remember { mutableStateOf(false) }

    LaunchedEffect(isCopied) {
        if (isCopied) {
            delay(1800L)
            isCopied = false
        }
    }

    val shape = RoundedCornerShape(12.dp)

    Column(
        modifier =
            modifier
                .fillMaxWidth()
                .clip(shape)
                .background(c.card)
                .border(0.7.dp, c.line, shape)
                .animateContentSize(spring(dampingRatio = 0.82f))
    ) {
        // Top Header Bar
        DisableSelection {
            Row(
                modifier =
                    Modifier.fillMaxWidth()
                        .background(c.soft.copy(alpha = 0.7f))
                        .padding(horizontal = 12.dp, vertical = 7.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Icon(
                        imageVector = RI.AccountTree,
                        contentDescription = null,
                        tint = c.teal,
                        modifier = Modifier.size(14.dp),
                    )
                    Text(
                        text = "MERMAID",
                        color = c.teal,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                        fontFamily = FontFamily.Monospace,
                    )
                }

                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    // Segmented Switcher: 图表 / 代码
                    Row(
                        modifier =
                            Modifier.clip(RoundedCornerShape(7.dp))
                                .background(c.card.copy(alpha = 0.7f))
                                .padding(2.dp)
                    ) {
                        MermaidViewMode.entries.forEach { mode ->
                            val isSelected = viewMode == mode
                            Box(
                                modifier =
                                    Modifier.clip(RoundedCornerShape(5.dp))
                                        .background(if (isSelected) c.soft else Color.Transparent)
                                        .clickable { viewMode = mode }
                                        .padding(horizontal = 8.dp, vertical = 3.dp),
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(
                                    text = mode.label,
                                    color = if (isSelected) c.ink else c.muted,
                                    fontSize = 11.sp,
                                    fontWeight =
                                        if (isSelected) FontWeight.SemiBold else FontWeight.Normal,
                                    maxLines = 1,
                                    softWrap = false,
                                )
                            }
                        }
                    }

                    // Fullscreen button (only in diagram mode without error)
                    if (viewMode == MermaidViewMode.DIAGRAM && renderError == null) {
                        Box(
                            modifier =
                                Modifier.clip(RoundedCornerShape(6.dp))
                                    .clickable { isFullscreen = true }
                                    .padding(4.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                imageVector = RI.Fullscreen,
                                contentDescription = "全屏查看".loc,
                                tint = c.sub,
                                modifier = Modifier.size(16.dp),
                            )
                        }
                    }

                    // Copy Button
                    Row(
                        modifier =
                            Modifier.clip(RoundedCornerShape(6.dp))
                                .clickable {
                                    val formatted = if (code.endsWith("\n")) code else "$code\n"
                                    context.copyText(formatted)
                                    isCopied = true
                                }
                                .padding(horizontal = 6.dp, vertical = 3.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Icon(
                            imageVector = if (isCopied) RI.Check else RI.ContentCopy,
                            contentDescription = "复制".loc,
                            tint = if (isCopied) c.accent else c.sub,
                            modifier = Modifier.size(13.dp),
                        )
                        Text(
                            text = if (isCopied) "已复制".loc else "复制".loc,
                            color = if (isCopied) c.accent else c.sub,
                            fontSize = 11.sp,
                            maxLines = 1,
                            softWrap = false,
                        )
                    }
                }
            }
        }

        HorizontalDivider(color = c.line.copy(alpha = 0.55f), thickness = 0.5.dp)

        if (viewMode == MermaidViewMode.DIAGRAM) {
            if (renderError != null) {
                Column(
                    modifier = Modifier.fillMaxWidth().padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Icon(
                                imageVector = RI.Warning,
                                contentDescription = null,
                                tint = c.amber,
                                modifier = Modifier.size(15.dp),
                            )
                            Text(
                                text = "Mermaid 语法解析失败".loc,
                                color = c.ink,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.SemiBold,
                            )
                        }
                        Text(
                            text = "查看源码".loc,
                            color = c.accent,
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Medium,
                            modifier = Modifier.clickable { viewMode = MermaidViewMode.CODE },
                        )
                    }

                    Text(
                        text = renderError ?: "未知错误".loc,
                        color = c.sub,
                        fontSize = 11.sp,
                        fontFamily = FontFamily.Monospace,
                        lineHeight = 15.sp,
                    )
                }
            } else {
                BoxWithConstraints(modifier = Modifier.fillMaxWidth()) {
                    val density = LocalDensity.current
                    val availableWidthDp = maxWidth.value.coerceIn(220f, 960f)
                    val bucketW =
                        remember(availableWidthDp) {
                            MermaidRenderEngine.bucketWidthDp(availableWidthDp)
                        }
                    var offscreenOutcome by
                        remember(code, isDark, bucketW) {
                            mutableStateOf(MermaidRenderEngine.cachedOutcome(code, isDark, bucketW))
                        }
                    LaunchedEffect(code, isDark, bucketW) {
                        val existing = MermaidRenderEngine.cachedOutcome(code, isDark, bucketW)
                        if (existing != null) {
                            offscreenOutcome = existing
                            if (existing is MermaidRenderOutcome.SyntaxError) {
                                renderError = existing.message
                            }
                            return@LaunchedEffect
                        }
                        val rendered =
                            MermaidRenderEngine.render(
                                context = context,
                                code = code,
                                isDark = isDark,
                                maxWidthDp = availableWidthDp,
                                density = density.density,
                            )
                        offscreenOutcome = rendered
                        if (rendered is MermaidRenderOutcome.SyntaxError) {
                            renderError = rendered.message
                        }
                    }

                    when (val outcome = offscreenOutcome) {
                        is MermaidRenderOutcome.Success -> {
                            val d = outcome.diagram
                            val targetH = d.heightDp.dp.coerceIn(120.dp, 520.dp)
                            Box(
                                modifier =
                                    Modifier.fillMaxWidth()
                                        .height(targetH)
                                        .clickable { isFullscreen = true },
                                contentAlignment = Alignment.Center,
                            ) {
                                Image(
                                    bitmap = d.imageBitmap,
                                    contentDescription = "Mermaid 架构图".loc,
                                    contentScale = ContentScale.Fit,
                                    modifier =
                                        Modifier.fillMaxSize()
                                            .padding(horizontal = 4.dp, vertical = 4.dp),
                                )
                                Row(
                                    modifier =
                                        Modifier.align(Alignment.BottomEnd)
                                            .padding(8.dp)
                                            .clip(CircleShape)
                                            .background(c.card.copy(alpha = 0.88f))
                                            .border(0.6.dp, c.line, CircleShape)
                                            .padding(horizontal = 8.dp, vertical = 3.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                                ) {
                                    Icon(
                                        imageVector = RI.ZoomIn,
                                        contentDescription = null,
                                        tint = c.muted,
                                        modifier = Modifier.size(11.dp),
                                    )
                                    Text(
                                        text = "全屏查看".loc,
                                        color = c.sub,
                                        fontSize = 10.sp,
                                        fontWeight = FontWeight.Medium,
                                        maxLines = 1,
                                        softWrap = false,
                                    )
                                }
                            }
                        }

                        MermaidRenderOutcome.FallbackToInlineWebView -> {
                            Box(
                                modifier = Modifier.fillMaxWidth().height(diagramHeightDp),
                                contentAlignment = Alignment.BottomEnd,
                            ) {
                                MermaidWebViewContainer(
                                    code = code,
                                    isDark = isDark,
                                    isFullscreen = false,
                                    modifier = Modifier.fillMaxSize(),
                                    onHeightMeasured = { hPx ->
                                        val dpVal = with(density) { hPx.toDp() }
                                        diagramHeightDp = dpVal.coerceIn(120.dp, 520.dp)
                                    },
                                    onError = { err -> renderError = err },
                                )
                                Row(
                                    modifier =
                                        Modifier.padding(8.dp)
                                            .clip(CircleShape)
                                            .background(c.card.copy(alpha = 0.88f))
                                            .border(0.6.dp, c.line, CircleShape)
                                            .padding(horizontal = 8.dp, vertical = 3.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                                ) {
                                    Icon(
                                        imageVector = RI.ZoomIn,
                                        contentDescription = null,
                                        tint = c.muted,
                                        modifier = Modifier.size(11.dp),
                                    )
                                    Text(
                                        text = "双指可缩放".loc,
                                        color = c.sub,
                                        fontSize = 10.sp,
                                        fontWeight = FontWeight.Medium,
                                        maxLines = 1,
                                        softWrap = false,
                                    )
                                }
                            }
                        }

                        is MermaidRenderOutcome.SyntaxError -> {
                            Spacer(modifier = Modifier.height(1.dp))
                        }

                        null -> {
                            Box(
                                modifier = Modifier.fillMaxWidth().height(140.dp),
                                contentAlignment = Alignment.Center,
                            ) {
                                CircularProgressIndicator(
                                    modifier = Modifier.size(18.dp),
                                    strokeWidth = 2.dp,
                                    color = c.muted,
                                )
                            }
                        }
                    }
                }
            }
        } else {
            val trimmed = remember(code) { code.trimEnd() }
            val highlighted =
                remember(trimmed, isDark) {
                    CodeSyntaxHighlighter.highlight(trimmed, "mermaid", isDark)
                }
            val codeContent: @Composable () -> Unit = {
                CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
                    Box(
                        modifier =
                            Modifier.fillMaxWidth()
                                .horizontalScroll(rememberScrollState())
                                .padding(12.dp)
                    ) {
                        Text(
                            text = highlighted,
                            color = c.ink,
                            fontSize = (12.5f * bodyScale).sp,
                            fontFamily = FontFamily.Monospace,
                            lineHeight = (18f * bodyScale).sp,
                        )
                    }
                }
            }
            if (selectable) SelectionContainer(content = codeContent) else codeContent()
        }
    }

    // Fullscreen Interactive Pinch-Zoom Dialog
    if (isFullscreen) {
        Dialog(
            onDismissRequest = { isFullscreen = false },
            properties = DialogProperties(usePlatformDefaultWidth = false),
        ) {
            Surface(modifier = Modifier.fillMaxSize(), color = c.canvas) {
                Column(modifier = Modifier.fillMaxSize()) {
                    Row(
                        modifier =
                            Modifier.fillMaxWidth()
                                .statusBarsPadding()
                                .padding(horizontal = 8.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        IconButton(onClick = { isFullscreen = false }) {
                            Icon(
                                imageVector = Icons.AutoMirrored.Rounded.ArrowBack,
                                contentDescription = "返回".loc,
                                tint = c.ink,
                            )
                        }

                        Text(
                            text = "Mermaid 架构图".loc,
                            color = c.ink,
                            fontSize = 16.sp,
                            fontWeight = FontWeight.SemiBold,
                        )

                        TextButton(
                            onClick = {
                                val formatted = if (code.endsWith("\n")) code else "$code\n"
                                context.copyText(formatted)
                            }
                        ) {
                            Text(
                                text = "复制源码".loc,
                                color = c.accent,
                                fontSize = 13.sp,
                                fontWeight = FontWeight.Medium,
                            )
                        }
                    }

                    HorizontalDivider(color = c.line.copy(alpha = 0.55f))

                    MermaidWebViewContainer(
                        code = code,
                        isDark = isDark,
                        isFullscreen = true,
                        modifier = Modifier.fillMaxWidth().weight(1f),
                    )
                }
            }
        }
    }
}

private class MermaidInlineBridge(
    private val isReleased: AtomicBoolean,
    private val onHeightMeasured: () -> ((Int) -> Unit)?,
    private val onError: () -> ((String) -> Unit)?,
) {
    private val mainHandler = Handler(Looper.getMainLooper())

    @JavascriptInterface
    fun postSize(height: Int, width: Int) {
        if (isReleased.get()) return
        mainHandler.post {
            if (!isReleased.get()) {
                onHeightMeasured()?.invoke(height)
            }
        }
    }

    @JavascriptInterface
    fun postError(error: String) {
        if (isReleased.get()) return
        mainHandler.post {
            if (!isReleased.get()) {
                onError()?.invoke(error)
            }
        }
    }
}

@SuppressLint("SetJavaScriptEnabled")
@Composable
private fun MermaidWebViewContainer(
    code: String,
    isDark: Boolean = false,
    isFullscreen: Boolean = false,
    modifier: Modifier = Modifier,
    onHeightMeasured: ((Int) -> Unit)? = null,
    onError: ((String) -> Unit)? = null,
) {
    val c = paint
    val htmlContent =
        remember(code, isDark, isFullscreen) {
            buildMermaidHtml(code = code, isDark = isDark, isFullscreen = isFullscreen)
        }
    val latestOnHeightMeasured by rememberUpdatedState(onHeightMeasured)
    val latestOnError by rememberUpdatedState(onError)
    val isReleased = remember { AtomicBoolean(false) }
    var renderCrashed by remember(code, isDark, isFullscreen) { mutableStateOf(false) }
    var reloadGeneration by remember(code, isDark, isFullscreen) { mutableIntStateOf(0) }

    if (renderCrashed) {
        Box(modifier = modifier.padding(12.dp), contentAlignment = Alignment.Center) {
            Row(
                modifier =
                    Modifier.clip(RoundedCornerShape(10.dp))
                        .background(c.card)
                        .border(0.7.dp, c.line, RoundedCornerShape(10.dp))
                        .clickable {
                            renderCrashed = false
                            reloadGeneration++
                        }
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(
                    imageVector = RI.Refresh,
                    contentDescription = null,
                    tint = c.accent,
                    modifier = Modifier.size(16.dp),
                )
                Text(
                    text = "网页渲染已重置，点击重新加载".loc,
                    color = c.ink,
                    fontSize = 12.5.sp,
                    fontWeight = FontWeight.Medium,
                )
            }
        }
        return
    }

    key(reloadGeneration) {
        AndroidView(
            modifier = modifier,
            factory = { ctx ->
                isReleased.set(false)
                val container =
                    FrameLayout(ctx).apply {
                        layoutParams =
                            ViewGroup.LayoutParams(
                                ViewGroup.LayoutParams.MATCH_PARENT,
                                ViewGroup.LayoutParams.MATCH_PARENT,
                            )
                    }
                val created = WebViewSafety.createSafeWebView(ctx, "MermaidDiagramView")
                if (created == null) {
                    renderCrashed = true
                    return@AndroidView container
                }
                try {
                    val appContext = ctx.applicationContext ?: ctx
                    val assetLoader =
                        WebViewAssetLoader.Builder()
                            .setDomain(MERMAID_SYNTHETIC_HOST)
                            .addPathHandler(
                                "/assets/",
                                WebViewAssetLoader.AssetsPathHandler(appContext),
                            )
                            .build()
                    created.apply {
                        layoutParams =
                            FrameLayout.LayoutParams(
                                ViewGroup.LayoutParams.MATCH_PARENT,
                                ViewGroup.LayoutParams.MATCH_PARENT,
                            )
                        setBackgroundColor(android.graphics.Color.TRANSPARENT)
                        isVerticalScrollBarEnabled = false
                        isHorizontalScrollBarEnabled = true

                        webViewClient =
                            object : WebViewClient() {
                                override fun shouldOverrideUrlLoading(
                                    view: WebView?,
                                    request: WebResourceRequest?,
                                ): Boolean = true

                                override fun shouldInterceptRequest(
                                    view: WebView?,
                                    request: WebResourceRequest?,
                                ): WebResourceResponse? {
                                    val reqUrl = request?.url
                                    val scheme = reqUrl?.scheme?.lowercase().orEmpty()
                                    val rawPath = reqUrl?.encodedPath ?: reqUrl?.path
                                    if (isAllowedMermaidAssetUrl(scheme, reqUrl?.host, rawPath)) {
                                        val loaderStream =
                                            reqUrl?.let {
                                                runCatching {
                                                        assetLoader.shouldInterceptRequest(it)?.data
                                                    }
                                                    .getOrNull()
                                            }
                                        return try {
                                            val stream =
                                                loaderStream
                                                    ?: appContext.assets.open("mermaid.min.js")
                                            WebResourceResponse(
                                                "application/javascript",
                                                "UTF-8",
                                                200,
                                                "OK",
                                                mapOf(
                                                    "Cache-Control" to
                                                        "public, max-age=86400, immutable"
                                                ),
                                                stream,
                                            )
                                        } catch (t: Throwable) {
                                            Log.w(
                                                "MermaidDiagramView",
                                                "Failed to load bundled mermaid.min.js",
                                                t,
                                            )
                                            WebResourceResponse(
                                                "text/plain",
                                                "UTF-8",
                                                404,
                                                "Not Found",
                                                emptyMap(),
                                                ByteArrayInputStream(ByteArray(0)),
                                            )
                                        }
                                    }
                                    if (
                                        (scheme == "data" && request?.isForMainFrame == true) ||
                                            scheme == "blob"
                                    ) {
                                        return super.shouldInterceptRequest(view, request)
                                    }
                                    return WebResourceResponse(
                                        "text/plain",
                                        "UTF-8",
                                        403,
                                        "Forbidden",
                                        emptyMap(),
                                        ByteArrayInputStream(ByteArray(0)),
                                    )
                                }

                                override fun onRenderProcessGone(
                                    view: WebView?,
                                    detail: RenderProcessGoneDetail?,
                                ): Boolean {
                                    Log.w(
                                        "MermaidDiagramView",
                                        "Mermaid WebView render process gone (didCrash=${detail?.didCrash()})",
                                    )
                                    if (isReleased.compareAndSet(false, true)) {
                                        view?.let { wv ->
                                            WebViewSafety.releaseSafeWebView(
                                                wv,
                                                listOf("AndroidBridge"),
                                                clearTouchListener = false,
                                            )
                                        }
                                    }
                                    renderCrashed = true
                                    return true
                                }
                            }

                        settings.apply {
                            javaScriptEnabled = true
                            domStorageEnabled = false
                            @Suppress("DEPRECATION")
                            databaseEnabled = false
                            allowFileAccess = false
                            allowContentAccess = false
                            @Suppress("DEPRECATION")
                            allowFileAccessFromFileURLs = false
                            @Suppress("DEPRECATION")
                            allowUniversalAccessFromFileURLs = false
                            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                            loadWithOverviewMode = true
                            useWideViewPort = true
                            builtInZoomControls = true
                            displayZoomControls = false
                            cacheMode = WebSettings.LOAD_DEFAULT
                        }

                        addJavascriptInterface(
                            MermaidInlineBridge(
                                isReleased = isReleased,
                                onHeightMeasured = { latestOnHeightMeasured },
                                onError = { latestOnError },
                            ),
                            "AndroidBridge",
                        )

                        tag = htmlContent
                        loadDataWithBaseURL(
                            MERMAID_BASE_URL,
                            htmlContent,
                            "text/html",
                            "UTF-8",
                            null,
                        )
                    }
                    container.addView(created)
                } catch (t: Throwable) {
                    Log.w("MermaidDiagramView", "Mermaid WebView configuration failed", t)
                    WebViewSafety.releaseSafeWebView(
                        created,
                        listOf("AndroidBridge"),
                        clearTouchListener = false,
                    )
                    renderCrashed = true
                }
                container
            },
            update = { container ->
                if (!isReleased.get()) {
                    val webView = container.getChildAt(0) as? WebView ?: return@AndroidView
                    if (webView.tag != htmlContent) {
                        runCatching {
                            webView.tag = htmlContent
                            webView.loadDataWithBaseURL(
                                MERMAID_BASE_URL,
                                htmlContent,
                                "text/html",
                                "UTF-8",
                                null,
                            )
                        }
                    }
                }
            },
            onRelease = { container ->
                if (!isReleased.compareAndSet(false, true)) return@AndroidView
                (container.getChildAt(0) as? WebView)?.let { webView ->
                    WebViewSafety.releaseSafeWebView(
                        webView,
                        listOf("AndroidBridge"),
                        clearTouchListener = false,
                    )
                }
                runCatching { container.removeAllViews() }
            },
        )
    }
}

/**
 * Builds HTML template bundling Mermaid.js served via [WebViewAssetLoader] behind a strict CSP
 * and Slate/Indigo/Teal `themeVariables` (zero magenta/purple/pink).
 */
internal fun buildMermaidHtml(code: String, isDark: Boolean, isFullscreen: Boolean): String {
    val escapedCodeJson = escapeJsStringForInlineScript(code)
    val escapedLoadErrorJson = escapeJsStringForInlineScript("未能加载 mermaid.min.js 引擎".loc)
    val themeVars =
        if (isDark) MERMAID_DARK_THEME_VARIABLES_JS else MERMAID_LIGHT_THEME_VARIABLES_JS

    return """
        <!DOCTYPE html>
        <html>
        <head>
          <meta charset="utf-8">
          $MERMAID_STRICT_CSP_META_TAG
          <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=5.0, user-scalable=yes">
          <style>
            :root {
              color-scheme: ${if (isDark) "dark" else "light"};
            }
            * {
              box-sizing: border-box;
              -webkit-touch-callout: none;
            }
            html, body {
              margin: 0;
              padding: 0;
              width: 100%;
              min-height: 100%;
              background: transparent;
              font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif;
              display: flex;
              justify-content: center;
              align-items: center;
            }
            #wrapper {
              width: 100%;
              display: flex;
              justify-content: center;
              align-items: center;
              padding: ${if (isFullscreen) "24px 16px" else "12px 8px"};
              overflow-x: auto;
              -webkit-overflow-scrolling: touch;
            }
            #container {
              display: block;
              width: 100%;
              max-width: 100%;
              text-align: center;
            }
            svg {
              max-width: 100%;
              height: auto !important;
              display: block;
              margin: 0 auto;
            }
            ${if (isFullscreen) "body.fullscreen svg { max-width: 95vw; }" else ""}
          </style>
          <script src="$MERMAID_SCRIPT_URL"></script>
        </head>
        <body class="${if (isFullscreen) "fullscreen" else ""}">
          <div id="wrapper">
            <div id="container"></div>
          </div>
          <script>
            (function() {
              const isDark = ${if (isDark) "true" else "false"};
              const rawCode = $escapedCodeJson;

              function reportError(err) {
                if (window.AndroidBridge && window.AndroidBridge.postError) {
                  window.AndroidBridge.postError(String(err));
                }
              }
              function reportSize(h, w) {
                if (window.AndroidBridge && window.AndroidBridge.postSize) {
                  window.AndroidBridge.postSize(Math.round(h), Math.round(w));
                }
              }

              if (typeof mermaid === 'undefined') {
                reportError($escapedLoadErrorJson);
                return;
              }

              $MERMAID_REPAIR_JS

              try {
                mermaid.initialize({
                  startOnLoad: false,
                  securityLevel: 'strict',
                  theme: isDark ? 'dark' : 'default',
                  themeVariables: $themeVars
                });

                function cleanupMermaidTemp(id) {
                  if (id) {
                    ['d' + id, id, 'i' + id].forEach(function(elId) {
                      const el = document.getElementById(elId);
                      if (el) el.remove();
                    });
                  }
                  document.querySelectorAll('body > [id^="dmermaid_"], body > svg[id^="mermaid_"], body > iframe[id^="imermaid_"]').forEach(function(el) {
                    el.remove();
                  });
                }

                function doRender(targetCode, isRetry) {
                  const id = 'mermaid_' + Math.random().toString(36).substring(2, 9);
                  mermaid.render(id, targetCode).then(function(result) {
                    cleanupMermaidTemp(id);
                    const container = document.getElementById('container');
                    container.innerHTML = result.svg;

                    setTimeout(function() {
                      let h = 200, w = 300;
                      const svgEl = container.querySelector('svg');
                      if (svgEl) {
                        const rect = svgEl.getBoundingClientRect();
                        h = Math.ceil(rect.height || svgEl.clientHeight || 200) + 20;
                        w = Math.ceil(rect.width || svgEl.clientWidth || 300);
                      } else {
                        h = Math.ceil(document.body.scrollHeight || 200);
                      }
                      reportSize(h, w);
                    }, 60);
                  }).catch(function(err) {
                    cleanupMermaidTemp(id);
                    if (!isRetry) {
                      const repaired = repairMermaid(targetCode);
                      if (repaired && repaired !== targetCode) {
                        doRender(repaired, true);
                        return;
                      }
                    }
                    const msg = (err && err.message) ? err.message : String(err);
                    reportError(msg);
                  });
                }

                if (typeof mermaid.parse === 'function') {
                  Promise.resolve().then(function() {
                    return mermaid.parse(rawCode);
                  }).then(function(ok) {
                    if (ok === false) throw new Error('Mermaid syntax error');
                    doRender(rawCode, false);
                  }).catch(function(parseErr) {
                    const repaired = repairMermaid(rawCode);
                    if (repaired && repaired !== rawCode) {
                      Promise.resolve().then(function() {
                        return mermaid.parse(repaired);
                      }).then(function(ok) {
                        if (ok === false) throw parseErr;
                        doRender(repaired, true);
                      }).catch(function(retryParseErr) {
                        const msg = (retryParseErr && retryParseErr.message) ? retryParseErr.message : String(retryParseErr);
                        reportError(msg);
                      });
                    } else {
                      const msg = (parseErr && parseErr.message) ? parseErr.message : String(parseErr);
                      reportError(msg);
                    }
                  });
                } else {
                  doRender(rawCode, false);
                }
              } catch (e) {
                reportError(String(e));
              }
            })();
          </script>
        </body>
        </html>
    """.trimIndent()
}
