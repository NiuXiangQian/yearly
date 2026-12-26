package family.yearly.app

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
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
        if (intent.action == FamilyAlerts.OPEN) { model.openInbox = true; return }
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
    val accent = if (dark) Color(0xFFA6CCF0) else Color(0xFF2E577D)
    val colors =
        if (dark)
            darkColorScheme(
                primary = accent,
                onPrimary = Color(0xFF14263B),
                primaryContainer = Color(0xFF2D4259),
                onPrimaryContainer = Color(0xFFD9E9FA),
                secondary = accent,
                secondaryContainer = Color(0xFF2D4259),
                onSecondaryContainer = Color(0xFFD9E9FA),
                background = Color(0xFF141F2B),
                onBackground = Color(0xFFF2F5F8),
                surface = Color(0xFF1F2E40),
                onSurface = Color(0xFFF2F5F8),
                surfaceVariant = Color(0xFF293747),
                onSurfaceVariant = Color(0xFFB5C4D6),
                outline = Color(0xFF8292A4),
                outlineVariant = Color(0xFF425165),
                error = Color(0xFFFF9E99),
            )
        else
            lightColorScheme(
                primary = accent,
                onPrimary = Color.White,
                primaryContainer = Color(0xFFE2EBF4),
                onPrimaryContainer = Color(0xFF193957),
                secondary = accent,
                secondaryContainer = Color(0xFFE2EBF4),
                onSecondaryContainer = Color(0xFF193957),
                background = Color(0xFFF2F5F7),
                onBackground = Color(0xFF19232D),
                surface = Color.White,
                onSurface = Color(0xFF19232D),
                surfaceVariant = Color(0xFFE7EDF2),
                onSurfaceVariant = Color(0xFF526378),
                outline = Color(0xFF6C7B89),
                outlineVariant = Color(0xFFD0DAE3),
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
                displaySmall = Typography().displaySmall.copy(fontFamily = FontFamily.Serif)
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
)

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
    var uploadDay by rememberSaveable(accountScope) { mutableStateOf("") }
    val scope = rememberCoroutineScope()
    LaunchedEffect(model.filter, accountScope) {
        if (!model.filter.anchored) timelineState.scrollToItem(0)
    }
    LaunchedEffect(accountScope) { model.tab = 0 }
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
                                    model.tab = 1
                                }
                                else -> routes.add(next)
                            }
                        }
                        val locate: (Memory) -> Unit = { memory ->
                            repeat(routes.size) { close() }
                            model.tab = 0
                            model.applyFilter(TimelineFilter(anchorMedia = memory.id))
                        }
                        LaunchedEffect(owner, accountScope) {
                            val context = model.getApplication<YearlyApplication>()
                            FamilyAlerts.configure(context, accountScope, FamilyAlerts.enabled(context, accountScope))
                            owner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
                                while (true) {
                                    val version = model.inboxVersion
                                    runCatching { model.api.getObject("/family/updates/summary", true) }.onSuccess {
                                        if (model.inboxVersion == version) model.receivedSummary(accountScope, it)
                                    }
                                    delay(30_000L)
                                }
                            }
                        }
                        LaunchedEffect(model.openInbox, accountScope) {
                            if (model.openInbox) {
                                model.openInbox = false
                                if (routes.lastOrNull()?.page != "inbox") navigate(Destination("inbox"))
                            }
                        }
                        LaunchedEffect(model.sharedMedia, activeAccount.id) {
                            val shared = model.sharedMedia
                            if (shared.isNotEmpty()) {
                                model.sharedMedia = emptyList()
                                if (activeAccount.canWrite) {
                                    repeat(routes.size) { close() }
                                    model.tab = 1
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
                                    LiquidNavigation(model.tab, activeAccount.admin, !activeAccount.canWrite) { tab ->
                                        if (tab == 0 && model.tab == 0) {
                                            if (model.filter.anchored)
                                                model.applyFilter(
                                                    model.filter.copy(
                                                        anchor = "",
                                                        anchorMedia = null,
                                                    )
                                                )
                                            scope.launch { timelineState.scrollToItem(0) }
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
                                            0 ->
                                                TimelineScreen(model, navigate, timelineState)
                                            1 -> if (!activeAccount.canWrite) {
                                                FamilyList(model, Destination("favorites"), null, navigate)
                                            } else UploadScreen(
                                                    model,
                                                    uploadDay,
                                                    consumeDay = { uploadDay = "" },
                                                    showSelection = { ids -> navigate(Destination("selection", ids = ids)) },
                                                    showRecent = {
                                                        model.tab = 0
                                                        model.applyFilter(
                                                            TimelineFilter(byUpload = true)
                                                        )
                                                    },
                                                    locateMedia = { id ->
                                                        model.run {
                                                            locate(
                                                                Memory(
                                                                    model.api.getObject(
                                                                        "/media/$id",
                                                                        true,
                                                                    )
                                                                )
                                                            )
                                                        }
                                                    },
                                                )
                                            2 -> FamilyScreen(model, navigate)
                                            3 -> SettingsScreen(model, theme, navigate)
                                            4 -> PhotoAssistantScreen(model, navigate)
                                        }
                                    }
                                } else {
                                    timelineSavedState.SaveableStateProvider(
                                        "route:$accountScope:${routes.size}"
                                    ) {
                                        when (destination.page) {
                                            "inbox", "favorites", "selection" -> FamilyList(model, destination, close, navigate)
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
                                                )
                                            "media-edit" ->
                                                MediaEditor(
                                                    model,
                                                    requireNotNull(destination.item),
                                                    close,
                                                    locate,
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
                                                    close()
                                                    model.tab = 0
                                                    model.applyFilter(
                                                        TimelineFilter(
                                                            people = setOf(id),
                                                            anchor = day,
                                                        )
                                                    )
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
                                            "search" -> AISearchScreen(model, close, navigate)
                                            "assistant" ->
                                                PhotoAssistantScreen(model, navigate, close)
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
    val tint = if (immersive) Color(0xFFA6CCF0) else MaterialTheme.colorScheme.primary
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
