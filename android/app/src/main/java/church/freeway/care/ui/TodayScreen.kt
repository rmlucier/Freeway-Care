package church.freeway.care.ui

import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.DateRange
import androidx.compose.material.icons.filled.Info
import androidx.compose.material3.AssistChip
import androidx.compose.material3.AssistChipDefaults
import androidx.compose.material3.ElevatedCard
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.ui.Alignment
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
import androidx.compose.runtime.saveable.rememberSaveable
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
fun TodayScreen(onOpenPerson: (String) -> Unit, onNote: (String) -> Unit, onSummary: (() -> Unit)? = null, onEvents: (() -> Unit)? = null, onCareTasks: (() -> Unit)? = null,
                onMyList: (() -> Unit)? = null) {
    val ctx = LocalContext.current
    val repo = remember { Repo(ctx) }
    val scope = rememberCoroutineScope()
    var items by remember { mutableStateOf<List<JsonObject>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var reload by remember { mutableIntStateOf(0) }
    var toSort by remember { mutableIntStateOf(0) }
    LaunchedEffect(Unit) { toSort = runCatching { repo.myListDeck(1) }.getOrNull()?.firstOrNull()?.s("remaining")?.toIntOrNull() ?: 0 }
    val swipe = rememberSwipeOff()
    LaunchedEffect(reload, swipe.version) {
        runCatching { repo.today() }.onSuccess { items = it; error = null }.onFailure { error = "Couldn't load Today. Pull again when you have signal." }
    }
    val list = items
    Column {
    // One-tap shortcuts, scrollable so they never wrap.
    Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = Space.m, vertical = Space.xs),
        horizontalArrangement = Arrangement.spacedBy(Space.s)) {
        if (onMyList != null && toSort > 0) AssistChip(onClick = onMyList, label = { Text("Sort my list · $toSort") },
            leadingIcon = { Icon(Icons.Filled.CheckCircle, null, Modifier.size(AssistChipDefaults.IconSize)) })
        if (onSummary != null) AssistChip(onClick = onSummary, label = { Text("This week") },
            leadingIcon = { Icon(Icons.Filled.Info, null, Modifier.size(AssistChipDefaults.IconSize)) })
        if (onEvents != null) AssistChip(onClick = onEvents, label = { Text("Events") },
            leadingIcon = { Icon(Icons.Filled.DateRange, null, Modifier.size(AssistChipDefaults.IconSize)) })
        if (onCareTasks != null) AssistChip(onClick = onCareTasks, label = { Text("Care tasks") },
            leadingIcon = { Icon(Icons.Filled.CheckCircle, null, Modifier.size(AssistChipDefaults.IconSize)) })
    }
    SwipeOffBar(swipe)
    OrientationCards()
    MyCircleCards()
    MilestoneCards(swipe, onOpenPerson)
    LeaderCheckinCards(swipe, onOpenPerson)
    PushCards()
    SignalCards()
    MuseCheckinCard()
    when {
        error != null && list == null -> Centered { Text(error!!); TextButton(onClick = { reload++ }) { Text("Try again") } }
        list == null -> Centered { Text("Loading…") }
        list.isEmpty() -> Centered { Text("Nobody needs you today. Rest is part of the work.", style = MaterialTheme.typography.bodyLarge,
            color = MaterialTheme.colorScheme.onSurfaceVariant) }
        else -> LazyColumn(Modifier.padding(horizontal = Space.m), contentPadding = PaddingValues(bottom = 88.dp)) {
            val pinned = list.filter { it.s("section") == "pinned" }
            val today = list.filter { it.s("section") == "today" }
            if (pinned.isNotEmpty()) item(key = "h-pinned") { SectionTitle("Needs extra care") }
            itemsIndexed(pinned, key = { _, r -> "p" + r.s("person_id") }) { i, r ->
                Box(Modifier.animateItem().enterAnim(i)) {
                    // A flagged text can come from someone on another pastor's list, so no swipe: Handled ✓ clears it.
                    if (r.s("pick_status") == "flagged") TodayCard(r, pinned = true, repo, onOpenPerson, onNote) { reload++ }
                    else SwipeOff(swipe, r.s("person_id") ?: "", r.s("name") ?: "") {
                        TodayCard(r, pinned = true, repo, onOpenPerson, onNote) { reload++ } } } }
            if (today.isNotEmpty()) item(key = "h-today") { SectionTitle("This week · ${today.size} to go") }
            itemsIndexed(today, key = { _, r -> "t" + r.s("person_id") }) { i, r ->
                Box(Modifier.animateItem().enterAnim(pinned.size + i)) { SwipeOff(swipe, r.s("person_id") ?: "", r.s("name") ?: "") {
                    TodayCard(r, pinned = false, repo, onOpenPerson, onNote) { reload++ } } } }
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
    var photo by remember { mutableStateOf<String?>(null) }
    var adjusting by rememberSaveable(id) { mutableStateOf(false) }
    LaunchedEffect(id) { ctx.app.db.people().get(id)?.let { phone = it.phoneE164; doNotText = it.doNotText; photo = it.photoUrl } }
    val name = item.s("name") ?: ""
    // Whole card opens the person: one tap instead of hunting for the name.
    ElevatedCard(onClick = { onOpenPerson(id) }, modifier = Modifier.fillMaxWidth().padding(vertical = Space.xs + 2.dp)) {
        Column(Modifier.padding(Space.l)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.m)) {
                Avatar(photo, name, 40, Modifier.shared("avatar-$id"))
                Column(Modifier.weight(1f)) {
                    Text(name, style = MaterialTheme.typography.titleMedium)
                    Text(item.s("reason") ?: "", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                TextButton(onClick = { adjusting = !adjusting }) { Text(if (adjusting) "Done" else "Adjust") }
            }
            if (adjusting) AdjustPanel(id, changed)
            item.s("opener")?.let {
                Surface(color = MaterialTheme.colorScheme.surfaceContainerHighest, shape = MaterialTheme.shapes.small,
                    modifier = Modifier.fillMaxWidth().padding(top = Space.m)) {
                    Text("“$it”", style = MaterialTheme.typography.bodyMedium, modifier = Modifier.padding(Space.m))
                }
            }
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
                if (item.s("pick_status") == "flagged") TextButton(onClick = {
                    scope.launch { runCatching { repo.clearCareFlags(id) }.onSuccess { changed() }
                        .onFailure { android.widget.Toast.makeText(ctx, "That didn't save. Try again.", android.widget.Toast.LENGTH_SHORT).show() } }
                }) { Text("Handled ✓") }
                if (!pinned) {
                    // Texted or talked outside the app, which the app can't see: done for the week.
                    TextButton(onClick = { scope.launch { repo.logContact(id, "sms", "out", "manual"); changed() } }) { Text("Talked ✓") }
                    TextButton(onClick = { scope.launch { repo.setPick(id, "skipped"); changed() } }) { Text("Skip") }
                    TextButton(onClick = { scope.launch { repo.snooze(id, 7, null); repo.setPick(id, "snoozed"); changed() } }) { Text("Snooze a week") }
                }
                TextButton(onClick = { onNote(id) }) { Text("Note") }
            }
        }
    }
}
