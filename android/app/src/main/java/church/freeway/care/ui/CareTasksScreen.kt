package church.freeway.care.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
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
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import church.freeway.care.data.CareSlot
import church.freeway.care.data.CareTask
import church.freeway.care.data.CareTaskRepo
import church.freeway.care.data.CircleCard
import church.freeway.care.data.Reminder
import church.freeway.care.data.Volunteer
import kotlinx.coroutines.launch
import java.time.LocalDate
import java.time.format.DateTimeFormatter

private val DAY = DateTimeFormatter.ofPattern("EEEE")
private fun dayName(iso: String) = runCatching { LocalDate.parse(iso).format(DAY) }.getOrDefault(iso)

/** Care tasks (§10d.2): ask volunteers, track yes/no/done, remind the day before. Every text is the pastor's to send. */
@Composable
fun CareTasksScreen() {
    val ctx = LocalContext.current
    val repo = remember { CareTaskRepo(ctx) }
    val scope = rememberCoroutineScope()
    var tasks by remember { mutableStateOf<List<CareTask>?>(null) }
    var reminders by remember { mutableStateOf<List<Reminder>>(emptyList()) }
    var asking by remember { mutableStateOf<Pair<CareTask, CareSlot>?>(null) }
    var reload by remember { mutableIntStateOf(0) }
    LaunchedEffect(reload) {
        tasks = runCatching { repo.openTasks() }.getOrDefault(emptyList())
        reminders = runCatching { repo.reminders() }.getOrDefault(emptyList())
    }
    val list = tasks ?: return Centered { Text("Loading…") }
    LazyColumn {
        if (reminders.isNotEmpty()) {
            item { SectionTitle("Remind for tomorrow") }
            items(reminders, key = { "r-" + it.slotId }) { r ->
                ListItem(headlineContent = { Text(r.volunteer) }, supportingContent = { Text(r.task) },
                    trailingContent = { if (r.phone != null) TextButton(onClick = {
                        scope.launch { runCatching { repo.markReminded(r.slotId) }; reload++ }
                        ctx.openText(r.phone, "Thanks for helping tomorrow with ${r.task.lowercase()}!" + (r.details?.let { " ($it)" } ?: ""))
                    }) { Text("Text") } })
            }
        }
        item { SectionTitle("Open care tasks") }
        if (list.isEmpty()) item { Text("No open tasks. Ask Claude to set one up (\"meal train for the Hendersons, Mon/Wed/Fri\").", modifier = Modifier.padding(16.dp)) }
        items(list, key = { it.id }) { t ->
            Card(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp)) {
                Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(t.title, style = MaterialTheme.typography.titleMedium)
                    t.details?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
                    t.slots.forEach { sl ->
                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text("${dayName(sl.date)}: " + when (sl.status) {
                                "open" -> "open"; "asked" -> "asked ${sl.volunteer}"; "yes" -> "${sl.volunteer} ✓"
                                "no" -> "${sl.volunteer} can't"; else -> "done" }, modifier = Modifier.padding(top = 12.dp))
                            when (sl.status) {
                                "open", "no" -> TextButton(onClick = { asking = t to sl }) { Text("Ask") }
                                "asked" -> { TextButton(onClick = { scope.launch { runCatching { repo.setSlot(sl.id, "yes") }; reload++ } }) { Text("Yes") }
                                             TextButton(onClick = { scope.launch { runCatching { repo.setSlot(sl.id, "no") }; reload++ } }) { Text("No") } }
                                "yes" -> TextButton(onClick = { scope.launch { runCatching { repo.setSlot(sl.id, "done") }; reload++ } }) { Text("Done") }
                                else -> {}
                            }
                        }
                    }
                }
            }
        }
    }
    asking?.let { (t, sl) ->
        AskVolunteerDialog(repo, t, sl, onDismiss = { asking = null }) { v ->
            scope.launch { runCatching { repo.setSlot(sl.id, "asked", v.id) }; asking = null; reload++ }
            v.phone?.let { ctx.openText(it, "Could you help with ${t.title.lowercase()} on ${dayName(sl.date)}? Reply YES if you can.") }
        }
    }
}

@Composable
private fun AskVolunteerDialog(repo: CareTaskRepo, t: CareTask, sl: CareSlot, onDismiss: () -> Unit, onPick: (Volunteer) -> Unit) {
    var vols by remember { mutableStateOf<List<Volunteer>?>(null) }
    LaunchedEffect(t.id) { vols = runCatching { repo.volunteers(t.id) }.getOrDefault(emptyList()) }
    AlertDialog(onDismissRequest = onDismiss, title = { Text("Who could help ${dayName(sl.date)}?") },
        text = {
            Column {
                val v = vols
                when {
                    v == null -> Text("Loading…")
                    v.isEmpty() -> Text("No willing volunteers yet. Mark people as care volunteers (ask Claude).")
                    else -> v.forEach { x ->
                        ListItem(headlineContent = { Text(x.name) }, supportingContent = { Text(x.reasons.joinToString(" · ")) },
                            trailingContent = { OutlinedButton(onClick = { onPick(x) }) { Text("Ask") } })
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Close") } })
}

/** Private cards from the pastor's own circle and rhythms. Shown only to them, at the top of Today. */
@Composable
fun MyCircleCards() {
    val ctx = LocalContext.current
    val repo = remember { CareTaskRepo(ctx) }
    val scope = rememberCoroutineScope()
    var cards by remember { mutableStateOf<List<CircleCard>>(emptyList()) }
    var reload by remember { mutableIntStateOf(0) }
    LaunchedEffect(reload) { cards = runCatching { repo.circleToday() }.getOrDefault(emptyList()) }
    if (cards.isEmpty()) return
    Column(Modifier.padding(horizontal = 12.dp)) {
        Text("For you", style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary)
        cards.forEach { c ->
            Card(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
                Row(Modifier.padding(12.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                    Column(Modifier.weight(1f)) {
                        Text(c.label, style = MaterialTheme.typography.bodyLarge)
                        Text(c.detail, style = MaterialTheme.typography.bodySmall)
                    }
                    TextButton(onClick = { scope.launch { runCatching { repo.circleDone(c) }; reload++ } }) {
                        Text(when (c.kind) { "circle" -> "Talked"; "rhythm" -> "Did it"; else -> "Someone asked" })
                    }
                }
            }
        }
    }
}
