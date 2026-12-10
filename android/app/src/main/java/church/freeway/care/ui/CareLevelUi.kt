package church.freeway.care.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.AlertDialog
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
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import church.freeway.care.app
import church.freeway.care.data.Bands
import church.freeway.care.data.CareLevel
import church.freeway.care.data.CareLevelRepo
import church.freeway.care.data.Mentorship
import kotlinx.coroutines.launch

@Composable
fun BandDot(band: String, size: Int = 12) =
    Box(Modifier.size(size.dp).background(Color(Bands.color(band)), CircleShape))

/** Badge: dot + "4 · Needs outreach". Pin mark when a pastor has overridden it. */
@Composable
fun CareBadge(c: CareLevel, onClick: () -> Unit) {
    Row(Modifier.clickable(onClick = onClick).padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        BandDot(c.band)
        Text(listOfNotNull(c.level?.toString(), Bands.label(c.band)).joinToString(" · ") + if (c.overridden) " (pinned)" else "",
            style = MaterialTheme.typography.labelLarge)
    }
}

/** Person header: Care Level badge (tap = why, pastors can pin), plus the Paul & Timothy row. */
@Composable
fun PersonCareLevel(personId: String, isPastor: Boolean, onOpenPerson: (String) -> Unit, showBadge: Boolean = true) {
    val ctx = LocalContext.current
    val repo = remember { CareLevelRepo(ctx) }
    val scope = rememberCoroutineScope()
    var level by remember { mutableStateOf<CareLevel?>(null) }
    var mentors by remember { mutableStateOf<List<Pair<Mentorship, String>>>(emptyList()) }
    var showWhy by remember { mutableStateOf(false) }
    var reload by remember { mutableStateOf(0) }
    LaunchedEffect(personId, reload) {
        level = runCatching { repo.list().firstOrNull { it.personId == personId } }.getOrNull()
        mentors = runCatching {
            repo.mentorships(personId).map { m ->
                val other = if (m.paulId == personId) m.timothyId else m.paulId
                m to (ctx.app.db.people().get(other)?.displayName ?: "someone")
            }
        }.getOrDefault(emptyList())
    }
    val c = level ?: return
    if (showBadge) CareBadge(c) { showWhy = true }
    val paul = mentors.firstOrNull { it.first.timothyId == personId && it.first.kind == "paul_timothy" }
    val timothys = mentors.filter { it.first.paulId == personId && it.first.kind == "paul_timothy" }
    val barnabas = mentors.filter { it.first.kind == "barnabas" }
    if (mentors.isNotEmpty()) Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically) {
        paul?.let { (m, n) -> Text("Paul:", style = MaterialTheme.typography.bodySmall); TextButton(onClick = { onOpenPerson(m.paulId) }) { Text(n + if (m.stalled) " (stalled)" else "") } }
        if (timothys.isNotEmpty()) Text("Timothys:", style = MaterialTheme.typography.bodySmall)
        timothys.forEach { (m, n) -> TextButton(onClick = { onOpenPerson(m.timothyId) }) { Text(n + if (m.stalled) " (stalled)" else "") } }
        barnabas.forEach { (m, n) -> Text("Barnabas:", style = MaterialTheme.typography.bodySmall)
            TextButton(onClick = { onOpenPerson(if (m.paulId == personId) m.timothyId else m.paulId) }) { Text(n) } }
    } else if (c.band == "next_step") {
        Text("Ready for a mentor? Ask Claude to suggest a Paul.", style = MaterialTheme.typography.bodySmall)
    }
    if (showWhy) WhyDialog(c, isPastor, onDismiss = { showWhy = false }, onPin = { lvl, reason ->
        scope.launch { runCatching { repo.override(personId, lvl, reason) }; showWhy = false; reload++ }
    })
}

@Composable
private fun WhyDialog(c: CareLevel, isPastor: Boolean, onDismiss: () -> Unit, onPin: (Int?, String) -> Unit) {
    var pinning by remember { mutableStateOf(false) }
    var lvl by remember { mutableStateOf(c.level?.toString() ?: "") }
    var reason by remember { mutableStateOf("") }
    AlertDialog(onDismissRequest = onDismiss,
        title = { Text(Bands.label(c.band)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(Bands.why(c))
                if (c.overridden) Text("Pinned: ${c.overrideReason ?: ""}", style = MaterialTheme.typography.bodySmall)
                Text("Only pastors and staff see this. Never mention it to them or in a text.", style = MaterialTheme.typography.bodySmall)
                if (pinning) {
                    OutlinedTextField(lvl, { lvl = it.filter(Char::isDigit).take(2) }, label = { Text("Level 1–10") }, singleLine = true)
                    OutlinedTextField(reason, { reason = it }, label = { Text("Reason (required)") }, singleLine = true)
                    Text("Pinned for 30 days.", style = MaterialTheme.typography.bodySmall)
                }
            }
        },
        confirmButton = {
            if (!isPastor) TextButton(onClick = onDismiss) { Text("Close") }
            else if (!pinning) TextButton(onClick = { pinning = true }) { Text("Pin a level") }
            else TextButton(enabled = reason.isNotBlank() && (lvl.toIntOrNull() ?: 0) in 1..10,
                onClick = { onPin(lvl.toInt(), reason.trim()) }) { Text("Pin") }
        },
        dismissButton = {
            if (isPastor && c.overridden && !pinning) TextButton(onClick = { onPin(null, "cleared") }) { Text("Unpin") }
            else if (isPastor) TextButton(onClick = onDismiss) { Text("Close") }
        })
}

/** Staff view (§8b): read-only list by band, with reasons and assigned pastor. No Care tab, no notes. */
@Composable
fun CareLevelsScreen(onOpenPerson: ((String) -> Unit)?) {
    val ctx = LocalContext.current
    val repo = remember { CareLevelRepo(ctx) }
    var band by rememberSaveable { mutableStateOf("care_now") }
    var all by remember { mutableStateOf<List<CareLevel>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) { runCatching { repo.list() }.onSuccess { all = it }.onFailure { error = "Couldn't load. Check your connection." } }
    Column {
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Bands.order.forEach { b ->
                FilterChip(selected = band == b, onClick = { band = b }, leadingIcon = { BandDot(b, 10) }, label = { Text(Bands.short(b)) })
            }
        }
        val list = all?.filter { it.band == band }
        when {
            error != null -> Centered { Text(error!!) }
            list == null -> Centered { Text("Loading…") }
            list.isEmpty() -> Centered { Text("No one here right now.") }
            else -> LazyColumn {
                items(list, key = { it.personId }) { c ->
                    ListItem(
                        headlineContent = { Text(c.name) },
                        supportingContent = { Text(Bands.why(c)) },
                        trailingContent = { c.assignedPastor?.let { Text(it, style = MaterialTheme.typography.labelSmall) } },
                        leadingContent = { BandDot(c.band) },
                        modifier = if (onOpenPerson != null) Modifier.fillMaxWidth().clickable { onOpenPerson(c.personId) } else Modifier.fillMaxWidth())
                    HorizontalDivider()
                }
            }
        }
    }
}
