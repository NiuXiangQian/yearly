package family.yearly.app

import android.app.DatePickerDialog
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CalendarMonth
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import java.time.LocalDate
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

@Composable
fun Field(
    label: String,
    value: String,
    enabled: Boolean = true,
    multiline: Boolean = false,
    password: Boolean = false,
    onChange: (String) -> Unit,
) {
    OutlinedTextField(
        value,
        onChange,
        label = { Text(label) },
        enabled = enabled,
        modifier = Modifier.fillMaxWidth(),
        singleLine = !multiline,
        minLines = if (multiline) 3 else 1,
        visualTransformation =
            if (password) PasswordVisualTransformation() else VisualTransformation.None,
    )
}

@Composable
fun DateField(label: String, value: String, onChange: (String) -> Unit) {
    val context = LocalContext.current
    val date = runCatching { LocalDate.parse(value) }.getOrNull() ?: LocalDate.now()
    OutlinedTextField(
        value,
        {},
        label = { Text(label) },
        readOnly = true,
        modifier = Modifier.fillMaxWidth(),
        trailingIcon = {
            Row {
                if (value.isNotBlank())
                    IconButton({ onChange("") }) { Icon(Icons.Outlined.Close, "清除$label") }
                IconButton({
                    DatePickerDialog(
                            context,
                            { _, year, month, day ->
                                onChange(LocalDate.of(year, month + 1, day).toString())
                            },
                            date.year,
                            date.monthValue - 1,
                            date.dayOfMonth,
                        )
                        .show()
                }) {
                    Icon(Icons.Outlined.CalendarMonth, "选择$label")
                }
            }
        },
    )
}

@Composable
fun Choice(
    label: String,
    value: String,
    options: List<Pair<String, String>>,
    enabled: Boolean = true,
    onChange: (String) -> Unit,
) {
    var open by remember { mutableStateOf(false) }
    Column {
        Text(
            label,
            style = MaterialTheme.typography.labelLarge,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Box {
            OutlinedButton({ open = true }, enabled = enabled, modifier = Modifier.fillMaxWidth()) {
                Text(
                    options.firstOrNull { it.first == value }?.second ?: value,
                    Modifier.weight(1f),
                )
                Icon(Icons.Outlined.ExpandMore, "选择$label")
            }
            DropdownMenu(open, { open = false }) {
                options.forEach { (key, title) ->
                    DropdownMenuItem(
                        { Text(title) },
                        {
                            onChange(key)
                            open = false
                        },
                    )
                }
            }
        }
    }
}

@Composable
fun ToggleRow(label: String, value: Boolean, enabled: Boolean = true, onChange: (Boolean) -> Unit) {
    Row(
        Modifier.fillMaxWidth()
            .heightIn(min = 48.dp)
            .toggleable(
                value = value,
                enabled = enabled,
                role = Role.Switch,
                onValueChange = onChange,
            ),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(label, Modifier.weight(1f))
        Switch(value, null, enabled = enabled)
    }
}

@Composable
fun PeoplePicker(
    model: AppModel,
    selected: Set<Int>,
    profiles: List<Profile> = model.profiles,
    title: String = "人物与宠物",
    single: Boolean = false,
    currentProfileId: Int? = null,
    quickLimit: Int? = null,
    enabled: Boolean = true,
    choices: @Composable ColumnScope.() -> Unit = {},
    onChange: (Set<Int>) -> Unit,
) {
    var expanded by rememberSaveable { mutableStateOf(false) }
    var search by rememberSaveable { mutableStateOf("") }
    val dark = MaterialTheme.colorScheme.background.luminance() < .2f
    val accent = if (dark) Color(0xFFADD1BD) else Color(0xFF2E5C47)
    val onAccent = if (dark) Color(0xFF172E21) else Color.White
    val ordered = profiles.sortedBy { it.id != currentProfileId }
    val quickIds = ordered.take(quickLimit ?: ordered.size).map { it.id }.toSet()
    val canExpand = ordered.size > quickIds.size
    val showAll = expanded || !canExpand
    val term = search.trim()
    val visible = ordered.filter { profile ->
        (showAll || profile.id in quickIds || profile.id in selected) &&
            (term.isEmpty() || listOf(profile.label, profile.name, profile.summary).any { it.contains(term, ignoreCase = true) })
    }
    val duplicateNames = profiles.groupingBy { it.label }.eachCount()
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(title, Modifier.weight(1f), style = MaterialTheme.typography.titleSmall)
            if (!single && selected.isNotEmpty()) Text("已选 ${selected.size} 个", style = MaterialTheme.typography.bodySmall)
        }
        if (showAll && profiles.size > 8) Field("搜索档案", search, enabled = enabled) { search = it }
        if (visible.isEmpty()) Text(
            if (term.isBlank()) "暂无可选档案" else "没有匹配的档案",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        BoxWithConstraints(Modifier.fillMaxWidth()) {
            val columns = ((maxWidth + 8.dp) / (76 * LocalDensity.current.fontScale.coerceAtLeast(1f)).dp)
                .toInt().coerceIn(1, 8)
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                visible.chunked(columns).forEach { row ->
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        row.forEach { profile ->
                            key(profile.id) {
                                val checked = profile.id in selected
                                val shape = MaterialTheme.shapes.small
                                val role = if (single) Role.RadioButton else Role.Checkbox
                                Surface(
                                    Modifier.weight(1f),
                                    shape = shape,
                                    color = if (checked) accent.copy(alpha = .12f)
                                        else MaterialTheme.colorScheme.onSurface.copy(alpha = .05f),
                                    border = if (checked) BorderStroke(1.dp, accent.copy(alpha = .65f)) else null,
                                ) {
                                    Column(
                                        Modifier.selectable(checked, enabled, role) {
                                            onChange(if (single) setOf(profile.id)
                                                else if (checked) selected - profile.id else selected + profile.id)
                                        }.heightIn(min = 48.dp).padding(horizontal = 4.dp, vertical = 8.dp),
                                        horizontalAlignment = Alignment.CenterHorizontally,
                                        verticalArrangement = Arrangement.spacedBy(5.dp),
                                    ) {
                                        Box {
                                            FamilyPortrait(model, profile, Modifier.size(36.dp).clearAndSetSemantics {}, CircleShape)
                                            if (profile.id == currentProfileId) {
                                                Surface(Modifier.align(Alignment.TopStart).offset(x = (-4).dp, y = (-2).dp),
                                                    shape = CircleShape) {
                                                    Text("我", Modifier.padding(horizontal = 4.dp), color = MaterialTheme.colorScheme.primary,
                                                        style = MaterialTheme.typography.labelSmall)
                                                }
                                            }
                                            if (checked) Icon(Icons.Outlined.Check, null,
                                                Modifier.align(Alignment.BottomEnd).offset(x = 4.dp).size(18.dp)
                                                    .background(accent, CircleShape).padding(3.dp), tint = onAccent)
                                        }
                                        Text(profile.label, textAlign = TextAlign.Center, minLines = 2, maxLines = 2,
                                            overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.labelMedium)
                                        if ((duplicateNames[profile.label] ?: 0) > 1) Text(
                                            if (profile.name != profile.label) profile.name else profile.summary,
                                            textAlign = TextAlign.Center, maxLines = 2, overflow = TextOverflow.Ellipsis,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.labelSmall,
                                        )
                                    }
                                }
                            }
                        }
                        repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
                    }
                }
            }
        }
        choices()
        if (canExpand) TextButton({
            expanded = !expanded
            if (!expanded) search = ""
        }) { Text(if (expanded) "收起档案" else "展开全部档案") }
    }
}

@Composable
fun FormPage(
    title: String,
    close: () -> Unit,
    saveLabel: String = "保存",
    enabled: Boolean = true,
    onSave: suspend () -> Unit,
    content: @Composable ColumnScope.() -> Unit,
) {
    var saving by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }
    val scope = rememberCoroutineScope()
    var confirmingExit by remember { mutableStateOf(false) }
    BackHandler { if (!saving) confirmingExit = true }
    Column(Modifier.fillMaxSize()) {
        PageBar(title, { confirmingExit = true })
        Column(
            Modifier.weight(1f).imePadding().verticalScroll(rememberScrollState()).padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            content()
            if (error.isNotBlank()) ErrorBanner(error)
            Button(
                {
                    saving = true
                    error = ""
                    scope.launch {
                        try {
                            onSave()
                        } catch (failure: CancellationException) {
                            throw failure
                        } catch (failure: Exception) {
                            error = failure.message ?: "保存失败，请重试。"
                        } finally {
                            saving = false
                        }
                    }
                },
                Modifier.fillMaxWidth().heightIn(min = 50.dp),
                enabled = enabled && !saving,
            ) {
                if (saving) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                else Text(saveLabel)
            }
            Spacer(Modifier.height(24.dp))
        }
    }
    if (confirmingExit)
        ConfirmDialog("结束编辑", "尚未保存的内容将丢失。", "放弃编辑", { confirmingExit = false }, close)
}

@Composable
fun ConfirmDialog(
    title: String,
    message: String,
    confirm: String,
    close: () -> Unit,
    action: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = close,
        title = { Text(title) },
        text = { Text(message) },
        confirmButton = { TextButton(action) { Text(confirm) } },
        dismissButton = { TextButton(close) { Text("取消") } },
    )
}

@Composable
fun SectionTitle(label: String) {
    Text(label, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
}
