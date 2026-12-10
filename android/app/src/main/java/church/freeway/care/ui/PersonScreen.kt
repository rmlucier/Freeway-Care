package church.freeway.care.ui

import androidx.compose.foundation.layout.Arrangement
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
    LaunchedEffect(id) { person = runCatching { repo.person(id) }.getOrNull() }
    val p = person ?: return Centered { Text("Loading…") }
    val phone = p.s("phone_e164")
    Column {
        Column(Modifier.padding(16.dp)) {
            Text(listOfNotNull(p.s("nickname") ?: p.s("first_name"), p.s("last_name")).joinToString(" "),
                style = MaterialTheme.typography.headlineSmall)
            listOfNotNull(p.s("path_stage"), p.s("next_step")).takeIf { it.isNotEmpty() }?.let {
                Text(it.joinToString(" · "), style = MaterialTheme.typography.bodyMedium)
            }
            if (p.s("needs_care") == "true") Text("Needs care", color = MaterialTheme.colorScheme.error)
            DataRequestButton(id)
            PersonCareLevel(id, isPastor = true, onOpenPerson = onOpenPerson)
            PersonRing(id, isPastor = true)
            LastMetRow(id, onNote = onNote)
            Row(Modifier.padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (phone != null && p.s("do_not_text") != "true") Button(onClick = {
                    scope.launch { repo.logContact(id, "sms", "out", "tap_to_text") }; ctx.openText(phone, null)
                }) { Text("Text") }
                if (phone != null) OutlinedButton(onClick = {
                    scope.launch { repo.logContact(id, "call", "out", "tap_to_call") }; ctx.openDialer(phone)
                }) { Text("Call") }
                OutlinedButton(onClick = { onNote(id) }) { Text("Note") }
            }
        }
        TabRow(selectedTabIndex = tab) {
            TABS.forEachIndexed { i, t -> Tab(selected = tab == i, onClick = { tab = i }, text = { Text(t) }) }
        }
        when (tab) {
            0 -> TimelineTab(repo, id)
            1 -> AboutTab(repo, id)
            2 -> CareTab(repo, id)
            else -> PromisesTab(repo, id)
        }
    }
}

@Composable
private fun TimelineTab(repo: Repo, id: String) {
    var items by remember { mutableStateOf<List<TimelineItem>?>(null) }
    LaunchedEffect(id) { items = runCatching { repo.timeline(id) }.getOrDefault(emptyList()) }
    val list = items ?: return Centered { Text("Loading…") }
    if (list.isEmpty()) return Centered { Text("Nothing yet. Add a note after you talk.") }
    LazyColumn { items(list) { ListItem(overlineContent = { Text("${shortDate(it.at)} · ${it.kind}") }, headlineContent = { Text(it.text) }); HorizontalDivider() } }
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

/** Care: prayer, pressure points, private notes. Locked behind biometric every time; reads are audited. */
@Composable
private fun CareTab(repo: Repo, id: String) {
    val ctx = LocalContext.current
    var unlocked by remember { mutableStateOf(false) }
    var data by remember { mutableStateOf<Map<String, List<JsonObject>>?>(null) }
    LaunchedEffect(unlocked) { if (unlocked) data = runCatching { repo.care(id) }.getOrDefault(emptyMap()) }
    if (!unlocked) return Centered {
        Text("Prayer, pressure points and private notes")
        Button(onClick = { ctx.withBiometric("Open care notes") { unlocked = true } }, modifier = Modifier.padding(top = 12.dp)) { Text("Unlock") }
    }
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
