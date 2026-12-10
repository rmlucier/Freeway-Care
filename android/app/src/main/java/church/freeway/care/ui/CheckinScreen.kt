package church.freeway.care.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Checkbox
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ListItem
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.foundation.layout.padding
import androidx.compose.ui.unit.dp
import church.freeway.care.app
import church.freeway.care.data.Repo
import church.freeway.care.data.b
import church.freeway.care.data.s
import io.github.jan.supabase.postgrest.postgrest
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.put

/** Sunday check-in (§13a.1): tap who you talked with. Logs in-person, so Monday won't prompt a text to them. */
@Composable
fun CheckinScreen(onNote: (String) -> Unit) {
    val ctx = LocalContext.current
    val repo = remember { Repo(ctx) }
    val scope = rememberCoroutineScope()
    var list by remember { mutableStateOf<List<JsonObject>?>(null) }
    var talked by remember { mutableStateOf(setOf<String>()) }
    LaunchedEffect(Unit) {
        runCatching { ctx.app.supabase.postgrest.rpc("sunday_checkin_list").decodeList<JsonObject>() }.onSuccess { rows ->
            list = rows; talked = rows.filter { it.b("talked") }.mapNotNull { it.s("person_id") }.toSet()
        }.onFailure { list = emptyList() }
    }
    val l = list ?: return Centered { Text("Loading…") }
    if (l.isEmpty()) return Centered { Text("Nobody to show yet. Check-ins appear after the PCO sync, or mark who was here on the Sunday tab.") }
    LazyColumn {
        item { SermonStepPrompt() }
        item {
            Text(if (l.first().b("from_checkins")) "People here today" else "No check-ins today. Your people:",
                modifier = androidx.compose.ui.Modifier.padding(16.dp))
        }
        items(l, key = { it.s("person_id") ?: "" }) { p ->
            val id = p.s("person_id") ?: return@items
            val done = id in talked
            ListItem(
                modifier = Modifier.clickable(enabled = !done) {
                    talked = talked + id
                    scope.launch { repo.logContact(id, "in_person", "out", "manual") }
                },
                leadingContent = { Checkbox(done, null) },
                headlineContent = { Text(p.s("name") ?: "") },
                supportingContent = { if (!p.b("mine")) Text("not assigned to you") },
                trailingContent = { if (done) TextButton(onClick = { onNote(id) }) { Text("Note") } },
            )
            HorizontalDivider()
        }
    }
}

/** §10b: "Was there a next step today worth following up?" One line → a one-week push to the people who were there. */
@Composable
private fun SermonStepPrompt() {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var step by remember { mutableStateOf("") }
    var money by remember { mutableStateOf(false) }
    var msg by remember { mutableStateOf<String?>(null) }
    androidx.compose.foundation.layout.Column(Modifier.padding(16.dp)) {
        Text("Was there a next step today worth following up?", style = androidx.compose.material3.MaterialTheme.typography.titleSmall)
        androidx.compose.material3.OutlinedTextField(step, { step = it }, Modifier.padding(top = 6.dp), placeholder = { Text("e.g. read John this week") })
        androidx.compose.foundation.layout.Row(verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
            Checkbox(money, { money = it }); Text("Money topic (close and regular people only, nothing recorded)")
        }
        TextButton(enabled = step.isNotBlank() && msg == null, onClick = { scope.launch {
            runCatching { ctx.app.supabase.postgrest.rpc("create_sermon_step", kotlinx.serialization.json.buildJsonObject {
                put("p_step", step.trim()); put("p_money", money) }) }
                .onSuccess { msg = "Saved. Monday, Claude drafts a personal question for each person; you review and send." }
                .onFailure { msg = it.message }
        } }) { Text("Follow up this week") }
        msg?.let { Text(it) }
    }
}
