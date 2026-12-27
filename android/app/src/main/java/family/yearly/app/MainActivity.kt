package family.yearly.app

import android.Manifest
import android.content.Intent
import android.os.Build
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.constrainHeight
import androidx.compose.ui.unit.dp
import androidx.core.view.WindowCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.repeatOnLifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import org.json.JSONObject

class MainActivity : ComponentActivity() {
    private val model: AppModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) receiveSharedMedia(intent)
        setContent { YearlyApp(model) }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        receiveSharedMedia(intent)
    }

    @Suppress("DEPRECATION")
    private fun receiveSharedMedia(intent: Intent) {
        if (intent.action == FamilyAlerts.OPEN) {
            model.pendingUploadBatch = FamilyAlerts.validId(intent.data?.schemeSpecificPart)
            return
        }
        val type = intent.type.orEmpty()
        if (!type.startsWith("image/") && !type.startsWith("video/") && type != "*/*") return
        val streams = when (intent.action) {
            Intent.ACTION_SEND -> listOfNotNull(intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))
            Intent.ACTION_SEND_MULTIPLE -> intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
            else -> return
        }
        val images = streams.filter { it.scheme == "content" }.distinct().take(100)
        if (images.isNotEmpty()) model.sharedMedia = (model.sharedMedia + images).distinct().take(100)
    }
}

@Composable
fun YearlyTheme(mode: String, content: @Composable () -> Unit) {
    val dark = mode == "dark" || (mode == "system" && isSystemInDarkTheme())
    val accent = if (dark) Color(0xFF83D9CF) else Color(0xFF09605F)
    val colors =
        if (dark)
            darkColorScheme(
                primary = accent,
                onPrimary = Color(0xFF062322),
                primaryContainer = Color(0xFF16413F),
                onPrimaryContainer = Color(0xFFC5F6EF),
                secondary = accent,
                secondaryContainer = Color(0xFF16413F),
                onSecondaryContainer = Color(0xFFC5F6EF),
                background = Color(0xFF101313),
                onBackground = Color(0xFFF1F4F4),
                surface = Color(0xFF191E1E),
                onSurface = Color(0xFFF1F4F4),
                surfaceVariant = Color(0xFF262E2E),
                onSurfaceVariant = Color(0xFFB5C2C2),
                outline = Color(0xFF859292),
                outlineVariant = Color(0xFF384444),
                error = Color(0xFFFF9E99),
            )
        else
            lightColorScheme(
                primary = accent,
                onPrimary = Color.White,
                primaryContainer = Color(0xFFE2F1F0),
                onPrimaryContainer = Color(0xFF0B3E3D),
                secondary = accent,
                secondaryContainer = Color(0xFFE2F1F0),
                onSecondaryContainer = Color(0xFF0B3E3D),
                background = Color(0xFFFFFFFF),
                onBackground = Color(0xFF171E20),
                surface = Color.White,
                onSurface = Color(0xFF171E20),
                surfaceVariant = Color(0xFFEEF1F2),
                onSurfaceVariant = Color(0xFF536067),
                outline = Color(0xFF697679),
                outlineVariant = Color(0xFFD6DDDF),
                error = Color(0xFFAB2B33),
            )
    val activity = LocalContext.current as android.app.Activity
    SideEffect {
        activity.window.statusBarColor = colors.background.toArgb()
        activity.window.navigationBarColor = colors.background.toArgb()
        WindowCompat.getInsetsController(activity.window, activity.window.decorView).apply {
            isAppearanceLightStatusBars = !dark
            isAppearanceLightNavigationBars = !dark
        }
    }
    MaterialTheme(
        colorScheme = colors,
        typography =
            Typography(
                displaySmall = Typography().displaySmall.copy(fontFamily = FontFamily.SansSerif)
            ),
        shapes = Shapes(small = RoundedCornerShape(12.dp), medium = RoundedCornerShape(16.dp)),
        content = content,
    )
}

data class Destination(
    val page: String,
    val item: Memory? = null,
    val raw: JSONObject? = null,
    val ids: Set<Int> = emptySet(),
    val day: String = "",
    val resource: String = "",
    val collection: List<Memory> = emptyList(),
    val mapPreview: MapPreview? = null,
    val albumSource: Destination? = null,
    internal val shareInput: TimelineShareInput = TimelineShareInput(),
) {
    // Only keep the visible account's in-memory pages while this route is on the stack.
    internal val album by lazy { AlbumFeed() }
    internal val organization by lazy { SmartOrganizationState() }
    val search by lazy { SearchSession() }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun YearlyApp(model: AppModel) {
    val preferences =
        model.getApplication<android.app.Application>().getSharedPreferences("appearance", 0)
    var theme by rememberSaveable {
        mutableStateOf(preferences.getString("theme", "system") ?: "system")
    }
    val account by model.api.account.collectAsStateWithLifecycle()
    val timelineState = rememberLazyListState()
    val timelineSavedState = rememberSaveableStateHolder()
    val accountScope = model.api.scope
    val owner = LocalLifecycleOwner.current
    val routes = remember(accountScope) { mutableStateListOf<Destination>() }
    val inbox = remember(accountScope) { Destination("inbox") }
    var uploadDay by rememberSaveable(accountScope) { mutableStateOf("") }
    val scope = rememberCoroutineScope()
    LaunchedEffect(model.filter, accountScope) {
        if (!model.filter.anchored) timelineState.scrollToItem(0)
    }
    LaunchedEffect(accountScope) { model.tab = AlbumTab.ALBUM }
    LaunchedEffect(account?.canWrite) {
        if (account?.canWrite != true && model.tab == AlbumTab.UPLOAD) model.tab = AlbumTab.ALBUM
    }
    val backdrop = remember { MotionBackdrop() }
    CompositionLocalProvider(LocalMotionBackdrop provides backdrop) {
        YearlyTheme(theme) {
            Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
                when {
                    model.restoring ->
                        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                            CircularProgressIndicator()
                        }
                    account == null -> LoginScreen(model)
                    else -> {
                        val activeAccount = requireNotNull(account)
                        val destination = routes.lastOrNull()
                        val close: () -> Unit = {
                            if (routes.isNotEmpty()) {
                                timelineSavedState.removeState("route:$accountScope:${routes.size}")
                                routes.removeAt(routes.lastIndex)
                            }
                        }
                        val navigate: (Destination) -> Unit = { next ->
                            when (next.page) {
                                "upload-day" -> {
                                    uploadDay = next.day
                                    model.tab = AlbumTab.UPLOAD
                                }
                                else -> routes.add(next)
                            }
                        }
                        val locate: (Memory) -> Unit = { memory ->
                            navigate(Destination("archive", item = memory))
                        }
                        val arrivals = remember(accountScope) { mutableStateListOf<UploadBatchAlert>() }
                        val newUpload = arrivals.firstOrNull()
                        LaunchedEffect(newUpload, destination, model.unread) {
                            if (model.unread == 0) arrivals.clear()
                            else if (destination == null && newUpload != null) {
                                delay(6_000L)
                                arrivals.remove(newUpload)
                            }
                        }
                        val app = model.getApplication<YearlyApplication>()
                        val notificationPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
                            if (accountScope == model.api.scope) FamilyAlerts.reconcile(app, accountScope)
                        }
                        LaunchedEffect(owner, accountScope) {
                            owner.lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
                                if (accountScope != model.api.scope) return@repeatOnLifecycle
                                FamilyAlerts.startSession(app, accountScope)
                                model.uploads.finishSettledBatches()
                                if (Build.VERSION.SDK_INT >= 33 && FamilyAlerts.wantsAlerts(app, accountScope) &&
                                    (owner as? ComponentActivity)?.shouldShowRequestPermissionRationale(Manifest.permission.POST_NOTIFICATIONS) != true &&
                                    FamilyAlerts.claimPermissionRequest(app)) {
                                    notificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
                                }
                            }
                        }
                        LaunchedEffect(owner, accountScope) {
                            owner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
                                while (true) {
                                    val version = model.inboxVersion
                                    runCatching { model.api.getObject(FamilyAlerts.summaryPath(app, accountScope), true) }.onSuccess {
                                        if (model.inboxVersion != version) return@onSuccess
                                        val fresh = model.receivedSummary(accountScope, it)
                                        arrivals.addAll(fresh)
                                    }
                                    delay(30_000L)
                                }
                            }
                        }
                        LaunchedEffect(model.pendingUploadBatch, accountScope) {
                            model.pendingUploadBatch?.let { id ->
                                model.pendingUploadBatch = null
                                if (destination?.page != "inbox" || destination.resource != id) {
                                    navigate(Destination("inbox", resource = id))
                                }
                            }
                        }
                        LaunchedEffect(model.sharedMedia, activeAccount.id) {
                            val shared = model.sharedMedia
                            if (shared.isNotEmpty()) {
                                model.sharedMedia = emptyList()
                                if (activeAccount.canWrite) {
                                    repeat(routes.size) { close() }
                                    model.tab = AlbumTab.UPLOAD
                                    model.run { model.uploads.select(shared, UploadSelectionSource.SHARE) }
                                } else model.error = "当前账号没有上传权限。"
                            }
                        }
                        BackHandler(destination != null) { close() }
                        Scaffold(
                            modifier =
                                Modifier.graphicsLayer {
                                    scaleX = 1 - backdrop.progress * .08f
                                    scaleY = scaleX
                                    shape = RoundedCornerShape((24 * backdrop.progress).dp)
                                    clip = backdrop.progress > 0
                                },
                            containerColor = MaterialTheme.colorScheme.background,
                            bottomBar = {
                                if (destination == null) {
                                    AlbumNavigation(
                                        model.tab, !activeAccount.canWrite, model.unread,
                                        alert = newUpload,
                                        dismissAlert = { if (newUpload != null) arrivals.remove(newUpload) },
                                        openAlert = { batch ->
                                            arrivals.remove(batch)
                                            navigate(Destination("inbox", resource = batch.id))
                                        },
                                    ) { tab ->
                                        if (tab == AlbumTab.ALBUM && model.tab == tab) {
                                            if (model.filter.anchored)
                                                model.applyFilter(
                                                    model.filter.copy(
                                                        anchor = "",
                                                        anchorMedia = null,
                                                    )
                                                )
                                            scope.launch { timelineState.scrollToItem(0) }
                                        }
                                        if (tab == AlbumTab.UPDATES && model.tab == tab) {
                                            inbox.album.showNewest()
                                        }
                                        model.tab = tab
                                    }
                                }
                            },
                        ) { padding ->
                            Column(Modifier.padding(padding).fillMaxSize()) {
                                if (model.error.isNotBlank())
                                    ErrorBanner(model.error) { model.error = "" }
                                if (model.busy) LinearProgressIndicator(Modifier.fillMaxWidth())
                                if (destination == null) {
                                    timelineSavedState.SaveableStateProvider(
                                        "tab:$accountScope:${model.tab}"
                                    ) {
                                        when (model.tab) {
                                            AlbumTab.ALBUM -> TimelineScreen(model, navigate, timelineState)
                                            AlbumTab.UPDATES -> FamilyList(model, inbox, null, navigate)
                                            AlbumTab.UPLOAD -> if (activeAccount.canWrite) {
                                                UploadScreen(
                                                    model,
                                                    uploadDay,
                                                    consumeDay = { uploadDay = "" },
                                                    showSelection = { ids -> navigate(Destination("selection", ids = ids)) },
                                                    showRecent = { navigate(Destination("recent")) },
                                                    locateMedia = { id ->
                                                        model.run { locate(Memory(model.api.getObject("/media/$id", true))) }
                                                    },
                                                )
                                            }
                                            AlbumTab.FAMILY -> FamilyScreen(model, navigate)
                                            AlbumTab.ACCOUNT -> SettingsScreen(model, theme, navigate)
                                        }
                                    }
                                } else {
                                    timelineSavedState.SaveableStateProvider(
                                        "route:$accountScope:${routes.size}"
                                    ) {
                                        when (destination.page) {
                                            "inbox", "favorites", "selection", "recent", "archive", "profile-album" ->
                                                FamilyList(model, destination, close, navigate)
                                            "recall" -> RecallScreen(model, close, navigate)
                                            "ages" -> AgeScreen(model, close, navigate, destination.raw?.optionalInt("id"))
                                            "family-notes" -> FamilyNotes(model, requireNotNull(destination.item), close)
                                            "health" -> ArchiveHealth(model, close)
                                            "media" ->
                                                MediaScreen(
                                                    model,
                                                    requireNotNull(destination.item),
                                                    close,
                                                    navigate,
                                                    locate,
                                                    destination.collection,
                                                    destination.mapPreview,
                                                    destination.albumSource,
                                                )
                                            "media-edit" ->
                                                MediaEditor(
                                                    model,
                                                    requireNotNull(destination.item),
                                                    close,
                                                    { saved -> close(); locate(saved) },
                                                )
                                            "event",
                                            "event-edit" ->
                                                EventScreen(model, destination, close, navigate)
                                            "profile" ->
                                                ProfileEditor(
                                                    model,
                                                    destination.raw,
                                                    close,
                                                    navigate,
                                                )
                                            "own-family-avatar" -> OwnFamilyAvatarEditor(
                                                model, Profile(requireNotNull(destination.raw)), close,
                                            )
                                            "profile-detail" ->
                                                FamilyDetailScreen(
                                                    model,
                                                    requireNotNull(destination.raw),
                                                    close,
                                                    navigate,
                                                ) { id, day ->
                                                    navigate(Destination("profile-album", raw = destination.raw, ids = setOf(id), day = day))
                                                }
                                            "folder" ->
                                                FolderScreen(model, destination, close, navigate)
                                            "organize" ->
                                                OrganizeScreen(model, destination.ids, close)
                                            "shares" ->
                                                SharesScreen(
                                                    model,
                                                    destination.ids,
                                                    close,
                                                    startCreating = destination.day.isNotEmpty(),
                                                    batchName = destination.resource,
                                                    input = destination.shareInput,
                                                )
                                            "accounts" -> AccountsScreen(model, close, navigate)
                                            "account" ->
                                                AccountEditor(model, destination.raw, close)
                                            "audit" -> AuditScreen(model, destination, close)
                                            "trash" -> TrashScreen(model, close)
                                            "password" -> PasswordScreen(model, close)
                                            "batches" -> BatchesScreen(model, close, navigate)
                                            "batch" ->
                                                BatchDetailScreen(
                                                    model,
                                                    destination.resource,
                                                    close,
                                                    navigate,
                                                )
                                            "map" -> PhotoMapScreen(model, close, navigate)
                                            "search" -> AISearchScreen(model, destination.search, close, navigate)
                                            "assistant" ->
                                                PhotoAssistantScreen(model, destination.organization, navigate, close)
                                            "duplicate-review" -> DuplicateReviewScreen(model, close, navigate)
                                            "album-curation" -> AlbumCurationScreen(model, close, navigate)
                                            "face-review",
                                            "organization-review" ->
                                                PhotoReviewScreen(
                                                    model,
                                                    destination,
                                                    close,
                                                    navigate,
                                                )
                                            "organization-settings" ->
                                                PhotoOrganizationSettings(model, close)
                                            "theme" ->
                                                AppearanceScreen(theme, close) { value ->
                                                    theme = value
                                                    preferences
                                                        .edit()
                                                        .putString("theme", value)
                                                        .apply()
                                                }
                                            "site" -> SiteScreen(model, close)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
fun ErrorBanner(message: String, dismiss: (() -> Unit)? = null) {
    Surface(color = MaterialTheme.colorScheme.errorContainer) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                message,
                Modifier.weight(1f),
                color = MaterialTheme.colorScheme.onErrorContainer,
                style = MaterialTheme.typography.bodyMedium,
            )
            if (dismiss != null) IconButton(dismiss) { Icon(Icons.Outlined.Close, "关闭提示") }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PageBar(
    title: String,
    back: (() -> Unit)? = null,
    actions: @Composable RowScope.() -> Unit = {},
    closeLabel: String = "返回",
    color: Color = MaterialTheme.colorScheme.background,
    foreground: Color = MaterialTheme.colorScheme.onBackground,
) {
    CenterAlignedTopAppBar(
        title = {
            Text(
                title,
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
            )
        },
        navigationIcon = {
            if (back != null)
                IconButton(back) {
                    if (closeLabel == "关闭") Icon(Icons.Outlined.Close, closeLabel)
                    else Icon(Icons.AutoMirrored.Outlined.ArrowBack, closeLabel)
                }
        },
        actions = actions,
        windowInsets = WindowInsets(0, 0, 0, 0),
        colors =
            TopAppBarDefaults.topAppBarColors(
                containerColor = color,
                titleContentColor = foreground,
                navigationIconContentColor = foreground,
                actionIconContentColor = foreground,
            ),
    )
}

@Composable
internal fun CompactPageBar(
    title: String,
    back: (() -> Unit)? = null,
    immersive: Boolean = false,
    closeText: Boolean = immersive,
    compactTitle: Boolean = false,
    actions: @Composable RowScope.() -> Unit = {},
) {
    val tint = if (immersive) Color(0xFF83D9CF) else MaterialTheme.colorScheme.primary
    val pill = when {
        immersive -> Modifier.background(Color.White.copy(alpha = .12f), CircleShape)
        closeText -> Modifier.background(tint.copy(alpha = .12f), CircleShape)
        else -> Modifier
    }
    CompositionLocalProvider(LocalContentColor provides tint) {
        Layout(
            modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(horizontal = if (compactTitle) 8.dp else 12.dp),
            content = {
                Box {
                    if (back != null && closeText) {
                        TextButton(back, pill, colors = ButtonDefaults.textButtonColors(contentColor = tint),
                            contentPadding = if (compactTitle) PaddingValues(horizontal = 8.dp) else ButtonDefaults.TextButtonContentPadding) {
                            Text("关闭")
                        }
                    } else if (back != null) {
                        IconButton(back) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "返回") }
                    }
                }
                Row(pill, verticalAlignment = Alignment.CenterVertically, content = actions)
                Text(title, modifier = Modifier.padding(horizontal = if (immersive) 3.dp else 0.dp),
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                    textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                    color = if (immersive) Color.White else MaterialTheme.colorScheme.onBackground,
                    style = if (compactTitle) MaterialTheme.typography.bodySmall else MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold)
            },
        ) { slots, constraints ->
            val loose = constraints.copy(minWidth = 0, minHeight = 0)
            val start = slots[0].measure(loose)
            val end = slots[1].measure(loose.copy(maxWidth = constraints.maxWidth - start.width))
            val label = slots[2].measure(loose.copy(maxWidth = (constraints.maxWidth - start.width - end.width).coerceAtLeast(0)))
            val height = constraints.constrainHeight(maxOf(start.height, end.height, label.height))
            val width = constraints.maxWidth
            layout(width, height) {
                start.placeRelative(0, (height - start.height) / 2)
                end.placeRelative(width - end.width, (height - end.height) / 2)
                val x = ((width - label.width) / 2).coerceIn(start.width, width - end.width - label.width)
                label.placeRelative(x, (height - label.height) / 2)
            }
        }
    }
}
