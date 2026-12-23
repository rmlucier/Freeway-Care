package church.freeway.care.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Card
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
import church.freeway.care.data.Repo
import church.freeway.care.data.s
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonPrimitive

private val SORTED = mapOf("on" to "on your list", "off" to "off your list", "archive" to "archived", "kid" to "under 16", "woman" to "a woman, off your list")

/** Everyone who could be on my list (Roy, 2026-12-23: "put all the guys on my list, and I'll swipe through them"). */
@Composable
fun MyListScreen() {
    val ctx = LocalContext.current
    val repo = remember { Repo(ctx) }
    val scope = rememberCoroutineScope()
    var reload by remember { mutableIntStateOf(0) }
    var deck by remember { mutableStateOf<List<JsonObject>?>(null) }
    var left by remember { mutableIntStateOf(0) }
    var mine by remember { mutableStateOf<String?>(null) }
    var last by remember { mutableStateOf<String?>(null) }
    var msg by remember { mutableStateOf<String?>(null) }
    var failed by remember { mutableIntStateOf(0) }   // a failed save redraws the card a swipe had slid away
    LaunchedEffect(reload) {
        runCatching { repo.myListDeck(30) }
            .onSuccess { rows ->
                deck = rows
                left = rows.firstOrNull()?.s("remaining")?.toIntOrNull() ?: 0
                rows.firstOrNull()?.s("my_count")?.let { mine = it }
            }
            .onFailure { msg = "Couldn't load. Check your signal."; if (deck == null) deck = emptyList() }
    }
    fun decide(id: String, name: String, choice: String) = scope.launch {
        runCatching { repo.sortMyList(id, choice) }
            .onSuccess {
                last = id; msg = "$name: ${SORTED[choice]}"
                val rest = deck.orEmpty().filterNot { it.s("id") == id }
                deck = rest; left -= 1
                if (rest.size < 8 && left > rest.size) reload++
            }
            .onFailure { last = null; msg = "Couldn't save $name. Try again."; failed++ }
    }
    val rows = deck ?: return Centered { Text(msg ?: "Loading…") }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(Space.m)) {
        Text("$left left" + (mine?.let { " · $it on your list when you opened this" } ?: ""), style = MaterialTheme.typography.titleSmall)
        Text("Swipe right = my list · left = not mine. Your current list comes first.", style = MaterialTheme.typography.bodySmall)
        msg?.let { m ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(m, style = MaterialTheme.typography.bodyMedium, modifier = Modifier.weight(1f))
                last?.let { id ->
                    TextButton(onClick = { scope.launch {
                        runCatching { repo.sortMyList(id, "undo") }.onSuccess { last = null; msg = "Undone."; reload++ }
                            .onFailure { msg = "Couldn't undo. Try again." }
                    } }) { Text("Undo") }
                }
            }
        }
        if (rows.isEmpty() && left == 0 && msg?.startsWith("Couldn't") != true) Text("All sorted.", modifier = Modifier.padding(Space.l))
        rows.take(8).forEach { r ->
            val id = r.s("id") ?: return@forEach
            key(id, failed) { DeckCard(r) { choice -> decide(id, r.s("name") ?: "", choice) } }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DeckCard(r: JsonObject, decide: (String) -> Unit) {
    val name = r.s("name") ?: ""
    val state = rememberSwipeToDismissBoxState(confirmValueChange = { v ->
        when (v) {
            SwipeToDismissBoxValue.StartToEnd -> { decide("on"); true }
            SwipeToDismissBoxValue.EndToStart -> { decide("off"); true }
            else -> false
        }
    })
    SwipeToDismissBox(state, modifier = Modifier.padding(vertical = Space.xs), backgroundContent = {
        val on = state.dismissDirection == SwipeToDismissBoxValue.StartToEnd
        Row(Modifier.fillMaxSize().padding(horizontal = Space.l), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = if (on) Arrangement.Start else Arrangement.End) {
            Text(if (on) "My list" else "Not mine", color = if (on) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.error)
        }
    }) {
        Card(Modifier.fillMaxWidth()) {
            Row(Modifier.padding(Space.m), horizontalArrangement = Arrangement.spacedBy(Space.m)) {
                Avatar(r.s("photo_url"), name, 48)
                Column(Modifier.weight(1f)) {
                    Text(name, style = MaterialTheme.typography.titleMedium)
                    if (r.s("on_my_list") == "true") Text("On your list now", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.primary)
                    r.s("household")?.let { Text("Family: $it", style = MaterialTheme.typography.bodySmall) }
                    val reasons = (r["reasons"] as? JsonArray)?.joinToString(" · ") { it.jsonPrimitive.content } ?: ""
                    if (reasons.isNotBlank()) Text(reasons, style = MaterialTheme.typography.bodySmall)
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                        OutlinedButton(onClick = { decide("on") }) { Text("My list") }
                        OutlinedButton(onClick = { decide("off") }) { Text("Not mine") }
                        TextButton(onClick = { decide("kid") }) { Text("Under 16") }
                        TextButton(onClick = { decide("woman") }) { Text("Woman") }
                        TextButton(onClick = { decide("archive") }) { Text("Archive") }
                    }
                }
            }
        }
    }
}

/** On the profile and the Today card: take someone off my list, or put them on it. */
@Composable
fun MyListButton(id: String, assignedPastor: String?, onChanged: () -> Unit) {
    val ctx = LocalContext.current
    val repo = remember { Repo(ctx) }
    val scope = rememberCoroutineScope()
    var error by remember(id) { mutableStateOf<String?>(null) }
    val on = assignedPastor != null && assignedPastor == repo.myId
    TextButton(onClick = { scope.launch {
        runCatching { repo.sortMyList(id, if (on) "off" else "on") }.onSuccess { error = null; onChanged() }
            .onFailure { error = "Couldn't save. They may be on another pastor's list or archived." }
    } }) { Text(if (on) "Take off my list" else "Put on my list") }
    error?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall) }
}
