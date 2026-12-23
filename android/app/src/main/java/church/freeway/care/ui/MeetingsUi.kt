package church.freeway.care.ui

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.Checkbox
import androidx.compose.material3.FilterChip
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
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import church.freeway.care.data.LastMet
import church.freeway.care.data.MeetingRepo
import church.freeway.care.data.Milestone
import kotlinx.coroutines.launch

private val KINDS = listOf("coffee" to "Coffee", "at_church" to "At church", "home_visit" to "Home visit", "meal" to "Meal", "hospital" to "Hospital", "other" to "Other")

/** Person header line: "Last met: Nov 18, coffee" and a "Met with them" button. Logged, never booked. */
@Composable
fun LastMetRow(personId: String, onNote: (String) -> Unit) {
    val ctx = LocalContext.current
    val repo = remember { MeetingRepo(ctx) }
    val scope = rememberCoroutineScope()
    var last by remember { mutableStateOf<LastMet?>(null) }
    var logging by remember { mutableStateOf(false) }
    var reload by remember { mutableIntStateOf(0) }
    LaunchedEffect(personId, reload) { last = runCatching { repo.lastMet(personId) }.getOrNull() }
    Row(verticalAlignment = Alignment.CenterVertically) {
        val l = last
        Text(when {
            l?.at != null -> "Last met: ${shortDate(l.at)}, ${l.kind?.replace('_', ' ')}" + (l.place?.let { " at $it" } ?: "")
            else -> "No meetings logged"
        } + (l?.upcoming?.let { " · planned ${shortDate(it)}" } ?: ""), style = MaterialTheme.typography.bodySmall)
        TextButton(onClick = { logging = true }) { Text("Met with them") }
    }
    if (logging) {
        var kind by remember { mutableStateOf("coffee") }
        var place by remember { mutableStateOf("") }
        AlertDialog(onDismissRequest = { logging = false }, title = { Text("Log a meeting") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        KINDS.take(3).forEach { (k, label) -> FilterChip(selected = kind == k, onClick = { kind = k }, label = { Text(label) }) }
                    }
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        KINDS.drop(3).forEach { (k, label) -> FilterChip(selected = kind == k, onClick = { kind = k }, label = { Text(label) }) }
                    }
                    OutlinedTextField(place, { place = it }, label = { Text("Where (optional)") }, singleLine = true)
                }
            },
            confirmButton = { TextButton(onClick = {
                scope.launch { runCatching { repo.logMeeting(personId, kind, place) }; logging = false; reload++; onNote(personId) }
            }) { Text("Save, then add a note") } },
            dismissButton = { TextButton(onClick = { logging = false }) { Text("Cancel") } })
    }
}

/** Milestones this week for my people, on Today: "A year ago Sat, Sam got baptized." */
@Composable
fun MilestoneCards(swipe: SwipeOffState, onOpenPerson: (String) -> Unit) {
    val ctx = LocalContext.current
    val repo = remember { MeetingRepo(ctx) }
    var list by remember { mutableStateOf<List<Milestone>>(emptyList()) }
    LaunchedEffect(swipe.version) { list = runCatching { repo.milestones() }.getOrDefault(emptyList()) }
    if (list.isEmpty()) return
    Column(Modifier.padding(horizontal = 12.dp)) {
        Text("Milestones this week", style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary)
        list.forEach { m ->
            SwipeOff(swipe, m.personId, m.name) { Card(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
                Row(Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("${m.name}: ${m.years} year${if (m.years > 1) "s" else ""} since they ${m.milestone} (${shortDate(m.onDate)})",
                        modifier = Modifier.weight(1f))
                    TextButton(onClick = { swipe.off(m.personId, m.name) }) { Text("Don't know them") }
                    TextButton(onClick = { onOpenPerson(m.personId) }) { Text("Open") }
                }
            } }
        }
    }
}

private val PRIVACY = listOf("name_request" to "Name + request", "first_name" to "First name only", "anonymous" to "Anonymous")

/** Share a request (or praise report) with the prayer team. Permission each time; the pastor sends the group text. */
@Composable
fun SharePrayerDialog(prayerId: String, name: String, praise: Boolean, onDone: () -> Unit) {
    val ctx = LocalContext.current
    val repo = remember { MeetingRepo(ctx) }
    val scope = rememberCoroutineScope()
    var privacy by remember { mutableStateOf("first_name") }
    var asked by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    AlertDialog(onDismissRequest = onDone, title = { Text(if (praise) "Praise report to the prayer team" else "Share with the prayer team") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                PRIVACY.forEach { (k, label) -> FilterChip(selected = privacy == k, onClick = { privacy = k }, label = { Text(label) }) }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Checkbox(asked, { asked = it }); Text("$name said yes to sharing, this time")
                }
                error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            }
        },
        confirmButton = { TextButton(enabled = asked, onClick = {
            scope.launch {
                runCatching { repo.sharePrayer(prayerId, privacy, if (praise) "praise" else "request") }
                    .onSuccess { s ->
                        if (s == null || s.phones.isEmpty()) { error = "No prayer team phones yet. Ask Claude to add the team."; return@onSuccess }
                        val i = Intent(Intent.ACTION_SENDTO, Uri.parse("smsto:" + s.phones.joinToString(";"))).putExtra("sms_body", s.text)
                        ctx.startActivity(i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)); onDone()
                    }
                    .onFailure { error = "Couldn't share: ${it.message?.take(120)}" }
            }
        }) { Text("Open Messages") } },
        dismissButton = { TextButton(onClick = onDone) { Text("Cancel") } })
}
