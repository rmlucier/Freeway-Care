package church.freeway.care.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import church.freeway.care.data.FamKid
import church.freeway.care.data.Family
import church.freeway.care.data.FamilyRepo
import church.freeway.care.data.MovingUp
import kotlinx.coroutines.launch

private fun kidsLine(kids: List<FamKid>) = kids.joinToString(", ") { k -> k.name + (k.age?.let { " ($it)" } ?: "") }

/** Parent's Care Level, color + label only. Never reasons. */
@Composable
private fun ParentLine(name: String, band: String?, label: String?) =
    Row(verticalAlignment = Alignment.CenterVertically) {
        if (band != null) { BandDot(band, 10); Spacer(Modifier.width(6.dp)) }
        Text(name + (label?.let { " · $it" } ?: ""), style = MaterialTheme.typography.bodyMedium)
    }

@Composable
private fun CaringBanner(text: String) = Card(colors = CardDefaults.cardColors(containerColor = Color(0xFFFFF3E0)),
    modifier = Modifier.fillMaxWidth().padding(vertical = 6.dp)) { Text(text, Modifier.padding(12.dp), color = Color(0xFF6D4C41)) }

/** First run: "How often do you want to connect with each family?" */
@Composable
fun RhythmChooser(onChosen: (Int) -> Unit, onDismiss: (() -> Unit)? = null) = AlertDialog(
    onDismissRequest = { onDismiss?.invoke() },
    title = { Text("How often do you want to connect with each family?") },
    text = { Column { listOf(7 to "Once a week", 14 to "Once every 2 weeks", 30 to "Once a month").forEach { (d, l) ->
        OutlinedButton(onClick = { onChosen(d) }, modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp)) { Text(l) } } } },
    confirmButton = {}, dismissButton = { if (onDismiss != null) TextButton(onClick = onDismiss) { Text("Later") } })

/** Today for families: up to 3, each aimed at helping the parent lead. */
@Composable
fun FamilyTodayScreen(onOpenFamily: (String) -> Unit, onCue: () -> Unit) {
    val ctx = LocalContext.current
    val repo = remember { FamilyRepo(ctx) }
    val scope = rememberCoroutineScope()
    var items by remember { mutableStateOf<List<Family>?>(null) }
    var needsRhythm by remember { mutableStateOf(false) }
    var moving by remember { mutableStateOf<List<MovingUp>>(emptyList()) }
    var err by remember { mutableStateOf<String?>(null) }
    suspend fun load() = runCatching {
        needsRhythm = repo.settings()?.chosen == false
        items = repo.today(); moving = runCatching { repo.movingUp() }.getOrDefault(emptyList()).filter { !it.handedOff }
    }.onFailure { err = it.message }
    LaunchedEffect(Unit) { load() }
    if (needsRhythm) RhythmChooser(onChosen = { d -> scope.launch { repo.setRhythm(d); needsRhythm = false; load() } })
    LazyColumn(Modifier.fillMaxWidth().padding(horizontal = 12.dp)) {
        item { Row(Modifier.fillMaxWidth().padding(vertical = 8.dp), horizontalArrangement = Arrangement.SpaceBetween) {
            Text("Today's families", style = MaterialTheme.typography.titleMedium)
            TextButton(onClick = onCue) { Text("Parent cue") } } }
        err?.let { item { Text(it, color = MaterialTheme.colorScheme.error) } }
        if (items?.isEmpty() == true) item { Text("Every family is on rhythm. Nice work.", Modifier.padding(16.dp)) }
        items(items ?: emptyList(), key = { it.id }) { f ->
            Card(Modifier.fillMaxWidth().padding(vertical = 6.dp).clickable { onOpenFamily(f.id) }) {
                Column(Modifier.padding(14.dp)) {
                    Text(f.name, style = MaterialTheme.typography.titleMedium)
                    Text(kidsLine(f.kids), style = MaterialTheme.typography.bodySmall)
                    if (f.gentle) CaringBanner("${f.awarePastor ?: "Pastor Roy/Elissa"} is caring for this family right now. Check with them before reaching out.")
                    f.reason?.let { Text(it, Modifier.padding(top = 6.dp)) }
                    f.opener?.let { Text("“$it”", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.primary, modifier = Modifier.padding(top = 4.dp)) }
                    Row(Modifier.padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        f.parents.filter { it.phone != null && !it.doNotText }.forEach { p ->
                            Button(onClick = {
                                ctx.openText(p.phone!!, f.opener)
                                scope.launch { runCatching { repo.logContact(p.id, "sms", "tap_to_text") }; load() }
                            }) { Text("Text ${p.name.substringBefore(' ')}") }
                        }
                    }
                }
            }
        }
        if (moving.isNotEmpty()) {
            item { SectionTitle("Moving up to youth soon") }
            items(moving, key = { "m" + it.id }) { m -> ListItem(headlineContent = { Text("${m.name} · ${m.family}") },
                supportingContent = { Text("Birthday ${shortDate(m.birthday)}") }) }
        }
    }
}

@Composable
fun FamiliesScreen(onOpenFamily: (String) -> Unit) {
    val ctx = LocalContext.current
    val repo = remember { FamilyRepo(ctx) }
    var list by remember { mutableStateOf<List<Family>>(emptyList()) }
    LaunchedEffect(Unit) { list = runCatching { repo.all() }.getOrDefault(emptyList()) }
    LazyColumn {
        items(list, key = { it.id }) { f ->
            ListItem(modifier = Modifier.clickable { onOpenFamily(f.id) },
                leadingContent = { if (f.band != null) BandDot(f.band) },
                headlineContent = { Text(f.name) },
                supportingContent = { Text(kidsLine(f.kids) + " · " + (f.daysSince?.let { "$it days ago" } ?: "not yet")) },
                trailingContent = { if (f.due) Text("Due", color = MaterialTheme.colorScheme.primary) })
        }
    }
}

private val MILESTONES = listOf("first_visit" to "First visit", "salvation" to "Salvation", "baptism" to "Baptism",
    "first_serve" to "First serve", "moved_up" to "Moved up a class", "other" to "Other")

@Composable
fun FamilyScreen(id: String, isChildrensPastor: Boolean) {
    val ctx = LocalContext.current
    val repo = remember { FamilyRepo(ctx) }
    val scope = rememberCoroutineScope()
    var f by remember { mutableStateOf<Family?>(null) }
    var noteFor by remember { mutableStateOf<FamKid?>(null) }
    var milestoneFor by remember { mutableStateOf<FamKid?>(null) }
    var handoffFor by remember { mutableStateOf<FamKid?>(null) }
    var flag by remember { mutableStateOf(false) }
    var rhythm by remember { mutableStateOf(false) }
    var msg by remember { mutableStateOf<String?>(null) }
    suspend fun load() { f = runCatching { repo.get(id) }.onFailure { msg = it.message }.getOrNull() }
    LaunchedEffect(id) { load() }
    val fam = f ?: return Centered { Text(msg ?: "Loading…") }
    LazyColumn(Modifier.padding(horizontal = 12.dp)) {
        item {
            Text(fam.name, style = MaterialTheme.typography.headlineSmall, modifier = Modifier.padding(top = 8.dp))
            fam.banner?.let { CaringBanner(it) }
            msg?.let { Text(it, color = MaterialTheme.colorScheme.primary) }
            SectionTitle("Parents")
            fam.parents.forEach { p ->
                Row(Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween) {
                    ParentLine(p.name, p.band, p.bandLabel)
                    if (p.phone != null && !p.doNotText) Row {
                        TextButton(onClick = { ctx.openText(p.phone, null); scope.launch { runCatching { repo.logContact(p.id, "sms", "tap_to_text") } } }) { Text("Text") }
                        TextButton(onClick = { ctx.openDialer(p.phone); scope.launch { runCatching { repo.logContact(p.id, "call", "tap_to_call") } } }) { Text("Call") }
                    }
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(onClick = { rhythm = true }) { Text("Rhythm") }
                OutlinedButton(onClick = { flag = true }) { Text("Tell their pastor") }
            }
            SectionTitle("Kids")
        }
        items(fam.kids, key = { it.id }) { k ->
            Card(Modifier.fillMaxWidth().padding(vertical = 6.dp)) {
                Column(Modifier.padding(12.dp)) {
                    Text(k.name + (k.age?.let { ", $it" } ?: "") + (k.grade?.let { g -> " · " + if (g <= 0) (if (g == 0) "K" else "Pre-K") else "grade $g" } ?: ""),
                        style = MaterialTheme.typography.titleSmall)
                    k.milestones.forEach { (kind, on) -> Text("${MILESTONES.firstOrNull { it.first == kind }?.second ?: kind.replace('_', ' ')} · ${shortDate(on)}", style = MaterialTheme.typography.bodySmall) }
                    k.notes.forEach { (kind, body, _) -> Text((if (kind == "working_on") "Working on: " else "") + body, style = MaterialTheme.typography.bodyMedium, modifier = Modifier.padding(top = 4.dp)) }
                    Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        TextButton(onClick = { noteFor = k }) { Text("Note") }
                        TextButton(onClick = { milestoneFor = k }) { Text("Milestone") }
                        if (isChildrensPastor) TextButton(onClick = { handoffFor = k }) { Text("To youth") }
                    }
                }
            }
        }
    }
    noteFor?.let { k ->
        var body by remember { mutableStateOf("") }; var working by remember { mutableStateOf(false) }; var share by remember { mutableStateOf(false) }
        AlertDialog(onDismissRequest = { noteFor = null }, title = { Text("Note on ${k.name}") },
            text = { Column {
                OutlinedTextField(body, { body = it }, Modifier.fillMaxWidth(), placeholder = { Text("Private to you") })
                Row(verticalAlignment = Alignment.CenterVertically) { Checkbox(working, { working = it }); Text("What they're working on") }
                Row(verticalAlignment = Alignment.CenterVertically) { Checkbox(share, { share = it }); Text("Share with Pastor Roy and Elissa") }
            } },
            confirmButton = { TextButton(enabled = body.isNotBlank(), onClick = { scope.launch {
                runCatching { repo.addNote(k.id, body.trim(), if (working) "working_on" else "note", if (share) repo.pastorIds() else emptyList()) }
                    .onFailure { msg = it.message }
                noteFor = null; load() } }) { Text("Save") } },
            dismissButton = { TextButton(onClick = { noteFor = null }) { Text("Cancel") } })
    }
    milestoneFor?.let { k ->
        AlertDialog(onDismissRequest = { milestoneFor = null }, title = { Text("${k.name}: milestone today") },
            text = { Column { MILESTONES.forEach { (kind, label) -> OutlinedButton(onClick = { scope.launch {
                runCatching { repo.addMilestone(k.id, kind) }.onFailure { msg = it.message }; milestoneFor = null; load() } },
                modifier = Modifier.fillMaxWidth()) { Text(label) } } } },
            confirmButton = {}, dismissButton = { TextButton(onClick = { milestoneFor = null }) { Text("Cancel") } })
    }
    handoffFor?.let { k ->
        var note by remember { mutableStateOf("") }
        AlertDialog(onDismissRequest = { handoffFor = null }, title = { Text("Hand ${k.name} to the youth pastor") },
            text = { OutlinedTextField(note, { note = it }, Modifier.fillMaxWidth(), placeholder = { Text("What should they know?") }) },
            confirmButton = { TextButton(enabled = note.isNotBlank(), onClick = { scope.launch {
                runCatching { repo.handoffToYouth(k.id, note.trim()) }.onSuccess { msg = "Handed off." }.onFailure { msg = it.message }
                handoffFor = null; load() } }) { Text("Hand off") } },
            dismissButton = { TextButton(onClick = { handoffFor = null }) { Text("Cancel") } })
    }
    if (flag) {
        var reason by remember { mutableStateOf("") }
        AlertDialog(onDismissRequest = { flag = false }, title = { Text("Tell their pastor") },
            text = { OutlinedTextField(reason, { reason = it }, Modifier.fillMaxWidth(), placeholder = { Text("Short reason") }) },
            confirmButton = { TextButton(enabled = reason.isNotBlank(), onClick = { scope.launch {
                runCatching { repo.flagForPastor(fam.id, reason.trim()) }.onSuccess { msg = "Sent to their pastor." }.onFailure { msg = it.message }
                flag = false } }) { Text("Send") } },
            dismissButton = { TextButton(onClick = { flag = false }) { Text("Cancel") } })
    }
    if (rhythm) RhythmChooser(onChosen = { d -> scope.launch { runCatching { repo.setFamilyRhythm(fam.id, d) }; msg = "Rhythm set for this family."; rhythm = false } },
        onDismiss = { rhythm = false })
}

/** Weekly parent cue: what kids learned Sunday. Claude turns it into texts; they go through Batches review. */
@Composable
fun ParentCueScreen(onDone: () -> Unit) {
    val ctx = LocalContext.current
    val repo = remember { FamilyRepo(ctx) }
    val scope = rememberCoroutineScope()
    var story by remember { mutableStateOf("") }; var idea by remember { mutableStateOf("") }; var q by remember { mutableStateOf("") }
    var msg by remember { mutableStateOf<String?>(null) }
    Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("What did kids learn Sunday?", style = MaterialTheme.typography.titleMedium)
        OutlinedTextField(story, { story = it }, Modifier.fillMaxWidth(), label = { Text("The story") })
        OutlinedTextField(idea, { idea = it }, Modifier.fillMaxWidth(), label = { Text("The big idea") })
        OutlinedTextField(q, { q = it }, Modifier.fillMaxWidth(), label = { Text("One dinner-table question") })
        Button(enabled = story.isNotBlank() && idea.isNotBlank() && q.isNotBlank(), onClick = { scope.launch {
            runCatching { repo.saveCue(story.trim(), idea.trim(), q.trim()) }
                .onSuccess { msg = "Saved. Ask Claude to “write this week's parent cue”, then review and send in Batches." }
                .onFailure { msg = it.message }
        } }) { Text("Save") }
        msg?.let { Text(it) }
        if (msg?.startsWith("Saved") == true) TextButton(onClick = onDone) { Text("Done") }
    }
}
