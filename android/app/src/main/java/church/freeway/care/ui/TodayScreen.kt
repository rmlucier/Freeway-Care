package church.freeway.care.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Button
import androidx.compose.material3.Card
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
import church.freeway.care.app
import church.freeway.care.data.Repo
import church.freeway.care.data.s
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject

@Composable
fun TodayScreen(onOpenPerson: (String) -> Unit, onNote: (String) -> Unit, onSummary: (() -> Unit)? = null, onEvents: (() -> Unit)? = null, onCareTasks: (() -> Unit)? = null) {
    val ctx = LocalContext.current
    val repo = remember { Repo(ctx) }
    val scope = rememberCoroutineScope()
    var items by remember { mutableStateOf<List<JsonObject>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var reload by remember { mutableIntStateOf(0) }
    LaunchedEffect(reload) {
        runCatching { repo.today() }.onSuccess { items = it; error = null }.onFailure { error = "Couldn't load Today. Pull again when you have signal." }
    }
    val list = items
    Column {
    androidx.compose.foundation.layout.Row {
        if (onSummary != null) TextButton(onClick = onSummary, modifier = Modifier.padding(start = 8.dp)) { Text("This week's summary") }
        if (onEvents != null) TextButton(onClick = onEvents) { Text("Events") }
        if (onCareTasks != null) TextButton(onClick = onCareTasks) { Text("Care tasks") }
    }
    OrientationCards()
    MyCircleCards()
    MilestoneCards(onOpenPerson)
    LeaderCheckinCards(onOpenPerson)
    PushCards()
    SignalCards()
    when {
        error != null && list == null -> Centered { Text(error!!); TextButton(onClick = { reload++ }) { Text("Try again") } }
        list == null -> Centered { Text("Loading…") }
        list.isEmpty() -> Centered { Text("Nobody needs you today. Rest is part of the work.") }
        else -> LazyColumn(Modifier.padding(horizontal = 12.dp)) {
            val pinned = list.filter { it.s("section") == "pinned" }
            val today = list.filter { it.s("section") == "today" }
            if (pinned.isNotEmpty()) item { SectionTitle("Waiting on you") }
            items(pinned, key = { "p" + it.s("person_id") }) { TodayCard(it, pinned = true, repo, onOpenPerson, onNote) { reload++ } }
            if (today.isNotEmpty()) item { SectionTitle("Today") }
            items(today, key = { "t" + it.s("person_id") }) { TodayCard(it, pinned = false, repo, onOpenPerson, onNote) { reload++ } }
        }
    }
    }
}

@Composable
private fun TodayCard(item: JsonObject, pinned: Boolean, repo: Repo, onOpenPerson: (String) -> Unit,
                      onNote: (String) -> Unit, changed: () -> Unit) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val id = item.s("person_id") ?: return
    val suggest = item.s("suggest") ?: "text"
    var phone by remember { mutableStateOf<String?>(null) }
    var doNotText by remember { mutableStateOf(false) }
    LaunchedEffect(id) { ctx.app.db.people().get(id)?.let { phone = it.phoneE164; doNotText = it.doNotText } }
    Card(Modifier.fillMaxWidth().padding(vertical = 6.dp)) {
        Column(Modifier.padding(16.dp)) {
            TextButton(onClick = { onOpenPerson(id) }, contentPadding = androidx.compose.foundation.layout.PaddingValues(0.dp)) {
                Text(item.s("name") ?: "", style = MaterialTheme.typography.titleMedium)
            }
            Text(item.s("reason") ?: "", style = MaterialTheme.typography.bodyMedium)
            item.s("opener")?.let { Text("“$it”", style = MaterialTheme.typography.bodyMedium, modifier = Modifier.padding(top = 8.dp)) }
            Row(Modifier.padding(top = 12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                val canText = phone != null && !doNotText && suggest != "call"
                val call: @Composable () -> Unit = {
                    val onCall = {
                        scope.launch { repo.logContact(id, "call", "out", "tap_to_call"); if (!pinned) repo.setPick(id, "called"); changed() }
                        phone?.let { ctx.openDialer(it) }; Unit
                    }
                    if (suggest == "call") Button(onClick = onCall, enabled = phone != null) { Text("Call") }
                    else OutlinedButton(onClick = onCall, enabled = phone != null) { Text("Call") }
                }
                if (suggest == "call") call()
                if (phone != null && !doNotText) {
                    val onText = {
                        scope.launch { repo.logContact(id, "sms", "out", "tap_to_text"); if (!pinned) repo.setPick(id, "texted"); changed() }
                        ctx.openText(phone!!, item.s("opener")); Unit
                    }
                    if (canText) Button(onClick = onText) { Text("Text") } else OutlinedButton(onClick = onText) { Text("Text") }
                }
                if (suggest != "call") call()
            }
            Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                if (pinned) TextButton(onClick = {
                    // Replied outside the app: clears "waiting" (§9 background).
                    scope.launch { repo.logContact(id, "sms", "out", "waiting_cleared"); changed() }
                }) { Text("Replied ✓") }
                else {
                    TextButton(onClick = { scope.launch { repo.setPick(id, "skipped"); changed() } }) { Text("Skip") }
                    TextButton(onClick = { scope.launch { repo.snooze(id, 7, null); repo.setPick(id, "snoozed"); changed() } }) { Text("Snooze a week") }
                }
                TextButton(onClick = { onNote(id) }) { Text("Note") }
            }
        }
    }
}
