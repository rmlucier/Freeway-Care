package church.freeway.care.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import church.freeway.care.app
import church.freeway.care.data.b
import church.freeway.care.data.s
import io.github.jan.supabase.postgrest.postgrest
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** Person page: "They asked to see / delete their data." Logs it for the admin. */
@Composable
fun DataRequestButton(personId: String) {
    val ctx = LocalContext.current
    val pg = ctx.app.supabase.postgrest
    val scope = rememberCoroutineScope()
    var open by remember { mutableStateOf(false) }
    var kind by remember { mutableStateOf("view") }
    var note by remember { mutableStateOf("") }
    var done by remember { mutableStateOf<String?>(null) }
    TextButton(onClick = { open = true; done = null }) { Text("Data request") }
    if (open) AlertDialog(onDismissRequest = { open = false }, title = { Text("What did they ask for?") },
        text = { Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (done != null) Text(done!!) else {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    FilterChip(kind == "view", { kind = "view" }, { Text("See what we keep") })
                    FilterChip(kind == "delete", { kind = "delete" }, { Text("Delete it all") })
                }
                OutlinedTextField(note, { if (it.length <= 300) note = it }, label = { Text("Note (optional)") })
            }
        } },
        confirmButton = {
            if (done == null) TextButton(onClick = { scope.launch {
                runCatching { pg.rpc("request_data", buildJsonObject { put("p_person", personId); put("p_kind", kind); put("p_note", note.ifBlank { null }) }) }
                    .onSuccess { done = if (kind == "delete") "Logged. Roy deletes everything within 7 days." else "Logged. Roy will go over it with them." }
                    .onFailure { done = "Couldn't log it. Try again." }
            } }) { Text("Log request") } else TextButton(onClick = { open = false }) { Text("Close") }
        },
        dismissButton = { if (done == null) TextButton(onClick = { open = false }) { Text("Cancel") } })
}

/** Admin screen 10 (§9): data requests and their status. */
@Composable
fun DataRequestsScreen() {
    val ctx = LocalContext.current
    val pg = ctx.app.supabase.postgrest
    val scope = rememberCoroutineScope()
    var rows by remember { mutableStateOf<List<JsonObject>?>(null) }
    var reload by remember { mutableIntStateOf(0) }
    var summary by remember { mutableStateOf<JsonObject?>(null) }
    var confirm by remember { mutableStateOf<JsonObject?>(null) }
    LaunchedEffect(reload) { rows = runCatching { pg.rpc("list_data_requests").decodeList<JsonObject>() }.getOrDefault(emptyList()) }
    val list = rows ?: return Centered { Text("Loading…") }
    if (list.isEmpty()) return Centered { Text("No data requests.") }
    LazyColumn {
        items(list, key = { it.s("id")!! }) { r ->
            val open = r.s("status") == "open"
            ListItem(
                headlineContent = { Text("${r.s("person")} · ${if (r.s("kind") == "delete") "delete" else "see what we keep"}") },
                supportingContent = { Text(if (open) "Due ${r.s("due_on")}${if (r.b("overdue")) " · OVERDUE" else ""} · from ${r.s("requested_by") ?: "?"}"
                    else "${r.s("status")} ${r.s("completed_on") ?: ""}") },
                trailingContent = { if (open) Row {
                    if (r.s("kind") == "view") TextButton(onClick = { scope.launch {
                        summary = runCatching { pg.rpc("data_request_summary", buildJsonObject { put("p_request", r.s("id")) }).decodeAs<JsonObject>() }.getOrNull()
                    } }) { Text("Summary") }
                    TextButton(onClick = { confirm = r }) { Text(if (r.s("kind") == "delete") "Delete…" else "Done") }
                } })
            HorizontalDivider()
        }
    }
    summary?.let { s -> AlertDialog(onDismissRequest = { summary = null }, title = { Text("What we keep") },
        text = { LazyColumn { item {
            (s["basics"] as? JsonObject)?.forEach { (k, v) -> Text("${k.replace('_', ' ')}: ${(v as? JsonPrimitive)?.content}") }
            Text("Counts", fontWeight = FontWeight.Bold, modifier = Modifier.padding(top = 8.dp))
            (s["counts"] as? JsonObject)?.forEach { (k, v) -> Text("${k.replace('_', ' ')}: ${(v as? JsonPrimitive)?.content ?: "none"}") }
            Text("Never kept: " + ((s["never_kept"] as? JsonArray)?.joinToString { (it as JsonPrimitive).content } ?: ""), modifier = Modifier.padding(top = 8.dp))
            Text(s.s("explain") ?: "", modifier = Modifier.padding(top = 8.dp))
        } } },
        confirmButton = { TextButton(onClick = { summary = null }) { Text("Close") } }) }
    confirm?.let { r ->
        val delete = r.s("kind") == "delete"
        AlertDialog(onDismissRequest = { confirm = null },
            title = { Text(if (delete) "Delete ${r.s("person")}?" else "Mark done?") },
            text = { Text(if (delete) "Everything about this person is deleted: profile, notes, prayer, contact log, attendance. This can't be undone. Planning Center won't bring them back. The log keeps only their initials." else "You went over it with them.") },
            confirmButton = { Button(onClick = { scope.launch {
                runCatching { pg.rpc("complete_data_request", buildJsonObject { put("p_request", r.s("id")) }) }
                confirm = null; reload++
            } }) { Text(if (delete) "Delete everything" else "Done") } },
            dismissButton = { TextButton(onClick = { scope.launch {
                runCatching { pg.rpc("complete_data_request", buildJsonObject { put("p_request", r.s("id")); put("p_cancel", true) }) }
                confirm = null; reload++
            } }) { Text("They changed their mind") } })
    }
}

/** Admin: the audit log. Who read or changed what, when, and how. Never content. */
@Composable
fun AuditLogScreen() {
    val ctx = LocalContext.current
    val pg = ctx.app.supabase.postgrest
    var days by remember { mutableIntStateOf(7) }
    var sensitive by remember { mutableStateOf(true) }
    var rows by remember { mutableStateOf<List<JsonObject>?>(null) }
    LaunchedEffect(days, sensitive) {
        rows = null
        rows = runCatching { pg.rpc("audit_feed", buildJsonObject { put("p_days", days); put("p_sensitive_only", sensitive) }).decodeList<JsonObject>() }
            .getOrDefault(emptyList())
    }
    Column {
        Row(Modifier.fillMaxWidth().padding(8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            FilterChip(sensitive, { sensitive = !sensitive }, { Text("Sensitive only") })
            listOf(1, 7, 30).forEach { d -> FilterChip(days == d, { days = d }, { Text(if (d == 1) "Today" else "$d days") }) }
        }
        val list = rows
        when {
            list == null -> Centered { Text("Loading…") }
            list.isEmpty() -> Centered { Text("Nothing in this window.") }
            else -> LazyColumn { items(list) { r ->
                ListItem(headlineContent = { Text("${r.s("actor")} ${r.s("action")} ${r.s("what")}${r.s("person")?.let { " · $it" } ?: ""}") },
                    supportingContent = { Text("${r.s("at")?.take(16)?.replace('T', ' ')} UTC · via ${r.s("via")}",
                        style = MaterialTheme.typography.bodySmall) })
                HorizontalDivider()
            } }
        }
    }
}
