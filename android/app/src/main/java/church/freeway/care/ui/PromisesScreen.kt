package church.freeway.care.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.layout.Row
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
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
import church.freeway.care.data.CareLogic
import church.freeway.care.data.Repo
import church.freeway.care.data.s
import kotlinx.coroutines.launch
import java.time.LocalDate

/** Promises (§9 screen 6): my open promises by due date. One tap to mark done. */
@Composable
fun PromisesScreen(onOpenPerson: (String) -> Unit) {
    val ctx = LocalContext.current
    val repo = remember { Repo(ctx) }
    val scope = rememberCoroutineScope()
    var reload by remember { mutableIntStateOf(0) }
    var list by remember { mutableStateOf<List<Repo.Promise>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(reload) {
        runCatching { repo.myOpenPromises() }.onSuccess { list = it; error = null }.onFailure { error = "Couldn't load. Check your connection." }
    }
    error?.let { return Centered { Text(it, color = MaterialTheme.colorScheme.error) } }
    val l = list ?: return Centered { Text("Loading…") }
    if (l.isEmpty()) return Centered { Text("No open promises. Anything you say you'll do (\"I'll send him…\") lands here.") }
    val today = LocalDate.now()
    LazyColumn {
        items(l, key = { it.row.s("id") ?: "" }) { p ->
            val r = p.row
            val due = CareLogic.dueLabel(r.s("due_on"), today)
            ListItem(
                modifier = Modifier.clickable { r.s("person_id")?.let(onOpenPerson) },
                overlineContent = { Text(p.personName) },
                headlineContent = { Text(r.s("promise") ?: "") },
                supportingContent = {
                    Text(listOfNotNull(r.s("due_on")?.let { "Due $it" } ?: "No date", due.ifBlank { null }).joinToString(" · "),
                        color = if (due.isNotBlank()) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant)
                },
                trailingContent = {
                    Row {
                        TextButton(onClick = { scope.launch { runCatching { repo.dropPromise(r.s("id")!!) }; reload++ } }) { Text("Drop") }
                        TextButton(onClick = { scope.launch { runCatching { repo.markDone(r.s("id")!!) }; reload++ } }) { Text("Done") }
                    }
                },
            )
            HorizontalDivider()
        }
    }
}
