package church.freeway.care.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberSwipeToDismissBoxState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import church.freeway.care.app
import church.freeway.care.data.s
import io.github.jan.supabase.postgrest.postgrest
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put

/** Admin: clean up 10 years of PCO names. Bulk-archive the long gone, then swipe the rest: right Keep, left Archive. */
@Composable
fun CleanupScreen() {
    val ctx = LocalContext.current
    val pg = ctx.app.supabase.postgrest
    val scope = rememberCoroutineScope()
    var reload by remember { mutableIntStateOf(0) }
    var progress by remember { mutableStateOf<JsonObject?>(null) }
    var queue by remember { mutableStateOf<List<JsonObject>>(emptyList()) }
    var years by remember { mutableIntStateOf(3) }
    var preview by remember { mutableStateOf<JsonObject?>(null) }
    var last by remember { mutableStateOf<Pair<String, String>?>(null) }   // (id, name) for Undo
    var msg by remember { mutableStateOf<String?>(null) }
    var notOurs by remember { mutableStateOf<Pair<String, String>?>(null) }
    LaunchedEffect(reload) {
        progress = runCatching { pg.rpc("cleanup_progress").decodeAs<JsonObject>() }.getOrNull()
        queue = runCatching { pg.rpc("triage_queue", buildJsonObject { put("p_limit", 30) }).decodeList<JsonObject>() }.getOrDefault(emptyList())
    }
    LaunchedEffect(years, reload) {
        preview = runCatching { pg.rpc("archive_inactive", buildJsonObject { put("p_years", years); put("p_commit", false) }).decodeAs<JsonObject>() }.getOrNull()
    }
    fun decide(id: String, name: String, choice: String) = scope.launch {
        runCatching { pg.rpc("triage_person", buildJsonObject { put("p_person", id); put("p_choice", choice) }) }
            .onSuccess { last = id to name; msg = "$name: $choice"; queue = queue.filterNot { it.s("id") == id } }
            .onFailure { msg = "Couldn't save. Try again." }
        if (queue.size < 5) reload++
    }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(12.dp)) {
        progress?.let { p ->
            Text("${p.s("left_to_sort")} left to sort · ${p.s("kept")} kept · ${p.s("fringe")} fringe · ${p.s("archived")} archived",
                style = MaterialTheme.typography.bodyMedium)
        }
        Card(Modifier.fillMaxWidth().padding(vertical = 8.dp)) {
            Column(Modifier.padding(12.dp)) {
                Text("Step 1: archive the long gone", style = MaterialTheme.typography.titleSmall)
                Text("No check-in, contact, group, serving, recent first visit, or active family for:", style = MaterialTheme.typography.bodySmall)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    listOf(2, 3, 5, 8).forEach { y -> FilterChip(selected = years == y, onClick = { years = y }, label = { Text("$y+ years") }) }
                }
                preview?.let { pv ->
                    val n = pv.s("count")?.toIntOrNull() ?: 0
                    val sample = (pv["sample"] as? JsonArray)?.jsonArray?.joinToString(", ") { it.jsonPrimitive.content } ?: ""
                    Text(if (n == 0) "No one matches." else "$n people, e.g. $sample", style = MaterialTheme.typography.bodySmall,
                        modifier = Modifier.padding(vertical = 4.dp))
                    if (n > 0) Button(onClick = { scope.launch {
                        runCatching { pg.rpc("archive_inactive", buildJsonObject { put("p_years", years); put("p_commit", true) }).decodeAs<JsonObject>() }
                            .onSuccess { msg = "Archived ${it.s("count")}. Nothing deleted; undo any one from their card or ask Claude."; reload++ }
                            .onFailure { msg = "Couldn't archive. Try again." }
                    } }) { Text("Archive these $n") }
                }
            }
        }
        Text("Step 2: sort the rest", style = MaterialTheme.typography.titleSmall, modifier = Modifier.padding(top = 8.dp))
        Text("Swipe right = Keep · left = Archive · or tap Fringe (comes now and then). Most likely regulars first.",
            style = MaterialTheme.typography.bodySmall)
        msg?.let { m ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(m, style = MaterialTheme.typography.bodySmall)
                last?.let { (id, _) -> TextButton(onClick = { scope.launch {
                    runCatching { pg.rpc("triage_person", buildJsonObject { put("p_person", id); put("p_choice", "undo") }) }
                    last = null; msg = "Undone."; reload++ } }) { Text("Undo") } }
            }
        }
        notOurs?.let { (nid, nname) -> NotOursDialog(nname, onPick = { r, n -> notOurs = null; scope.launch {
            runCatching { pg.rpc("mark_not_ours", buildJsonObject { put("p_person", nid); put("p_reason", r); put("p_note", n) }) }
                .onSuccess { last = nid to nname; msg = "$nname: not ours"; queue = queue.filterNot { it.s("id") == nid } }
                .onFailure { msg = "Couldn't save. Try again." } } }, onDismiss = { notOurs = null }) }
        if (queue.isEmpty()) Text("All sorted. 🎉", modifier = Modifier.padding(16.dp))
        queue.take(8).forEach { r ->
            val id = r.s("id") ?: return@forEach
            val name = r.s("name") ?: ""
            key(id) {
                val state = rememberSwipeToDismissBoxState(confirmValueChange = { v ->
                    when (v) {
                        SwipeToDismissBoxValue.StartToEnd -> { decide(id, name, "keep"); true }
                        SwipeToDismissBoxValue.EndToStart -> { decide(id, name, "archive"); true }
                        else -> false
                    }
                })
                SwipeToDismissBox(state, modifier = Modifier.padding(vertical = 4.dp), backgroundContent = {
                    val keep = state.dismissDirection == SwipeToDismissBoxValue.StartToEnd
                    Row(Modifier.fillMaxSize().padding(horizontal = 20.dp), verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = if (keep) Arrangement.Start else Arrangement.End) {
                        Text(if (keep) "Keep" else "Archive", color = if (keep) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.error)
                    }
                }) {
                    Card(Modifier.fillMaxWidth()) {
                        Row(Modifier.padding(12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            Avatar(r.s("photo_url"), name, 48)
                            Column(Modifier.weight(1f)) {
                                Text(name, style = MaterialTheme.typography.titleMedium)
                                r.s("household")?.let { Text("Family: $it", style = MaterialTheme.typography.bodySmall) }
                                val reasons = (r["reasons"] as? JsonArray)?.joinToString(" · ") { it.jsonPrimitive.content } ?: ""
                                if (reasons.isNotBlank()) Text(reasons, style = MaterialTheme.typography.bodySmall)
                                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                    TextButton(onClick = { decide(id, name, "keep") }) { Text("Keep") }
                                    OutlinedButton(onClick = { decide(id, name, "fringe") }) { Text("Fringe") }
                                    TextButton(onClick = { decide(id, name, "archive") }) { Text("Archive") }
                                    TextButton(onClick = { notOurs = id to name }) { Text("Not ours") }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

val NOT_OURS = listOf("other_church" to "Other church", "donor" to "Gave once / donor", "moved" to "Moved away",
    "deceased" to "Deceased", "other" to "Other")

/** Pick why someone isn't a Freeway person. Other church takes an optional church name. */
@Composable
fun NotOursDialog(name: String, onPick: (reason: String, note: String?) -> Unit, onDismiss: () -> Unit) {
    var church by remember { mutableStateOf("") }
    androidx.compose.material3.AlertDialog(onDismissRequest = onDismiss,
        title = { Text("$name isn't ours") },
        text = { Column {
            Text("Hidden everywhere, stays hidden when Planning Center syncs. Not deleted; Undo brings them back.",
                style = MaterialTheme.typography.bodySmall)
            androidx.compose.material3.OutlinedTextField(church, { church = it.take(120) }, singleLine = true,
                label = { Text("Which church? (optional)") }, modifier = Modifier.padding(vertical = 8.dp))
            NOT_OURS.forEach { (k, label) ->
                TextButton(onClick = { onPick(k, if (k == "other_church") church.trim().ifBlank { null } else null) }) { Text(label) }
            }
        } },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Cancel") } })
}

/** Profile action (admin): mark someone as not a Freeway person. */
@Composable
fun NotOursButton(repo: church.freeway.care.data.Repo, id: String, name: String, onDone: () -> Unit) {
    val scope = rememberCoroutineScope()
    var open by remember { mutableStateOf(false) }
    var msg by remember { mutableStateOf<String?>(null) }
    TextButton(onClick = { open = true }) { Text("Not ours…") }
    msg?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
    if (open) NotOursDialog(name, onPick = { r, n -> open = false; scope.launch {
        runCatching { repo.markNotOurs(id, r, n) }.onSuccess { onDone() }.onFailure { msg = "Only the admin can do this." } } },
        onDismiss = { open = false })
}
