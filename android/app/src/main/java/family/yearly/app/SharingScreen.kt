package family.yearly.app

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.Alignment
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import java.time.LocalDate
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.json.JSONObject

internal data class ShareSubmission(val path: String, val body: JSONObject) {
    val copy get() = path.endsWith("/copy")
    val optionsPath get() = "$path/card-copy-options"
}

private val shareDurations = listOf("1" to "1 小时", "6" to "6 小时", "24" to "1 天", "72" to "3 天", "168" to "7 天")

data class TimelineShareInput(
    val profiles: Set<Int> = emptySet(),
    val start: String? = null,
    val end: String? = null,
    val omitted: List<String> = emptyList(),
) {
    fun selected(available: List<Profile>): Set<Int> = available.filter {
        if (profiles.isNotEmpty()) it.id in profiles
        else it.type == "child" || (it.type == "person" && it.raw.text("relationship") == "孩子")
    }.map { it.id }.toSet()
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SharesScreen(
    model: AppModel, selection: Set<Int>, close: () -> Unit, startCreating: Boolean = false, batchName: String = "",
    input: TimelineShareInput = TimelineShareInput(),
) {
    val context = LocalContext.current
    var rows by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    var creating by remember { mutableStateOf(startCreating || selection.isNotEmpty()) }
    var title by remember { mutableStateOf("") }
    var start by remember { mutableStateOf(input.start ?: LocalDate.now().toString()) }
    var end by remember { mutableStateOf(input.end ?: LocalDate.now().toString()) }
    var datesEdited by remember { mutableStateOf(false) }
    var missingProfiles by remember { mutableStateOf(false) }
    var confirmedScope by remember { mutableStateOf(false) }
    val needsConfirmation = missingProfiles || input.omitted.isNotEmpty()
    var hours by remember { mutableStateOf("24") }
    var revision by remember { mutableIntStateOf(0) }
    var error by remember { mutableStateOf("") }
    var saving by remember { mutableStateOf(false) }
    var aiCopy by remember { mutableStateOf(true) }
    var copySource by remember { mutableStateOf<JSONObject?>(null) }
    var pending by remember { mutableStateOf<ShareSubmission?>(null) }
    var link by remember { mutableStateOf("") }
    var revoke by remember { mutableStateOf<JSONObject?>(null) }
    var profiles by remember { mutableStateOf<List<Profile>?>(null) }
    var profileIds by remember { mutableStateOf<Set<Int>>(emptySet()) }
    var allProfiles by remember { mutableStateOf(false) }
    var profileError by remember { mutableStateOf("") }
    var profileLoadAttempt by remember { mutableIntStateOf(0) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(revision) { model.run { rows = model.api.getArray("/shares", true) } }
    LaunchedEffect(Unit) {
        model.run {
            val bounds = model.api.getObject("/shares/bounds", true)
            if (!datesEdited) {
                if (input.start == null) bounds.text("earliest").takeIf(String::isNotBlank)?.let { start = it }
                if (input.end == null) bounds.text("latest").takeIf(String::isNotBlank)?.let { end = it }
            }
        }
    }
    LaunchedEffect(creating, profileLoadAttempt) {
        if (!creating) return@LaunchedEffect
        profiles = null
        profileError = ""
        try {
            val loaded = model.api.getArray("/children", true).map(::Profile)
            profileIds = input.selected(loaded)
            allProfiles = input.profiles.isEmpty() && profileIds.isEmpty()
            missingProfiles = !profileIds.containsAll(input.profiles)
            confirmedScope = false
            profiles = loaded
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            profileError = failure.message ?: "加载人物失败"
        }
    }
    suspend fun shareLink(row: JSONObject): String {
        check(!row.optBoolean("revoked") && !row.optBoolean("expired")) { "此分享已经失效，可创建相同范围的新分享。" }
        val token =
            row.text("token").ifBlank {
                model.api.getObject("/shares/${row.getInt("id")}/link", true).getString("token")
            }
        check(Regex("[A-Za-z0-9_-]+").matches(token)) { "分享链接无效" }
        return requireNotNull(model.api.site).resolve("share/$token").toString()
    }
    suspend fun submit(request: ShareSubmission, cardChoice: JSONObject?) {
        val body = JSONObject(request.body.toString())
        if (cardChoice != null) body.put("card_copy", cardChoice)
        val created = model.api.write(request.path, "POST", body)
        if (!request.copy) {
            val batch = request.body.text("batch_name")
            val selected = request.body.ids("media_ids")
            if (!created.has("profile_ids") || created.ids("profile_ids") != request.body.ids("profile_ids") ||
                (batch.isNotEmpty() && (created.text("scope") != "batch" || created.text("batch_name") != batch)) ||
                (selected.isNotEmpty() && (created.text("scope") != "selection" ||
                    created.optInt("selected_count") != selected.size))
            ) {
                model.api.write("/shares/${created.getInt("id")}", "DELETE")
                error("服务端返回的分享范围有误，分享已撤销。")
            }
        }
        revision++
        creating = false
        pending = null
        copySource = null
        link = shareLink(created)
    }

    Column {
        PageBar(
            "分享管理",
            close,
            actions = {
                IconButton({ revision++ }) { Icon(Icons.Outlined.Refresh, "刷新分享") }
                IconButton({ if (!creating) { profiles = null; creating = true } }) { Icon(Icons.Outlined.Add, "创建分享") }
            },
        )
        LazyColumn(
            contentPadding = PaddingValues(20.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            if (rows.isEmpty() && !model.busy)
                item { EmptyState("还没有分享记录", "选择日期范围，或从时间线选择影像后创建分享。") }
            items(rows, key = { it.getInt("id") }) { row ->
                val usable = !row.optBoolean("revoked") && !row.optBoolean("expired")
                Text(
                    row.text("card_title").ifBlank { "时光分享" },
                    style = MaterialTheme.typography.titleMedium,
                )
                Text(
                    when (row.text("scope")) {
                        "batch" -> "批次 · ${row.text("batch_name")}"
                        "selection" -> "指定影像 · ${row.optInt("selected_count")} 项"
                        else -> "${row.text("start_date")} 至 ${row.text("end_date")}"
                    },
                )
                Text(
                    "${if (usable) "有效" else if (row.optBoolean("revoked")) "已撤销" else "已过期"} · 到期 ${row.text("expires_at")}",
                    style = MaterialTheme.typography.bodySmall,
                )
                Text(
                    "${row.optInt("visit_count")} 次访问 · ${row.optInt("visitor_count")} 位访客",
                    style = MaterialTheme.typography.labelMedium,
                )
                Row {
                    if (usable) {
                        TextButton({ model.run { link = shareLink(row) } }) { Text("查看链接") }
                        TextButton({
                            model.run {
                                val url = shareLink(row)
                                context.startActivity(
                                    Intent.createChooser(
                                        Intent(Intent.ACTION_SEND)
                                            .setType("text/plain")
                                            .putExtra(Intent.EXTRA_TEXT, url),
                                        "分享家庭时光",
                                    )
                                )
                            }
                        }) {
                            Text("分享")
                        }
                        TextButton({ revoke = row }) { Text("撤销") }
                    }
                    if (row.optBoolean("can_copy", true))
                        TextButton({ copySource = row }) { Text("复制范围新建") }
                }
                HorizontalDivider()
            }
        }
    }
    if (creating && pending == null)
        MotionBottomSheet(onDismissRequest = { creating = false }, dismissible = !saving) { _ ->
            Column(
                Modifier.padding(20.dp).imePadding().verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                Text(
                    if (batchName.isNotEmpty()) "分享批次 · $batchName" else if (selection.isEmpty()) "按日期分享" else "分享所选 ${selection.size} 项",
                    style = MaterialTheme.typography.titleLarge,
                )
                Field("分享标题", title) { title = it }
                val people = profiles
                if (people != null) {
                    if (needsConfirmation) {
                        if (input.omitted.isNotEmpty()) Text("日期链接不会沿用这些筛选条件 · " + input.omitted.joinToString("、"))
                        if (missingProfiles) Text("部分已选档案不可用，请重新核对分享人物。")
                        ToggleRow("我确认按所选日期和人物范围预览", confirmedScope, enabled = !saving) { confirmedScope = it }
                    }
                    PeoplePicker(model, profileIds, profiles = people, title = "分享人物", enabled = !saving,
                        choices = {
                            FilterChip(allProfiles, { allProfiles = true; profileIds = emptySet() },
                                label = { Text("全部内容") }, enabled = !saving)
                        },
                    ) {
                        allProfiles = false
                        profileIds = it
                    }
                    if (!allProfiles && profileIds.isEmpty())
                        Text("请选择至少一位人物，或选择全部内容。", style = MaterialTheme.typography.bodySmall)
                    else if (profileIds.size > 1)
                        Text("包含关联任一所选人物的内容。", style = MaterialTheme.typography.bodySmall)
                } else if (profileError.isNotBlank()) {
                    ErrorBanner(profileError)
                    TextButton({ profileLoadAttempt++ }) { Text("重新加载人物") }
                } else {
                    Text("正在加载人物…", style = MaterialTheme.typography.bodySmall)
                }
                if (selection.isEmpty() && batchName.isEmpty()) {
                    DateField("内容开始日期", start) { datesEdited = true; start = it }
                    DateField("内容结束日期", end) { datesEdited = true; end = it }
                    Text("链接有效期内，新加入且符合范围的内容也会显示。", style = MaterialTheme.typography.bodySmall)
                }
                Choice("链接有效期", hours, shareDurations, enabled = !saving) { hours = it }
                ToggleRow("生成卡片文案", aiCopy, enabled = !saving) { aiCopy = it }
                Text("访客只可阅读允许分享的预览内容。", style = MaterialTheme.typography.bodySmall)
                if (error.isNotBlank()) ErrorBanner(error)
                val validDates = start.isNotBlank() && end.isNotBlank() && start <= end
                Button({
                    val body = json("title" to title.trim(), "hours" to hours.toInt(), "profile_ids" to profileIds)
                    if (batchName.isNotEmpty()) body.put("batch_name", batchName)
                    else if (selection.isNotEmpty()) body.put("media_ids", org.json.JSONArray(selection.toList()))
                    else body.put("start_date", start).put("end_date", end)
                    error = ""
                    pending = ShareSubmission("/shares", body)
                }, Modifier.fillMaxWidth(),
                    enabled = !saving && people != null && (!needsConfirmation || confirmedScope) &&
                        (allProfiles || profileIds.isNotEmpty()) &&
                        (selection.isNotEmpty() || batchName.isNotEmpty() || validDates) &&
                        title.codePointCount(0, title.length) <= 120,
                ) { Text("预览访客能看到的内容") }
                Spacer(Modifier.height(24.dp))
            }
        }
    copySource?.takeIf { pending == null }?.let { row ->
        AlertDialog(
            onDismissRequest = { copySource = null },
            title = { Text("复制范围新建") },
            text = {
                Column {
                    Text(row.text("card_title").ifBlank { "时光分享" })
                    Choice("链接有效期", hours, shareDurations) { hours = it }
                    ToggleRow("生成卡片文案", aiCopy) { aiCopy = it }
                }
            },
            confirmButton = {
                TextButton({
                    pending = ShareSubmission("/shares/${row.getInt("id")}/copy", json("hours" to hours.toInt()))
                }) { Text("预览访客能看到的内容") }
            },
            dismissButton = { TextButton({ copySource = null }) { Text("取消") } },
        )
    }
    pending?.let { request ->
        ShareCopyChooser(model.api, request, aiCopy, saving, { pending = null }) { choice ->
            saving = true
            scope.launch {
                try {
                    submit(request, choice)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (failure: Exception) {
                    pending = null
                    error = failure.message ?: "创建分享失败"
                    if (request.copy || !creating) model.error = error
                } finally {
                    saving = false
                }
            }
        }
    }
    if (link.isNotBlank())
        AlertDialog(
            onDismissRequest = { link = "" },
            title = { Text("分享链接") },
            text = { Text(link) },
            confirmButton = {
                TextButton({
                    (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager)
                        .setPrimaryClip(ClipData.newPlainText("Yearly 分享", link))
                    link = ""
                }) {
                    Text("复制链接")
                }
            },
            dismissButton = {
                TextButton({ context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(link))) }) {
                    Text("打开预览")
                }
            },
        )
    revoke?.let { row ->
        ConfirmDialog("撤销分享", "撤销后，访客将无法继续打开此链接。", "撤销分享", { revoke = null }) {
            revoke = null
            model.run {
                model.api.write("/shares/${row.getInt("id")}", "DELETE")
                revision++
            }
        }
    }
}

@Composable
private fun ShareCopyChooser(
    api: YearlyApi, request: ShareSubmission, useAI: Boolean, saving: Boolean,
    close: () -> Unit, create: (JSONObject?) -> Unit,
) {
    var confirmed by remember { mutableStateOf(false) }
    var round by remember { mutableStateOf<JSONObject?>(null) }
    var selection by remember { mutableStateOf<Int?>(null) }
    var generation by remember { mutableIntStateOf(0) }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }
    LaunchedEffect(confirmed, generation) {
        if (!confirmed || !useAI) return@LaunchedEffect
        loading = true
        error = ""
        try {
            val body = if (request.copy) JSONObject() else JSONObject(request.body.toString()).apply { remove("hours"); remove("preview_revision") }
            round?.let { body.put("previous_round", it.getString("round_token")) }
            round = api.write(request.optionsPath, "POST", body, invalidateLists = false)
            selection = null
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            error = failure.message ?: "生成卡片文案失败"
        } finally {
            loading = false
        }
    }
    if (!confirmed) {
        GuestPreview(api, request, useAI, saving, close) { revision ->
            request.body.put("preview_revision", revision)
            if (useAI) confirmed = true else create(null)
        }
    } else MotionBottomSheet(onDismissRequest = close, dismissible = !saving) { _ ->
        LazyColumn(contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            item { Text("选择卡片文案", style = MaterialTheme.typography.titleLarge) }
            if (loading) item { LinearProgressIndicator(Modifier.fillMaxWidth()); Text("正在生成文案…") }
            if (error.isNotEmpty()) item { ErrorBanner(error) }
            val options = round?.objects("options").orEmpty()
            items(options.size) { index ->
                val option = options[index]
                Surface(onClick = { selection = index }, enabled = !saving && !loading,
                    color = if (selection == index) MaterialTheme.colorScheme.primaryContainer else MaterialTheme.colorScheme.surface,
                    shape = MaterialTheme.shapes.medium) {
                    Row(Modifier.fillMaxWidth().padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                        RadioButton(selection == index, onClick = null)
                        Spacer(Modifier.width(8.dp))
                        Column {
                            Text(option.text("title"), style = MaterialTheme.typography.titleMedium)
                            Text(option.text("description"), style = MaterialTheme.typography.bodyMedium)
                        }
                    }
                }
            }
            item {
                TextButton({ generation++ }, enabled = !saving && !loading) {
                    Text(if (options.isEmpty()) "重新生成" else "换一批文案")
                }
                TextButton({ create(null) }, enabled = !saving) { Text("直接创建链接") }
                Button({
                    val index = selection ?: return@Button
                    val token = round?.getString("round_token") ?: return@Button
                    create(json("round_token" to token, "index" to index))
                }, Modifier.fillMaxWidth(), enabled = selection != null && !saving && !loading) {
                    Text(if (saving) "正在创建…" else "使用所选文案")
                }
            }
        }
    }
}
