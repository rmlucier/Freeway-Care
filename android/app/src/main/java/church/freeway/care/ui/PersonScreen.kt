package church.freeway.care.ui

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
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
import androidx.compose.material3.Tab
import androidx.compose.material3.TabRow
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

private val TABS = listOf("Timeline", "About", "Care", "Promises")

@Composable
fun PersonScreen(id: String, onNote: (String) -> Unit, onOpenPerson: (String) -> Unit = {}) {
    val ctx = LocalContext.current
    val repo = remember { Repo(ctx) }
    val scope = rememberCoroutineScope()
    var person by remember { mutableStateOf<JsonObject?>(null) }
    var tab by rememberSaveable { mutableIntStateOf(0) }
    var undo by remember { mutableStateOf<Pair<String, String>?>(null) }   // (log id, what was logged)
    var timelineKey by remember { mutableIntStateOf(0) }
    LaunchedEffect(undo) { if (undo != null) { kotlinx.coroutines.delay(15_000); undo = null } }
    LaunchedEffect(id) { person = runCatching { repo.person(id) }.getOrNull() }
    val p = person ?: return Centered { Text("Loading…") }
    val phone = p.s("phone_e164")
    Column {
        Column(Modifier.padding(Space.l)) {
            val name = listOfNotNull(p.s("nickname") ?: p.s("first_name"), p.s("last_name")).joinToString(" ")
            Row(verticalAlignment = androidx.compose.ui.Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.l)) {
                Avatar(p.s("photo_url"), name, 64, Modifier.shared("avatar-$id"))
                Column {
                    Text(name, style = MaterialTheme.typography.headlineSmall)
                    listOfNotNull(p.s("path_stage"), p.s("next_step")).takeIf { it.isNotEmpty() }?.let {
                        Text(it.joinToString(" · "), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
            if (p.s("needs_care") == "true") Text("Needs care", color = MaterialTheme.colorScheme.error)
            DataRequestButton(id)
            PersonCareLevel(id, isPastor = true, onOpenPerson = onOpenPerson)
            PersonRing(id, isPastor = true)
            AttendPicker(repo, id, p.s("attend_pattern"))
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
        TabRow(selectedTabIndex = tab) {
            TABS.forEachIndexed { i, t -> Tab(selected = tab == i, onClick = { tab = i }, text = { Text(t) }) }
        }
        when (tab) {
            0 -> TimelineTab(repo, id, timelineKey)
            1 -> AboutTab(repo, id)
            2 -> CareTab(repo, id)
            else -> PromisesTab(repo, id)
        }
    }
}

@Composable
private fun TimelineTab(repo: Repo, id: String, reloadKey: Int) {
    val scope = rememberCoroutineScope()
    var reload by remember { mutableIntStateOf(0) }
    var items by remember { mutableStateOf<List<TimelineItem>?>(null) }
    var editing by remember { mutableStateOf<TimelineItem?>(null) }
    LaunchedEffect(id, reloadKey, reload) { items = runCatching { repo.timeline(id) }.getOrDefault(emptyList()) }
    val list = items ?: return Centered { Text("Loading…") }
    if (list.isEmpty()) return Centered { Text("Nothing yet. Add a note after you talk.") }
    LazyColumn {
        item { Text("Your contact logs: swipe left to remove, right to change.", style = MaterialTheme.typography.bodySmall,
            modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp)) }
        items(list) { it ->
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

private val ATTEND = listOf("weekly" to "Weekly", "often" to "2–3× a month", "monthly" to "Monthly",
    "few_months" to "Every few months", "holidays" to "Holidays only", "rarely" to "Not in a year+")

/** How often they come, from what the pastor knows. Feeds their ring. Nobody marks attendance each Sunday. */
@Composable
private fun AttendPicker(repo: Repo, id: String, initial: String?) {
    val scope = rememberCoroutineScope()
    var value by remember(id) { mutableStateOf(initial) }
    var open by remember { mutableStateOf(false) }
    Box {
        TextButton(onClick = { open = true }) {
            Text("Comes: " + (ATTEND.firstOrNull { it.first == value }?.second ?: "not set"))
        }
        androidx.compose.material3.DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            (ATTEND + (null to "Not sure (clear)")).forEach { (k, label) ->
                androidx.compose.material3.DropdownMenuItem(text = { Text(label) }, onClick = {
                    open = false
                    scope.launch { runCatching { repo.setAttendPattern(id, k) }.onSuccess { value = k } }
                })
            }
        }
    }
}

private val ABOUT = listOf(
    "relationships" to "Family", "work" to "Work", "life_goals" to "Goals", "dreams" to "Dreams",
    "bible_reading" to "Bible", "gifts_skills" to "Gifts", "interests" to "Interests", "groups" to "Groups",
)

private fun aboutLine(table: String, o: JsonObject): String = when (table) {
    "relationships" -> listOfNotNull(o.s("relation"), o.s("name"), o.s("birthdate")?.let { "b. $it" }).joinToString(" · ")
    "work" -> listOfNotNull(o.s("job_title"), o.s("employer"), o.s("how_its_going")).joinToString(" · ")
    "life_goals" -> o.s("goal") ?: ""
    "dreams" -> o.s("dream") ?: ""
    "bible_reading" -> o.s("book_or_plan") ?: ""
    "gifts_skills" -> o.s("skill") ?: ""
    "interests" -> o.s("interest") ?: ""
    "groups" -> (o["groups"] as? JsonObject)?.let { g -> listOfNotNull(g.s("name"), o.s("role")).joinToString(" · ") } ?: ""
    else -> ""
}

@Composable
private fun AboutTab(repo: Repo, id: String) {
    var data by remember { mutableStateOf<Map<String, List<JsonObject>>?>(null) }
    LaunchedEffect(id) { data = runCatching { repo.about(id) }.getOrDefault(emptyMap()) }
    val d = data ?: return Centered { Text("Loading…") }
    LazyColumn {
        for ((table, title) in ABOUT) {
            val rows = d[table].orEmpty()
            if (rows.isEmpty()) continue
            item { SectionTitle(title) }
            items(rows) { Text(aboutLine(table, it), modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp)) }
        }
        if (d.values.all { it.isEmpty() }) item { Centered { Text("Nothing here yet.") } }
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
    val d = data ?: return Centered { Text("Loading…") }
    LazyColumn {
        item { SectionTitle("Prayer") }
        items(d["read_prayer_requests"].orEmpty()) {
            ListItem(headlineContent = { Text(it.s("request") ?: "") },
                supportingContent = { Text(listOfNotNull(it.s("status"), it.s("check_back_on")?.let { c -> "check back $c" }).joinToString(" · ")) })
        }
        item { SectionTitle("Pressure points") }
        items(d["read_pressure_points"].orEmpty()) { ListItem(headlineContent = { Text(it.s("description") ?: "") }) }
        item { SectionTitle("Private notes") }
        items(d["read_private_notes"].orEmpty()) { ListItem(overlineContent = { Text(shortDate(it.s("created_at"))) }, headlineContent = { Text(it.s("body") ?: "") }) }
    }
}

@Composable
private fun PromisesTab(repo: Repo, id: String) {
    val scope = rememberCoroutineScope()
    var reload by remember { mutableIntStateOf(0) }
    var list by remember { mutableStateOf<List<JsonObject>?>(null) }
    LaunchedEffect(id, reload) { list = runCatching { repo.promises(id) }.getOrDefault(emptyList()) }
    val l = list ?: return Centered { Text("Loading…") }
    if (l.isEmpty()) return Centered { Text("No promises.") }
    LazyColumn {
        items(l) { pr ->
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
