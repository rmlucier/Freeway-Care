package church.freeway.care.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberSwipeToDismissBoxState
import androidx.compose.runtime.Composable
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
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/**
 * "I don't even know who he is" (Roy, 2026-12-23): swipe a person off from any card on Today. Shared by every card on
 * the screen, so one bar can undo or archive, and every list reloads when [version] moves.
 */
class SwipeOffState(private val repo: Repo, private val scope: CoroutineScope) {
    var version by mutableIntStateOf(0)
        private set
    var last by mutableStateOf<Pair<String, String>?>(null)   // (id, name)
        private set
    var msg by mutableStateOf<String?>(null)
        private set
    private var archived = false

    /** Off my list. The person stays in People, assigned to no one. */
    fun off(id: String, name: String) = save("Couldn't save $name. Try again.") {
        repo.sortMyList(id, "off"); last = id to name; archived = false; msg = "$name is off your list."
    }

    val canArchive get() = last != null && !archived

    fun archive() = last?.let { (id, name) -> save("Couldn't archive $name. Only the admin can.") {
        // Undo first, so a later Undo goes all the way back to how things were before the swipe.
        repo.sortMyList(id, "undo"); repo.sortMyList(id, "archive"); archived = true; msg = "$name is archived."
    } }

    fun undo() = last?.let { (id, _) -> save("Couldn't undo. Try again.") { repo.sortMyList(id, "undo"); last = null; msg = null } }

    fun close() { last = null; msg = null }

    private fun save(error: String, change: suspend () -> Unit) {
        scope.launch { runCatching { change() }.onFailure { msg = error }; version++ }
    }
}

@Composable
fun rememberSwipeOff(): SwipeOffState {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    return remember { SwipeOffState(Repo(ctx), scope) }
}

@Composable
fun SwipeOffBar(state: SwipeOffState) {
    val text = state.msg ?: return
    Surface(color = MaterialTheme.colorScheme.surfaceContainerHighest, shape = MaterialTheme.shapes.small,
        modifier = Modifier.fillMaxWidth().padding(horizontal = Space.m, vertical = Space.xs)) {
        Row(Modifier.padding(start = Space.m), verticalAlignment = Alignment.CenterVertically) {
            Text(text, style = MaterialTheme.typography.bodyMedium, modifier = Modifier.weight(1f))
            if (state.last != null) TextButton(onClick = { state.undo() }) { Text("Undo") }
            if (state.canArchive) TextButton(onClick = { state.archive() }) { Text("Archive") }
            TextButton(onClick = { state.close() }) { Text("OK") }
        }
    }
}

/** Wraps a card about a person: swipe left takes them off my list. */
@Composable
fun SwipeOff(state: SwipeOffState, id: String, name: String, card: @Composable () -> Unit) {
    // A new version redraws the card in place if the save failed or was undone.
    key(id, state.version) {
        val swipe = rememberSwipeToDismissBoxState(confirmValueChange = { v ->
            if (v == SwipeToDismissBoxValue.EndToStart) { state.off(id, name); true } else false
        })
        SwipeToDismissBox(swipe, enableDismissFromStartToEnd = false, backgroundContent = {
            Row(Modifier.fillMaxSize().padding(horizontal = Space.l), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.End) { Text("Off my list", color = MaterialTheme.colorScheme.error) }
        }) { card() }
    }
}
