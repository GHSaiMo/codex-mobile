package page.modex.app

import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.unit.*
import androidx.core.content.ContextCompat
import coil.compose.AsyncImage
import coil.request.ImageRequest
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

private const val ALBUM_RECENTS = "__recents__"
private const val ALBUM_FAVORITES = "__favorites__"

private data class AlbumBucket(
    val id: String,
    val title: String,
    val count: Int,
    val cover: Uri?,
)

private data class MediaLibraryData(
    val albums: List<AlbumBucket>,
    val urisByAlbum: Map<String, List<Uri>>,
)

private fun imagePermissions(): Array<String> =
    when {
        Build.VERSION.SDK_INT >= 34 ->
            arrayOf(
                Manifest.permission.READ_MEDIA_IMAGES,
                Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED,
            )
        Build.VERSION.SDK_INT >= 33 -> arrayOf(Manifest.permission.READ_MEDIA_IMAGES)
        else -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
    }

private fun hasAnyImageAccess(context: Context): Boolean {
    fun ok(p: String) = ContextCompat.checkSelfPermission(context, p) == PackageManager.PERMISSION_GRANTED
    return when {
        Build.VERSION.SDK_INT >= 34 ->
            ok(Manifest.permission.READ_MEDIA_IMAGES) || ok(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
        Build.VERSION.SDK_INT >= 33 -> ok(Manifest.permission.READ_MEDIA_IMAGES)
        else -> ok(Manifest.permission.READ_EXTERNAL_STORAGE)
    }
}

private fun localizeAlbumTitle(raw: String?): String {
    val t = raw?.trim().orEmpty()
    return when {
        t.isEmpty() -> "其他相册".loc
        t.equals("Camera", ignoreCase = true) -> "相机".loc
        t.equals("Screenshots", ignoreCase = true) -> "截屏".loc
        t.equals("Download", ignoreCase = true) -> "下载".loc
        else -> t
    }
}

private suspend fun queryDevicePhotos(context: Context): MediaLibraryData =
    withContext(Dispatchers.IO) {
        val recents = mutableListOf<Uri>()
        val favorites = mutableListOf<Uri>()
        val buckets = LinkedHashMap<String, MutableList<Uri>>()
        val bucketNames = HashMap<String, String>()
        val supportsFav = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R

        val projection =
            if (supportsFav) {
                arrayOf(
                    MediaStore.Images.Media._ID,
                    MediaStore.Images.Media.BUCKET_ID,
                    MediaStore.Images.Media.BUCKET_DISPLAY_NAME,
                    MediaStore.Images.Media.IS_FAVORITE,
                )
            } else {
                arrayOf(
                    MediaStore.Images.Media._ID,
                    MediaStore.Images.Media.BUCKET_ID,
                    MediaStore.Images.Media.BUCKET_DISPLAY_NAME,
                )
            }
        val sort = "${MediaStore.Images.Media.DATE_ADDED} DESC, ${MediaStore.Images.Media._ID} DESC"

        runCatching {
            context.contentResolver
                .query(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, projection, null, null, sort)
                ?.use { c ->
                    val idCol = c.getColumnIndexOrThrow(MediaStore.Images.Media._ID)
                    val bidCol = c.getColumnIndex(MediaStore.Images.Media.BUCKET_ID)
                    val bnameCol = c.getColumnIndex(MediaStore.Images.Media.BUCKET_DISPLAY_NAME)
                    val favCol = if (supportsFav) c.getColumnIndex(MediaStore.Images.Media.IS_FAVORITE) else -1
                    var count = 0
                    while (c.moveToNext() && count < 600) {
                        count++
                        val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, c.getLong(idCol))
                        recents.add(uri)
                        if (favCol >= 0 && c.getInt(favCol) == 1) favorites.add(uri)
                        val bid = if (bidCol >= 0) c.getString(bidCol)?.takeIf { it.isNotBlank() } else null
                        if (bid != null) {
                            buckets.getOrPut(bid) { mutableListOf() }.add(uri)
                            if (bid !in bucketNames) {
                                bucketNames[bid] = localizeAlbumTitle(if (bnameCol >= 0) c.getString(bnameCol) else null)
                            }
                        }
                    }
                }
        }

        val albums = mutableListOf<AlbumBucket>()
        val byAlbum = LinkedHashMap<String, List<Uri>>()
        albums.add(AlbumBucket(ALBUM_RECENTS, "最近项目".loc, recents.size, recents.firstOrNull()))
        byAlbum[ALBUM_RECENTS] = recents
        if (favorites.isNotEmpty()) {
            albums.add(AlbumBucket(ALBUM_FAVORITES, "收藏".loc, favorites.size, favorites.firstOrNull()))
            byAlbum[ALBUM_FAVORITES] = favorites
        }
        buckets.entries
            .sortedByDescending { it.value.size }
            .forEach { (bid, list) ->
                albums.add(AlbumBucket(bid, bucketNames[bid] ?: "相册".loc, list.size, list.firstOrNull()))
                byAlbum[bid] = list
            }
        MediaLibraryData(albums, byAlbum)
    }

/**
 * Default pull-up Attachment Picker Sheet (`!prefs.glassAttachmentPopover`):
 * - 4 top square action tiles (`文件`, `剪贴板`/`引用`, `文稿`, `相机`)
 * - Immediate 4-column MediaStore photo grid with slide-down album drawer, 6-photo limit,
 *   numbered blue selection badges, horizontal slide multi-select, centered `添加 (N)`, and
 *   single-photo `编辑` button routing to `QuickImageEditorSheet`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AttachmentPickerSheet(
    remainingSlots: Int,
    allowsImages: Boolean,
    canSearchFiles: Boolean,
    onDismiss: () -> Unit,
    onImportFile: () -> Unit,
    onPasteOrMention: () -> Unit,
    onOpenDocOrTemplates: () -> Unit,
    onOpenCamera: () -> Unit,
    onOpenSystemPhotoPicker: () -> Unit,
    onConfirmUris: (List<Uri>) -> Unit,
    onConfirmEditedPhoto: (Photo) -> Unit,
) {
    val ctx = LocalContext.current
    val haptic = LocalHapticFeedback.current
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    var permitted by remember { mutableStateOf(hasAnyImageAccess(ctx)) }
    var library by remember { mutableStateOf<MediaLibraryData?>(null) }
    var activeAlbumId by remember { mutableStateOf(ALBUM_RECENTS) }
    var showAlbumDrawer by remember { mutableStateOf(false) }
    var editingUri by remember { mutableStateOf<Uri?>(null) }
    val selectedUris = remember { mutableStateListOf<Uri>() }
    val gridState = rememberLazyGridState()

    val permissionLauncher =
        rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
            permitted = hasAnyImageAccess(ctx)
        }

    LaunchedEffect(permitted) {
        if (permitted) {
            library = queryDevicePhotos(ctx)
        }
    }

    val currentUris = library?.urisByAlbum?.get(activeAlbumId).orEmpty()
    val currentAlbumTitle =
        library?.albums?.firstOrNull { it.id == activeAlbumId }?.title ?: "最近项目".loc

    fun toggleUri(uri: Uri) {
        if (!allowsImages) return
        val existingIdx = selectedUris.indexOf(uri)
        if (existingIdx >= 0) {
            selectedUris.removeAt(existingIdx)
            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
        } else if (selectedUris.size < remainingSlots) {
            selectedUris.add(uri)
            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
        } else {
            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
        }
    }

    val hostTopInset = WindowInsets.safeDrawing.asPaddingValues().calculateTopPadding()
    val hostBottomInset = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        sheetMaxWidth = Dp.Unspecified,
        containerColor = Color.Transparent,
        contentColor = paint.ink,
        shape = RectangleShape,
        tonalElevation = 0.dp,
        dragHandle = null,
        contentWindowInsets = { WindowInsets(0, 0, 0, 0) },
        modifier = Modifier.fillMaxSize(),
    ) {
        TallSheetBody(
            containerColor = paint.group,
            onDismiss = onDismiss,
            minTopInset = hostTopInset,
            minBottomInset = hostBottomInset,
            full = true,
        ) {
            SheetGrabHandle()
            Box(Modifier.weight(1f).fillMaxWidth()) {
                Column(Modifier.fillMaxSize()) {
                // 4 Top Square Action Tiles
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    PickerSquareTile(
                        icon = RI.Description,
                        label = "文件".loc,
                        tint = paint.accent,
                        modifier = Modifier.weight(1f),
                    ) {
                        onDismiss()
                        onImportFile()
                    }
                    PickerSquareTile(
                        icon = if (canSearchFiles) RI.AlternateEmail else RI.ContentPaste,
                        label = if (canSearchFiles) "引用".loc else "剪贴板".loc,
                        tint = paint.teal,
                        modifier = Modifier.weight(1f),
                    ) {
                        onDismiss()
                        onPasteOrMention()
                    }
                    PickerSquareTile(
                        icon = RI.AutoAwesome,
                        label = "文稿".loc,
                        tint = paint.amber,
                        modifier = Modifier.weight(1f),
                    ) {
                        onDismiss()
                        onOpenDocOrTemplates()
                    }
                    PickerSquareTile(
                        icon = RI.PhotoCamera,
                        label = "相机".loc,
                        tint = paint.green,
                        enabled = allowsImages && remainingSlots > 0,
                        modifier = Modifier.weight(1f),
                    ) {
                        onDismiss()
                        onOpenCamera()
                    }
                }

                // Album header bar
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Row(
                        Modifier.clip(CircleShape)
                            .background(paint.card)
                            .border(0.6.dp, paint.line, CircleShape)
                            .clickable(enabled = permitted && (library?.albums?.size ?: 0) > 1) {
                                showAlbumDrawer = !showAlbumDrawer
                            }
                            .padding(horizontal = 12.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Label(currentAlbumTitle, 13, paint.ink, bold = true)
                        Glyph(
                            if (showAlbumDrawer) RI.ExpandLess else RI.ExpandMore,
                            paint.sub,
                            16,
                        )
                    }
                    Spacer(Modifier.weight(1f))
                    Label(
                        "可选 %d/%d 张".loc(selectedUris.size, remainingSlots.coerceAtLeast(0)),
                        12,
                        paint.sub,
                    )
                }

                // Photo grid + slide-down album drawer
                Box(Modifier.weight(1f).fillMaxWidth()) {
                    when {
                        !allowsImages -> {
                            EmptyView("当前模型不支持图片".loc, "请切换支持视觉输入的模型。".loc, RI.HideImage)
                        }
                        !permitted -> {
                            Column(
                                Modifier.fillMaxSize().padding(24.dp),
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.Center,
                            ) {
                                Glyph(RI.PhotoLibrary, paint.accent, 38)
                                Spacer(Modifier.height(10.dp))
                                Label("授权访问相册以快速选图".loc, 15, paint.ink, bold = true, center = true)
                                Spacer(Modifier.height(6.dp))
                                Label("或直接使用系统照片选择器（无需存储权限）".loc, 13, paint.sub, center = true)
                                Spacer(Modifier.height(16.dp))
                                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                    Solid("授权相册".loc, Modifier.weight(1f)) {
                                        permissionLauncher.launch(imagePermissions())
                                    }
                                    Solid("系统相册".loc, Modifier.weight(1f), filled = false) {
                                        onDismiss()
                                        onOpenSystemPhotoPicker()
                                    }
                                }
                            }
                        }
                        library == null -> Busy()
                        currentUris.isEmpty() -> {
                            EmptyView("此相册暂无照片".loc, icon = RI.PhotoLibrary)
                        }
                        else -> {
                            // 4-column photo grid with horizontal slide multi-select
                            val slideModifier =
                                Modifier.fillMaxSize().pointerInput(currentUris, remainingSlots) {
                                    awaitEachGesture {
                                        val down = awaitFirstDown(requireUnconsumed = false)
                                        var slideActive = false
                                        var anchorIndex = -1
                                        var selecting = true
                                        var baseline = emptyList<Uri>()
                                        var lastTarget = -1

                                        fun itemIndexAt(pos: Offset): Int {
                                            val info = gridState.layoutInfo.visibleItemsInfo.firstOrNull { item ->
                                                pos.x >= item.offset.x &&
                                                    pos.x <= item.offset.x + item.size.width &&
                                                    pos.y >= item.offset.y &&
                                                    pos.y <= item.offset.y + item.size.height
                                            }
                                            return info?.index ?: -1
                                        }

                                        while (true) {
                                            val ev = awaitPointerEvent()
                                            val ch = ev.changes.firstOrNull { it.id == down.id } ?: break
                                            if (!ch.pressed) break
                                            val dx = ch.position.x - down.position.x
                                            val dy = ch.position.y - down.position.y
                                            if (!slideActive) {
                                                if (abs(dx) > 28f && abs(dx) > abs(dy) * 1.35f) {
                                                    val idx = itemIndexAt(down.position)
                                                    if (idx in currentUris.indices) {
                                                        slideActive = true
                                                        anchorIndex = idx
                                                        baseline = selectedUris.toList()
                                                        selecting = currentUris[idx] !in baseline
                                                        ch.consume()
                                                    }
                                                } else if (abs(dy) > 28f) {
                                                    break // vertical scroll
                                                }
                                            }
                                            if (slideActive) {
                                                ch.consume()
                                                val target = itemIndexAt(ch.position)
                                                if (target in currentUris.indices && target != lastTarget) {
                                                    lastTarget = target
                                                    val range =
                                                        if (anchorIndex <= target) anchorIndex..target
                                                        else target..anchorIndex
                                                    val next = baseline.toMutableList()
                                                    for (i in range) {
                                                        val u = currentUris[i]
                                                        if (selecting) {
                                                            if (u !in next && next.size < remainingSlots) next.add(u)
                                                        } else {
                                                            next.remove(u)
                                                        }
                                                    }
                                                    selectedUris.clear()
                                                    selectedUris.addAll(next)
                                                }
                                            }
                                        }
                                    }
                                }

                            LazyVerticalGrid(
                                columns = GridCells.Fixed(4),
                                state = gridState,
                                modifier = slideModifier,
                                contentPadding =
                                    PaddingValues(
                                        start = 4.dp,
                                        end = 4.dp,
                                        top = 4.dp,
                                        bottom = if (selectedUris.isNotEmpty()) 84.dp else 20.dp,
                                    ),
                                horizontalArrangement = Arrangement.spacedBy(3.dp),
                                verticalArrangement = Arrangement.spacedBy(3.dp),
                            ) {
                                itemsIndexed(currentUris, key = { _, uri -> uri.toString() }) { _, uri ->
                                    val orderIndex = selectedUris.indexOf(uri)
                                    val isSelected = orderIndex >= 0
                                    val dimUnselected = !isSelected && selectedUris.size >= remainingSlots
                                    Box(
                                        Modifier.aspectRatio(1f)
                                            .clip(RoundedCornerShape(6.dp))
                                            .background(paint.soft)
                                            .clickable { toggleUri(uri) }
                                    ) {
                                        AsyncImage(
                                            model =
                                                ImageRequest.Builder(ctx)
                                                    .data(uri)
                                                    .size(260)
                                                    .crossfade(false)
                                                    .build(),
                                            contentDescription = "照片".loc,
                                            contentScale = ContentScale.Crop,
                                            modifier =
                                                Modifier.fillMaxSize()
                                                    .alpha(if (dimUnselected) 0.42f else 1f),
                                        )
                                        if (isSelected) {
                                            Box(
                                                Modifier.fillMaxSize()
                                                    .background(paint.blue.copy(0.20f))
                                                    .border(2.dp, paint.blue, RoundedCornerShape(6.dp))
                                            )
                                        }
                                        Box(
                                            Modifier.align(Alignment.TopEnd)
                                                .padding(5.dp)
                                                .size(22.dp)
                                                .clip(CircleShape)
                                                .background(
                                                    if (isSelected) paint.blue else Color.Black.copy(0.36f)
                                                )
                                                .border(
                                                    1.4.dp,
                                                    if (isSelected) Color.White else Color.White.copy(0.85f),
                                                    CircleShape,
                                                ),
                                            contentAlignment = Alignment.Center,
                                        ) {
                                            if (isSelected) {
                                                Label("${orderIndex + 1}", 11, Color.White, bold = true)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Slide-down Album Drawer
                    androidx.compose.animation.AnimatedVisibility(
                        visible = showAlbumDrawer && library != null,
                        enter = slideInVertically { -it } + fadeIn(tween(150)),
                        exit = slideOutVertically { -it } + fadeOut(tween(120)),
                    ) {
                        LazyColumn(
                            Modifier.fillMaxSize().background(paint.group),
                            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            items(library?.albums.orEmpty(), key = { it.id }) { album ->
                                val active = album.id == activeAlbumId
                                Row(
                                    Modifier.fillMaxWidth()
                                        .clip(RoundedCornerShape(14.dp))
                                        .background(if (active) paint.accent.copy(0.12f) else paint.card)
                                        .clickable {
                                            activeAlbumId = album.id
                                            showAlbumDrawer = false
                                        }
                                        .padding(10.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                                ) {
                                    Box(
                                        Modifier.size(48.dp)
                                            .clip(RoundedCornerShape(10.dp))
                                            .background(paint.soft),
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        if (album.cover != null) {
                                            AsyncImage(
                                                model = ImageRequest.Builder(ctx).data(album.cover).size(128).build(),
                                                contentDescription = album.title,
                                                contentScale = ContentScale.Crop,
                                                modifier = Modifier.fillMaxSize(),
                                            )
                                        } else {
                                            Glyph(RI.PhotoLibrary, paint.muted, 22)
                                        }
                                    }
                                    Column(Modifier.weight(1f)) {
                                        Label(album.title, 15, if (active) paint.accent else paint.ink, bold = true)
                                        Label("%d 张".loc(album.count), 12, paint.sub)
                                    }
                                    if (active) Glyph(RI.Check, paint.accent, 20)
                                }
                            }
                        }
                    }
                }
            }

            // Floating bottom action bar: centered `添加 (N)` + single-photo `编辑`
            androidx.compose.animation.AnimatedVisibility(
                visible = selectedUris.isNotEmpty() && !showAlbumDrawer,
                enter = slideInVertically { it } + fadeIn(tween(160)),
                exit = slideOutVertically { it } + fadeOut(tween(120)),
                modifier = Modifier.align(Alignment.BottomCenter).padding(horizontal = 18.dp, vertical = 14.dp),
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    if (selectedUris.size == 1) {
                        Row(
                            Modifier.height(44.dp)
                                .shadow(6.dp, CircleShape)
                                .clip(CircleShape)
                                .background(paint.card)
                                .border(0.8.dp, paint.line, CircleShape)
                                .clickable { editingUri = selectedUris.first() }
                                .padding(horizontal = 18.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Glyph(RI.Edit, paint.ink, 17)
                            Label("编辑".loc, 14, paint.ink, bold = true)
                        }
                    }
                    Row(
                        Modifier.height(44.dp)
                            .shadow(8.dp, CircleShape)
                            .clip(CircleShape)
                            .background(paint.brand)
                            .clickable {
                                val chosen = selectedUris.toList()
                                onDismiss()
                                onConfirmUris(chosen)
                            }
                            .padding(horizontal = 24.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Glyph(RI.Add, Color.White, 18)
                        Label("添加 (%d)".loc(selectedUris.size), 14, Color.White, bold = true)
                    }
                }
            }
        }
        }
    }

    editingUri?.let { uri ->
        QuickImageEditorSheet(
            sourceUri = uri,
            onCancel = { editingUri = null },
            onDone = { editedPhoto ->
                editingUri = null
                onDismiss()
                onConfirmEditedPhoto(editedPhoto)
            },
        )
    }
}

@Composable
private fun PickerSquareTile(
    icon: ImageVector,
    label: String,
    tint: Color,
    enabled: Boolean = true,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    Column(
        modifier
            .height(74.dp)
            .clip(RoundedCornerShape(16.dp))
            .background(paint.card)
            .border(0.65.dp, paint.line, RoundedCornerShape(16.dp))
            .alpha(if (enabled) 1f else 0.45f)
            .clickable(enabled = enabled, onClick = onClick)
            .padding(vertical = 10.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterVertically),
    ) {
        Box(
            Modifier.size(32.dp)
                .clip(CircleShape)
                .background(tint.copy(alpha = 0.13f)),
            contentAlignment = Alignment.Center,
        ) {
            Glyph(icon, tint, 18)
        }
        Label(label, 12, paint.ink, bold = true, lines = 1)
    }
}

/**
 * Optional anchored Liquid Glass Attachment Popover (`prefs.glassAttachmentPopover == true`),
 * rotating the `+` icon 45° into `×` directly above the anchor button.
 */
@Composable
fun ChatAttachmentGlassPopover(
    visible: Boolean,
    allowsImages: Boolean,
    remainingImages: Int,
    canSearchFiles: Boolean,
    plusOffsetInRoot: Offset?,
    rootSize: IntSize,
    onDismiss: () -> Unit,
    onOpenCamera: () -> Unit,
    onPickPhotos: () -> Unit,
    onImportFile: () -> Unit,
    onPasteClipboard: () -> Unit,
    onMentionFiles: () -> Unit,
    onOpenTemplates: () -> Unit,
    onExpandEditor: () -> Unit,
) {
    val density = LocalDensity.current
    val haptic = LocalHapticFeedback.current
    val rotation = remember { Animatable(0f) }

    LaunchedEffect(visible) {
        if (visible) {
            rotation.snapTo(0f)
            rotation.animateTo(45f, spring(dampingRatio = 0.78f, stiffness = Spring.StiffnessMedium))
        } else {
            rotation.animateTo(0f, tween(140))
        }
    }

    AnimatedVisibility(
        visible = visible,
        enter = fadeIn(tween(140)),
        exit = fadeOut(tween(120)),
        modifier = Modifier.fillMaxSize(),
    ) {
        Box(Modifier.fillMaxSize()) {
            // Dismissible scrim
            Box(
                Modifier.fillMaxSize()
                    .background(Color.Black.copy(alpha = if (paint.dark) 0.36f else 0.14f))
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null,
                    ) { onDismiss() }
            )

            // Rotating `+` -> `×` overlay directly on top of anchor
            if (plusOffsetInRoot != null && plusOffsetInRoot.y > 0f) {
                Box(
                    Modifier.offset {
                            IntOffset(plusOffsetInRoot.x.roundToInt(), plusOffsetInRoot.y.roundToInt())
                        }
                        .size(34.dp)
                        .clip(CircleShape)
                        .background(paint.card)
                        .border(1.dp, paint.accent.copy(0.55f), CircleShape)
                        .clickable { onDismiss() },
                    contentAlignment = Alignment.Center,
                ) {
                    Glyph(RI.Add, paint.accent, 18, "关闭".loc, Modifier.rotate(rotation.value))
                }
            }

            val bottomOffsetDp =
                remember(plusOffsetInRoot, rootSize, density) {
                    if (plusOffsetInRoot != null && rootSize.height > 0 && plusOffsetInRoot.y > 0f) {
                        val distPx = (rootSize.height - plusOffsetInRoot.y).coerceAtLeast(0f)
                        with(density) { distPx.toDp() + 10.dp }
                    } else 86.dp
                }

            val cardShape = RoundedCornerShape(24.dp)
            val borderBrush =
                Brush.linearGradient(
                    if (paint.dark) listOf(Color.White.copy(0.22f), Color.White.copy(0.06f))
                    else listOf(Color.Black.copy(0.12f), Color.Black.copy(0.04f))
                )

            Box(
                Modifier.align(Alignment.BottomStart)
                    .padding(start = 14.dp, bottom = bottomOffsetDp)
            ) {
                AnimatedVisibility(
                    visible = visible,
                    enter =
                        fadeIn(tween(160)) +
                            scaleIn(
                                initialScale = 0.86f,
                                animationSpec = spring(dampingRatio = 0.84f, stiffness = Spring.StiffnessMedium),
                                transformOrigin = TransformOrigin(0f, 1f),
                            ),
                    exit =
                        fadeOut(tween(110)) +
                            scaleOut(targetScale = 0.90f, transformOrigin = TransformOrigin(0f, 1f)),
                ) {
                    Column(
                        Modifier.width(252.dp)
                            .shadow(16.dp, cardShape, ambientColor = Color.Black.copy(0.25f))
                            .clip(cardShape)
                            .background(if (paint.dark) Color(0xFF20222A) else paint.card)
                            .border(0.9.dp, borderBrush, cardShape)
                            .clickable(
                                interactionSource = remember { MutableInteractionSource() },
                                indication = null,
                            ) {}
                            .padding(10.dp),
                        verticalArrangement = Arrangement.spacedBy(3.dp),
                    ) {
                        val canPhotos = allowsImages && remainingImages > 0
                        GlassPopoverRow(RI.PhotoCamera, "拍照".loc, paint.green, canPhotos) {
                            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            onDismiss()
                            onOpenCamera()
                        }
                        GlassPopoverRow(RI.PhotoLibrary, "从相册选择".loc, paint.blue, canPhotos) {
                            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            onDismiss()
                            onPickPhotos()
                        }
                        GlassPopoverRow(RI.Description, "导入文本与代码".loc, paint.accent) {
                            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            onDismiss()
                            onImportFile()
                        }
                        GlassPopoverRow(RI.ContentPaste, "粘贴剪贴板".loc, paint.teal) {
                            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            onDismiss()
                            onPasteClipboard()
                        }
                        if (canSearchFiles) {
                            GlassPopoverRow(RI.AlternateEmail, "引用工作区文件".loc, paint.amber) {
                                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                onDismiss()
                                onMentionFiles()
                            }
                        }
                        GlassPopoverRow(RI.AutoAwesome, "提示词模板".loc, paint.accent) {
                            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            onDismiss()
                            onOpenTemplates()
                        }
                        GlassPopoverRow(RI.OpenInFull, "长文本编辑".loc, paint.slate) {
                            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            onDismiss()
                            onExpandEditor()
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun GlassPopoverRow(
    icon: ImageVector,
    title: String,
    tint: Color,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    Row(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .alpha(if (enabled) 1f else 0.45f)
            .clickable(enabled = enabled, onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(11.dp),
    ) {
        Box(
            Modifier.size(34.dp).clip(CircleShape).background(tint.copy(0.13f)),
            contentAlignment = Alignment.Center,
        ) {
            Glyph(icon, tint, 17)
        }
        Label(title, 14, paint.ink, bold = true, modifier = Modifier.weight(1f), lines = 1)
    }
}
