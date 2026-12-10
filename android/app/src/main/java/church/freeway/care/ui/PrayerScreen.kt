package church.freeway.care.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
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
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import church.freeway.care.data.CareLogic
import church.freeway.care.data.Repo
import church.freeway.care.data.s
import kotlinx.coroutines.launch
import java.time.LocalDate

/**
 * Prayer (§9 screen 5): open requests by check-back date, and an Answered tab.
 * Sensitive: biometric every time the screen opens; every read is audited server-side.
 */
@Composable
fun PrayerScreen(onOpenPerson: (String) -> Unit) {
    val ctx = LocalContext.current
    var unlocked by remember { mutableStateOf(false) }
    if (!unlocked) return Centered {
        Text("Prayer requests are private to you unless you share them.")
        Button(onClick = { ctx.withBiometric("Open prayer") { unlocked = true } }, modifier = Modifier.padding(top = 12.dp)) { Text("Unlock") }
    }
    PrayerList(onOpenPerson)
}

@Composable
private fun PrayerList(onOpenPerson: (String) -> Unit) {
    val ctx = LocalContext.current
    val repo = remember { Repo(ctx) }
    val scope = rememberCoroutineScope()
    var tab by remember { mutableIntStateOf(0) }
    var reload by remember { mutableIntStateOf(0) }
    var all by remember { mutableStateOf<List<Repo.Prayer>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var answering by remember { mutableStateOf<Repo.Prayer?>(null) }
    var sharing by remember { mutableStateOf<Repo.Prayer?>(null) }
    LaunchedEffect(reload) {
        runCatching { repo.prayers() }.onSuccess { all = it; error = null }.onFailure { error = "Couldn't load. Check your connection." }
    }
    val today = LocalDate.now()
    val me = repo.myId
    Column {
        TabRow(selectedTabIndex = tab) {
            Tab(selected = tab == 0, onClick = { tab = 0 }, text = { Text("Open") })
            Tab(selected = tab == 1, onClick = { tab = 1 }, text = { Text("Answered") })
        }
        error?.let { Text(it, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(16.dp)) }
        val list = all ?: return@Column Centered { Text("Loading…") }
        val shown = if (tab == 0) {
            val open = list.filter { CareLogic.isOpenPrayer(it.row.s("status")) }
            CareLogic.sortOpen(open.map { it.row.s("check_back_on") to (it.row.s("id") ?: "") })
                .mapNotNull { (_, id) -> open.firstOrNull { it.row.s("id") == id } }
        } else list.filter { it.row.s("status") == "answered" }.sortedByDescending { it.row.s("answered_on") ?: "" }
        if (shown.isEmpty()) return@Column Centered {
            Text(if (tab == 0) "No open prayer requests. Tell Claude or add a quick note after you pray with someone." else "Nothing answered yet.")
        }
        LazyColumn {
            items(shown, key = { it.row.s("id") ?: "" }) { pr ->
                val r = pr.row
                val mine = r.s("author_pastor") == me
                ListItem(
                    modifier = Modifier.clickable { r.s("person_id")?.let(onOpenPerson) },
                    overlineContent = { Text(pr.personName) },
                    headlineContent = { Text(r.s("request") ?: "") },
                    supportingContent = {
                        Column {
                            r.s("outcome")?.let { Text("Answered looks like: $it") }
                            if (tab == 0) {
                                val due = CareLogic.dueLabel(r.s("check_back_on"), today)
                                Text(listOfNotNull(r.s("check_back_on")?.let { "Check back $it" }, due.ifBlank { null }, r.s("cadence"),
                                    if (!mine) "shared with you" else null).joinToString(" · "),
                                    color = if (due.isNotBlank()) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant)
                            } else {
                                r.s("how_god_provided")?.let { Text("How God provided: $it") }
                                Text(listOfNotNull(r.s("answered_on"), if (r.s("testimony_ok") == "true") "OK to share" else null).joinToString(" · "))
                            }
                        }
                    },
                )
                if (tab == 0 && mine) Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.End) {
                    TextButton(onClick = {
                        scope.launch { runCatching { repo.prayerCheckedIn(r.s("id")!!, r.s("cadence")) }; reload++ }
                    }) { Text("Checked in") }
                    TextButton(onClick = { answering = pr }) { Text("Answered") }
                    TextButton(onClick = { sharing = pr }) { Text("Prayer team") }
                }
                if (tab == 1 && mine) Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.End) {
                    TextButton(onClick = { sharing = pr }) { Text("Praise report") }
                }
                HorizontalDivider()
            }
        }
    }
    sharing?.let { pr ->
        SharePrayerDialog(pr.row.s("id") ?: "", pr.personName, praise = pr.row.s("status") == "answered", onDone = { sharing = null })
    }
    answering?.let { pr ->
        AnsweredDialog(pr.personName, onDismiss = { answering = null }) { how, ok ->
            scope.launch { runCatching { repo.prayerAnswered(pr.row.s("id")!!, how, ok) }; answering = null; reload++ }
        }
    }
}

@Composable
private fun AnsweredDialog(name: String, onDismiss: () -> Unit, onSave: (String, Boolean) -> Unit) {
    var how by remember { mutableStateOf("") }
    var ok by remember { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Answered") },
        text = {
            Column {
                OutlinedTextField(how, { how = it }, label = { Text("How did God provide?") }, minLines = 3, modifier = Modifier.fillMaxWidth())
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(top = 8.dp)) {
                    Checkbox(ok, { ok = it })
                    Text("$name said it's OK to share this story")
                }
            }
        },
        confirmButton = { TextButton(onClick = { onSave(how, ok) }) { Text("Save") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}
