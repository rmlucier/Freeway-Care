package church.freeway.care.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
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
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import church.freeway.care.app
import church.freeway.care.data.ChurchEvent
import church.freeway.care.data.EventRepo
import church.freeway.care.data.FollowUp
import church.freeway.care.data.Repo
import kotlinx.coroutines.launch
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter

private val WHEN = DateTimeFormatter.ofPattern("EEE MMM d, h:mm a")
private fun whenText(iso: String) = runCatching { OffsetDateTime.parse(iso).atZoneSameInstant(ZoneId.systemDefault()).format(WHEN) }.getOrDefault(iso.take(16))

/** Events (§10a): follow-ups after events, then upcoming events. Tap one for who to invite personally. */
@Composable
fun EventsScreen(onOpenEvent: (String) -> Unit, onOpenPerson: (String) -> Unit) {
    val ctx = LocalContext.current
    val repo = remember { EventRepo(ctx) }
    var events by remember { mutableStateOf<List<ChurchEvent>?>(null) }
    var follow by remember { mutableStateOf<List<FollowUp>>(emptyList()) }
    var error by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) {
        runCatching { events = repo.upcoming(); follow = repo.followUps() }.onFailure { error = "Couldn't load. Check your connection." }
    }
    val list = events ?: return Centered { Text(error ?: "Loading…") }
    LazyColumn {
        if (follow.isNotEmpty()) {
            item { SectionTitle("After events") }
            items(follow, key = { "f-" + it.personId + it.eventTitle }) { f ->
                ListItem(headlineContent = { Text(f.name) },
                    supportingContent = { Text(if (f.kind == "how_was_it") "Was at ${f.eventTitle}: ask how they liked it" else "Signed up for ${f.eventTitle} but missed it: check in, no guilt") },
                    modifier = Modifier.clickable { onOpenPerson(f.personId) })
                HorizontalDivider()
            }
        }
        item { SectionTitle("Coming up") }
        if (list.isEmpty()) item { Text("No events synced yet. Ask Claude to sync the church calendar.", modifier = Modifier.padding(16.dp)) }
        items(list, key = { it.id }) { e ->
            ListItem(headlineContent = { Text(e.title + if (e.boost > 0) "  ★" else "") },
                supportingContent = { Text(listOfNotNull(whenText(e.startsAt), e.location, e.audience.takeIf { it.isNotEmpty() }?.joinToString(", ")).joinToString(" · ")) },
                modifier = Modifier.clickable { onOpenEvent(e.id) })
            HorizontalDivider()
        }
    }
}

/** Who to invite to one event, with reasons. "Text" opens Messages; the pastor writes and sends. */
@Composable
fun EventInviteScreen(eventId: String, onOpenPerson: (String) -> Unit) {
    val ctx = LocalContext.current
    val repo = remember { EventRepo(ctx) }
    val people = remember { Repo(ctx) }
    val scope = rememberCoroutineScope()
    var mine by rememberSaveable { mutableStateOf(true) }
    var fits by remember { mutableStateOf<List<church.freeway.care.data.InviteFit>?>(null) }
    var invited by remember { mutableStateOf(setOf<String>()) }
    LaunchedEffect(mine) { fits = runCatching { repo.whoToInvite(eventId, mine) }.getOrDefault(emptyList()) }
    val list = fits ?: return Centered { Text("Loading…") }
    LazyColumn {
        item {
            Row(Modifier.padding(12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilterChip(selected = mine, onClick = { mine = true }, label = { Text("My people") })
                FilterChip(selected = !mine, onClick = { mine = false }, label = { Text("Everyone") })
            }
            Text("A personal question, not a flyer. One event mention per person per week.",
                style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(horizontal = 16.dp))
        }
        if (list.isEmpty()) item { Text("No one else fits right now.", modifier = Modifier.padding(16.dp)) }
        items(list, key = { it.personId }) { f ->
            ListItem(headlineContent = { Text(f.name) },
                supportingContent = { Text(f.reasons.joinToString(" · ").ifBlank { "fits this event" }) },
                trailingContent = {
                    if (f.personId in invited) Text("Invited", style = MaterialTheme.typography.labelMedium)
                    else TextButton(onClick = {
                        scope.launch {
                            val phone = ctx.app.db.people().get(f.personId)?.takeIf { !it.doNotText }?.phoneE164
                            runCatching { repo.logInvite(eventId, f.personId) }
                            invited = invited + f.personId
                            if (phone != null) {
                                people.logContact(f.personId, "sms", "out", "tap_to_text")
                                ctx.openText(phone, null)
                            }
                        }
                    }) { Text("Text") }
                },
                modifier = Modifier.clickable { onOpenPerson(f.personId) })
            HorizontalDivider()
        }
    }
}
