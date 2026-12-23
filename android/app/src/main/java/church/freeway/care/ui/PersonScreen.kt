package church.freeway.care.ui

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material3.Icon
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxState
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import church.freeway.care.data.Repo
import church.freeway.care.data.TimelineItem
import church.freeway.care.data.s
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject


@Composable
fun PersonScreen(id: String, onNote: (String) -> Unit, onOpenPerson: (String) -> Unit = {}) {
    val ctx = LocalContext.current
    val repo = remember { Repo(ctx) }
    val scope = rememberCoroutineScope()
    var person by remember { mutableStateOf<JsonObject?>(null) }
    var undo by remember { mutableStateOf<Pair<String, String>?>(null) }   // (log id, what was logged)
    var timelineKey by remember { mutableIntStateOf(0) }
    LaunchedEffect(undo) { if (undo != null) { kotlinx.coroutines.delay(15_000); undo = null } }
    LaunchedEffect(id) { person = runCatching { repo.person(id) }.getOrNull() }
    val p = person ?: return Centered { Text("Loading…") }
    val phone = p.s("phone_e164")
    val reloadPerson: () -> Unit = { scope.launch { person = runCatching { repo.person(id) }.getOrNull() } }
    // One card, top to bottom: everything we know, each section editable in place (Roy, 2026-12-10).
    LazyColumn(contentPadding = androidx.compose.foundation.layout.PaddingValues(bottom = 88.dp)) {
        item(key = "header") {
            Column(Modifier.padding(Space.l)) {
                val name = listOfNotNull(p.s("nickname") ?: p.s("first_name"), p.s("last_name")).joinToString(" ")
                // Name card: brand-tinted, photo ringed in deep green.
                androidx.compose.material3.Surface(color = MaterialTheme.colorScheme.primaryContainer, shape = MaterialTheme.shapes.large,
                    modifier = Modifier.fillMaxWidth()) {
                    Row(Modifier.padding(Space.l), verticalAlignment = androidx.compose.ui.Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(Space.l)) {
                        Avatar(p.s("photo_url"), name, 72, Modifier.shared("avatar-$id")
                            .border(3.dp, MaterialTheme.colorScheme.primary, androidx.compose.foundation.shape.CircleShape))
                        Column {
                            Text(name, style = MaterialTheme.typography.headlineSmall, color = MaterialTheme.colorScheme.onPrimaryContainer)
                            listOfNotNull(p.s("path_stage")?.replaceFirstChar { it.uppercase() }, p.s("next_step")).takeIf { it.isNotEmpty() }?.let {
                                Text(it.joinToString(" · "), style = MaterialTheme.typography.bodyMedium,
                                    color = MaterialTheme.colorScheme.onPrimaryContainer.copy(alpha = 0.8f))
                            }
                        }
                    }
                }
                KidControl(id, p, reloadPerson)
                if (p.s("archived_at") == null) MyListButton(id, p.s("assigned_pastor"), reloadPerson)
                // Where they're at: drag by feel, saves on release. Tap the heading to fold it away (remembered).
                var slidersOpen by rememberSaveable { mutableStateOf(true) }
                TextButton(onClick = { slidersOpen = !slidersOpen }, contentPadding = androidx.compose.foundation.layout.PaddingValues(0.dp)) {
                    Text(if (slidersOpen) "Where they're at ▾" else "Where they're at ▸", style = MaterialTheme.typography.titleSmall)
                }
                androidx.compose.animation.AnimatedVisibility(slidersOpen) { ProfileSliders(id, p.s("attend_pattern"), p.s("path_stage")) }
                if (p.s("needs_care") == "true") Text("Needs care", color = MaterialTheme.colorScheme.error)
                DataRequestButton(id)
                PersonCareLevel(id, isPastor = true, onOpenPerson = onOpenPerson, showBadge = false)
                if (p.s("archived_at") == null) NotOursButton(repo, id,
                    listOfNotNull(p.s("nickname") ?: p.s("first_name"), p.s("last_name")).joinToString(" "),
                    onDone = { scope.launch { person = runCatching { repo.person(id) }.getOrNull() } })
                else Text("Hidden: not ours" + (p.s("archive_reason")?.let { r -> " (" + (NOT_OURS.firstOrNull { it.first == r }?.second ?: r) + (p.s("archive_note")?.let { ", $it" } ?: "") + ")" } ?: ""),
                    style = MaterialTheme.typography.bodySmall)
                LastMetRow(id, onNote = onNote)
                Row(Modifier.padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (phone != null && p.s("do_not_text") != "true") Button(onClick = {
                        scope.launch { undo = repo.logContact(id, "sms", "out", "tap_to_text") to "Logged a text"; timelineKey++ }; ctx.openText(phone, null)
                    }) { Text("Text") }
                    if (phone != null) OutlinedButton(onClick = {
                        scope.launch { undo = repo.logContact(id, "call", "out", "tap_to_call") to "Logged a call"; timelineKey++ }; ctx.openDialer(phone)
                    }) { Text("Call") }
                    OutlinedButton(onClick = { onNote(id) }) { Text("Note") }
                }
                // Undo slides in under the buttons and folds away after 15 s.
                val lastUndo = remember { mutableStateOf<Pair<String, String>?>(null) }.apply { if (undo != null) value = undo }
                androidx.compose.animation.AnimatedVisibility(undo != null) {
                    val (logId, label) = lastUndo.value ?: ("" to "")
                    Row(verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                        Text(label, style = MaterialTheme.typography.bodySmall)
                        TextButton(onClick = { scope.launch { runCatching { repo.removeContact(logId) }; undo = null; timelineKey++ } }) { Text("Undo") }
                    }
                }
            }
        }
        item(key = "contact") { ContactSection(id, p, reloadPerson) }
        item(key = "household") { HouseholdSection(id, p.s("household_id"), onOpenPerson) }
        item(key = "about") { AboutSections(repo, id, p.s("notes_consent") == "true", reloadPerson) }
        item(key = "promises") { PromisesSection(repo, id) }
        item(key = "timeline") { TimelineSection(repo, id, timelineKey) }
        item(key = "care") {
            // Opened on purpose: every care read is audited, so scrolling past doesn't read them.
            var open by rememberSaveable(id) { mutableStateOf(false) }
            SectionTitle("Care (private)")
            if (open) CareTab(repo, id)
            else TextButton(onClick = { open = true }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Show prayer, pressure points and private notes") }
        }
    }
}

@Composable
private fun TimelineSection(repo: Repo, id: String, reloadKey: Int) {
    val scope = rememberCoroutineScope()
    var reload by remember { mutableIntStateOf(0) }
    var items by remember { mutableStateOf<List<TimelineItem>?>(null) }
    var editing by remember { mutableStateOf<TimelineItem?>(null) }
    LaunchedEffect(id, reloadKey, reload) { items = runCatching { repo.timeline(id) }.getOrDefault(emptyList()) }
    SectionTitle("Timeline")
    val list = items ?: return Text("Loading…", Modifier.padding(horizontal = 16.dp))
    if (list.isEmpty()) return Text("Nothing yet. Texts, calls and notes show up here.", Modifier.padding(horizontal = 16.dp),
        color = MaterialTheme.colorScheme.onSurfaceVariant)
    var all by remember { mutableStateOf(false) }
    Column {
        Text("Your contact logs: swipe left to remove, right to change.", style = MaterialTheme.typography.bodySmall,
            modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp))
        (if (all) list else list.take(15)).forEach { it ->
            val row = @Composable { ListItem(overlineContent = { Text("${shortDate(it.at)} · ${it.kind}") }, headlineContent = { Text(it.text) }) }
            if (it.contactId != null && it.mine) {
                val state = androidx.compose.material3.rememberSwipeToDismissBoxState(confirmValueChange = { v ->
                    when (v) {
                        androidx.compose.material3.SwipeToDismissBoxValue.EndToStart -> {
                            scope.launch { runCatching { repo.removeContact(it.contactId!!) }; reload++ }; true }
                        androidx.compose.material3.SwipeToDismissBoxValue.StartToEnd -> { editing = it; false }
                        else -> false
                    }
                })
                SwipeToDismissBox(state, backgroundContent = { SwipeBackground(state) }) { androidx.compose.material3.Surface { row() } }
            } else row()
            HorizontalDivider()
        }
        if (!all && list.size > 15) TextButton(onClick = { all = true }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Show all ${list.size}") }
    }
    editing?.let { e ->
        androidx.compose.material3.AlertDialog(onDismissRequest = { editing = null },
            title = { Text("What was it?") },
            text = { Column {
                listOf("call" to "Call", "sms" to "Text", "in_person" to "In person", "video" to "Video", "email" to "Email", "card" to "Card").forEach { (k, label) ->
                    TextButton(onClick = { scope.launch { runCatching { repo.editContactChannel(e.contactId!!, k) }; editing = null; reload++ } }) { Text(label) }
                }
            } },
            confirmButton = { TextButton(onClick = { editing = null }) { Text("Cancel") } })
    }
}

/** Care: prayer, pressure points, private notes. Behind the app lock (own prompt in strict mode, §6); reads are audited. */
@Composable
private fun CareTab(repo: Repo, id: String) = SensitiveGate("Prayer, pressure points and private notes", "Open care notes") {
    CareContent(repo, id)
}

@Composable
private fun CareContent(repo: Repo, id: String) {
    var data by remember { mutableStateOf<Map<String, List<JsonObject>>?>(null) }
    LaunchedEffect(id) { data = runCatching { repo.care(id) }.getOrDefault(emptyMap()) }
    val d = data ?: return Text("Loading…", Modifier.padding(horizontal = 16.dp))
    Column {
        SectionTitle("Prayer")
        d["read_prayer_requests"].orEmpty().forEach {
            ListItem(headlineContent = { Text(it.s("request") ?: "") },
                supportingContent = { Text(listOfNotNull(it.s("status"), it.s("check_back_on")?.let { c -> "check back $c" }).joinToString(" · ")) })
        }
        SectionTitle("Pressure points")
        d["read_pressure_points"].orEmpty().forEach { ListItem(headlineContent = { Text(it.s("description") ?: "") }) }
        SectionTitle("Private notes")
        d["read_private_notes"].orEmpty().forEach { ListItem(overlineContent = { Text(shortDate(it.s("created_at"))) }, headlineContent = { Text(it.s("body") ?: "") }) }
    }
}

@Composable
private fun PromisesSection(repo: Repo, id: String) {
    val scope = rememberCoroutineScope()
    var reload by remember { mutableIntStateOf(0) }
    var list by remember { mutableStateOf<List<JsonObject>?>(null) }
    LaunchedEffect(id, reload) { list = runCatching { repo.promises(id) }.getOrDefault(emptyList()) }
    val l = list ?: return
    if (l.isEmpty()) return
    SectionTitle("Promises")
    Column {
        l.forEach { pr ->
            ListItem(headlineContent = { Text(pr.s("promise") ?: "") },
                supportingContent = { Text(listOfNotNull(pr.s("status"), pr.s("due_on")?.let { "due $it" }).joinToString(" · ")) },
                trailingContent = {
                    if (pr.s("status") == "open") TextButton(onClick = { scope.launch { pr.s("id")?.let { repo.markDone(it) }; reload++ } }) { Text("Done") }
                })
        }
    }
}

/** Swipe feedback: the colour deepens and the icon grows as you pass the threshold, with a tick of haptics when it will act. */
@Composable
private fun SwipeBackground(state: SwipeToDismissBoxState) {
    val haptic = androidx.compose.ui.platform.LocalHapticFeedback.current
    val remove = state.dismissDirection == SwipeToDismissBoxValue.EndToStart
    val armed = state.targetValue != SwipeToDismissBoxValue.Settled
    LaunchedEffect(armed) { if (armed) haptic.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.LongPress) }
    val cs = MaterialTheme.colorScheme
    val bg by animateColorAsState(when {
        !armed -> cs.surfaceContainerHigh
        remove -> cs.errorContainer
        else -> cs.primaryContainer
    }, tween(Motion.SHORT), label = "swipeBg")
    val scale by animateFloatAsState(if (armed) 1.15f else 0.85f, tween(Motion.SHORT), label = "swipeIcon")
    val fg = if (remove) cs.onErrorContainer else cs.onPrimaryContainer
    Row(Modifier.fillMaxSize().background(bg).padding(horizontal = Space.xl), verticalAlignment = androidx.compose.ui.Alignment.CenterVertically,
        horizontalArrangement = if (remove) Arrangement.End else Arrangement.Start) {
        Icon(if (remove) Icons.Filled.Delete else Icons.Filled.Edit, contentDescription = null, tint = fg,
            modifier = Modifier.graphicsLayer { scaleX = scale; scaleY = scale })
        Text(if (remove) "Remove" else "Change", color = fg, modifier = Modifier.padding(start = Space.s))
    }
}
