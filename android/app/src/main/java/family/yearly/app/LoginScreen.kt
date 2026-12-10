package family.yearly.app

import android.util.Base64
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ChevronRight
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import coil.compose.AsyncImage
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.json.JSONObject

@Composable
fun LoginScreen(model: AppModel) {
    var site by rememberSaveable { mutableStateOf(model.api.savedSite) }
    var editingSite by rememberSaveable { mutableStateOf(false) }
    var username by rememberSaveable(site) { mutableStateOf("") }
    var password by remember(site) { mutableStateOf("") }
    var validation by remember(site) { mutableStateOf("") }
    var verifying by remember { mutableStateOf(false) }
    val focus = LocalFocusManager.current
    val passwordFocus = remember { FocusRequester() }
    val landscape = LocalConfiguration.current.screenHeightDp < 440
    val canSubmit = username.isNotBlank() && password.isNotEmpty() && !verifying
    val openVerification = {
        if (canSubmit) {
            focus.clearFocus()
            validation = ""
            model.error = ""
            verifying = true
        }
    }
    if (editingSite || site.isEmpty()) {
        SiteScreen(model, close = if (site.isEmpty()) null else ({ editingSite = false })) {
            site = model.api.currentSite
            editingSite = false
        }
        return
    }
    Column(Modifier.fillMaxSize()) {
        PageBar("Yearly")
        Box(Modifier.fillMaxSize().imePadding(), contentAlignment = Alignment.TopCenter) {
            Column(
                Modifier.widthIn(max = 500.dp)
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 20.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp),
            ) {
                if (!landscape) {
                    Image(
                        painterResource(R.drawable.family_album_cover),
                        null,
                        Modifier.fillMaxWidth().height(132.dp).clip(MaterialTheme.shapes.small),
                        contentScale = ContentScale.Crop,
                    )
                }
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(
                        "欢迎回家",
                        style = MaterialTheme.typography.displaySmall,
                        fontWeight = FontWeight.SemiBold,
                    )
                    Text("登录自己的家庭站点，珍藏原片与实况影像。", color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                Text(
                    "登录家庭账号",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    style = MaterialTheme.typography.labelLarge,
                )
                Surface(shape = MaterialTheme.shapes.medium) {
                    Column(
                        Modifier.padding(16.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        OutlinedTextField(
                            username,
                            { username = it },
                            label = { Text("用户名") },
                            placeholder = { Text("家庭账户") },
                            modifier = Modifier.fillMaxWidth(),
                            singleLine = true,
                            keyboardOptions =
                                KeyboardOptions(autoCorrect = false, imeAction = ImeAction.Next),
                            keyboardActions =
                                KeyboardActions(onNext = { passwordFocus.requestFocus() }),
                        )
                        OutlinedTextField(
                            password,
                            { password = it },
                            label = { Text("密码") },
                            placeholder = { Text("输入密码") },
                            modifier = Modifier.fillMaxWidth().focusRequester(passwordFocus),
                            singleLine = true,
                            visualTransformation = PasswordVisualTransformation(),
                            keyboardOptions =
                                KeyboardOptions(
                                    keyboardType = KeyboardType.Password,
                                    imeAction = ImeAction.Go,
                                ),
                            keyboardActions = KeyboardActions(onGo = { openVerification() }),
                            isError = validation.isNotEmpty(),
                            supportingText =
                                if (validation.isEmpty()) null else ({ Text(validation) }),
                        )
                        Button(
                            openVerification,
                            Modifier.fillMaxWidth().heightIn(min = 48.dp),
                            shape = MaterialTheme.shapes.small,
                            enabled = canSubmit,
                        ) {
                            Text("登录")
                        }
                        if (model.error.isNotBlank())
                            Text(model.error, color = MaterialTheme.colorScheme.error)
                    }
                }
                Column {
                    Text(
                        site,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        style = MaterialTheme.typography.bodySmall,
                    )
                    TextButton({ editingSite = true }, Modifier.heightIn(min = 48.dp)) {
                        Text("修改家庭站点地址")
                    }
                }
            }
        }
    }
    if (verifying) {
        LoginVerification(model, username.trim(), password, { verifying = false }) { failure ->
            if (failure.status == 401) password = ""
            validation = failure.message.orEmpty()
            verifying = false
        }
    }
}

@Composable
@OptIn(coil.annotation.ExperimentalCoilApi::class)
fun SiteScreen(model: AppModel, close: (() -> Unit)?, onConnected: () -> Unit = {}) {
    var draft by rememberSaveable {
        mutableStateOf(model.api.currentSite.ifEmpty { model.api.savedSite })
    }
    val initialSite = remember { model.api.currentSite }
    val account by model.api.account.collectAsStateWithLifecycle()
    var error by rememberSaveable { mutableStateOf("") }
    Column(Modifier.fillMaxSize()) {
        PageBar(if (close == null) "欢迎使用 Yearly" else "站点与关于", close)
        Box(Modifier.fillMaxSize().imePadding(), contentAlignment = Alignment.TopCenter) {
            Column(
                Modifier.widthIn(max = 500.dp)
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState())
                    .padding(20.dp),
                verticalArrangement = Arrangement.spacedBy(18.dp),
            ) {
                Image(painterResource(R.drawable.ic_yearly), null, Modifier.size(84.dp))
                Text(
                    "让成长有迹可循",
                    style = MaterialTheme.typography.headlineSmall,
                    fontWeight = FontWeight.SemiBold,
                )
                Text(
                    "把照片、实况影像与成长日记，珍藏在自己的家庭站点。",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Surface(shape = MaterialTheme.shapes.medium) {
                    Column(
                        Modifier.padding(16.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        OutlinedTextField(
                            draft,
                            {
                                draft = it
                                error = ""
                            },
                            label = { Text("家庭站点 HTTPS 地址") },
                            placeholder = { Text("https://example.com/yearly/") },
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth(),
                            isError = error.isNotEmpty(),
                            supportingText = if (error.isEmpty()) null else ({ Text(error) }),
                            keyboardOptions =
                                KeyboardOptions(
                                    keyboardType = KeyboardType.Uri,
                                    autoCorrect = false,
                                ),
                        )
                        Button(
                            {
                                try {
                                    val target = YearlyApi.parseSite(draft, BuildConfig.DEBUG)
                                    if (target.toString() != initialSite) {
                                        model.uploads.pauseAll()
                                        model.api.configure(target.toString())
                                        model.run {
                                            model.api.restore()
                                            if (model.api.account.value != null) model.reload()
                                        }
                                    }
                                    onConnected()
                                    close?.invoke()
                                } catch (failure: IllegalArgumentException) {
                                    error = failure.message.orEmpty()
                                }
                            },
                            Modifier.fillMaxWidth().heightIn(min = 48.dp),
                            enabled = draft.isNotBlank(),
                            shape = MaterialTheme.shapes.small,
                        ) {
                            Text("连接家庭站点")
                        }
                        Text(
                            "请保留站点的安装路径。更换站点会暂停当前上传。",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
                if (account != null) {
                    TextButton({
                        model.run {
                            model.api.invalidate()
                            val images = coil.Coil.imageLoader(model.getApplication())
                            images.memoryCache?.clear()
                            kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                                images.diskCache?.clear()
                            }
                            model.reload()
                        }
                    }) {
                        Text("清理浏览缓存")
                    }
                }
                Text(
                    "Yearly Android ${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    style = MaterialTheme.typography.bodySmall,
                )
                if (account != null) AndroidUpdateButton(model.api.client)
            }
        }
    }
}

private data class LoginChallenge(
    val id: String,
    val width: Int,
    val height: Int,
    val size: Int,
    val image: ByteArray,
    val piece: ByteArray,
) {
    constructor(
        row: JSONObject
    ) : this(
        row.getString("id"),
        row.getInt("width"),
        row.getInt("height"),
        row.getInt("piece_size"),
        artwork(row, "image"),
        artwork(row, "piece"),
    )

    companion object {
        private fun artwork(row: JSONObject, key: String) =
            Base64.decode(row.getString(key).substringAfter("base64,"), Base64.DEFAULT)
    }
}

@Composable
private fun LoginVerification(
    model: AppModel,
    username: String,
    password: String,
    close: () -> Unit,
    invalid: (ApiFailure) -> Unit,
) {
    var challenge by remember { mutableStateOf<LoginChallenge?>(null) }
    var message by remember { mutableStateOf("") }
    var attempt by remember { mutableIntStateOf(0) }
    var loading by remember { mutableStateOf(true) }
    var submitting by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(attempt) {
        challenge = null
        loading = true
        try {
            challenge = LoginChallenge(model.api.captcha())
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            message = failure.message ?: "无法读取验证图片，请重试。"
        } finally {
            loading = false
        }
    }
    MotionBottomSheet(onDismissRequest = close, dismissible = !submitting) { dismiss ->
        Column(
            Modifier.fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(start = 20.dp, end = 20.dp, bottom = 20.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("安全验证", Modifier.weight(1f), style = MaterialTheme.typography.titleLarge)
                TextButton({ dismiss {} }, enabled = !submitting) { Text("取消") }
            }
            if (message.isNotBlank()) Text(message, color = MaterialTheme.colorScheme.error)
            if (loading) LinearProgressIndicator(Modifier.fillMaxWidth())
            val artwork = challenge
            if (artwork != null) {
                Text("向右拖动滑块，对准图片中的缺口。")
                key(artwork.id, attempt) {
                    LoginSlider(artwork, submitting) { position ->
                        if (!submitting) {
                            submitting = true
                            scope.launch {
                                try {
                                    model.api.login(username, password, artwork.id, position)
                                    close()
                                    model.run { model.reload() }
                                } catch (failure: ApiFailure) {
                                    when (failure.status) {
                                        401,
                                        422 -> invalid(failure)
                                        400 -> {
                                            message = "验证未通过，请再试一次。"
                                            attempt++
                                        }
                                        else -> {
                                            challenge = null
                                            message = failure.message.orEmpty()
                                        }
                                    }
                                } catch (cancelled: CancellationException) {
                                    throw cancelled
                                } catch (failure: Exception) {
                                    challenge = null
                                    message = failure.message ?: "登录失败，请重试。"
                                } finally {
                                    submitting = false
                                }
                            }
                        }
                    }
                }
            }
            TextButton(
                {
                    message = ""
                    attempt++
                },
                enabled = !loading && !submitting,
            ) {
                Text(if (artwork == null) "重新加载验证" else "换一张图片")
            }
        }
    }
}

@Composable
private fun LoginSlider(challenge: LoginChallenge, submitting: Boolean, verify: (Int) -> Unit) {
    var position by remember { mutableFloatStateOf(0f) }
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val thumb = 50.dp
        val inset = 3.dp
        val travel = (maxWidth - thumb - inset * 2).coerceAtLeast(1.dp)
        val travelPx = with(LocalDensity.current) { travel.toPx() }
        val imageWidth = maxWidth
        val size = imageWidth * (challenge.size.toFloat() / challenge.width)
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Box(
                Modifier.fillMaxWidth()
                    .aspectRatio(challenge.width.toFloat() / challenge.height)
                    .clip(MaterialTheme.shapes.small),
                contentAlignment = Alignment.CenterStart,
            ) {
                AsyncImage(
                    challenge.image,
                    null,
                    Modifier.matchParentSize(),
                    contentScale = ContentScale.FillBounds,
                )
                AsyncImage(
                    challenge.piece,
                    null,
                    Modifier.offset(x = (imageWidth - size) * position).size(size),
                    contentScale = ContentScale.FillBounds,
                )
            }
            Box(
                Modifier.fillMaxWidth()
                    .height(54.dp)
                    .clip(MaterialTheme.shapes.small)
                    .background(MaterialTheme.colorScheme.background)
                    .semantics {
                        contentDescription = "验证滑块"
                        stateDescription =
                            if (submitting) "正在验证" else "${(position * 100).roundToInt()}%"
                        progressBarRangeInfo = ProgressBarRangeInfo(position, 0f..1f)
                        setProgress {
                            if (submitting) false
                            else {
                                position = it.coerceIn(0f, 1f)
                                true
                            }
                        }
                        customActions =
                            listOf(
                                CustomAccessibilityAction("提交验证") {
                                    if (submitting || position == 0f) false
                                    else {
                                        verify((position * 1000).roundToInt())
                                        true
                                    }
                                }
                            )
                    },
                contentAlignment = Alignment.CenterStart,
            ) {
                if (position == 0f && !submitting)
                    Text(
                        "拖动滑块拼合图片",
                        Modifier.align(Alignment.Center).padding(start = thumb, end = 6.dp),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        style = MaterialTheme.typography.bodyMedium,
                    )
                Box(
                    Modifier.offset(x = inset + travel * position)
                        .size(thumb, 48.dp)
                        .clip(MaterialTheme.shapes.small)
                        .background(MaterialTheme.colorScheme.primary)
                        .draggable(
                            rememberDraggableState { delta ->
                                position = (position + delta / travelPx).coerceIn(0f, 1f)
                            },
                            Orientation.Horizontal,
                            enabled = !submitting,
                            onDragStopped = {
                                if (position > 0f) verify((position * 1000).roundToInt())
                            },
                        ),
                    contentAlignment = Alignment.Center,
                ) {
                    if (submitting)
                        CircularProgressIndicator(
                            Modifier.size(20.dp),
                            color = MaterialTheme.colorScheme.onPrimary,
                            strokeWidth = 2.dp,
                        )
                    else
                        Icon(
                            Icons.Outlined.ChevronRight,
                            null,
                            tint = MaterialTheme.colorScheme.onPrimary,
                        )
                }
            }
        }
    }
}
