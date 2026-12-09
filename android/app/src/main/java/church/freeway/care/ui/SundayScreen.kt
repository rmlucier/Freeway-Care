package church.freeway.care.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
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
import church.freeway.care.data.Repo
import kotlinx.coroutines.launch
import java.time.DayOfWeek
import java.time.LocalDate
import java.time.temporal.TemporalAdjusters

/** "Who was here?" Staff and pastors tick adults present on Sunday. Kids come from PCO check-ins. */
@Composable
fun SundayScreen(isStaff: Boolean, onCheckin: (() -> Unit)? = null) {
    val ctx = LocalContext.current
    val repo = remember { Repo(ctx) }
    val scope = rememberCoroutineScope()
    val sunday = remember { LocalDate.now().with(TemporalAdjusters.previousOrSame(DayOfWeek.SUNDAY)) }
    val people by ctx.app.db.people().observeAll().collectAsState(initial = emptyList())
    var already by remember { mutableStateOf<Set<String>>(emptySet()) }
    var picked by remember { mutableStateOf<Set<String>>(emptySet()) }
    var q by rememberSaveable { mutableStateOf("") }
    var msg by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) { already = runCatching { repo.attendedOn(sunday) }.getOrDefault(emptySet()) }
    val shown = people.filter { q.isBlank() || it.displayName.contains(q.trim(), ignoreCase = true) }
    Column {
        if (!isStaff && onCheckin != null) androidx.compose.material3.OutlinedButton(onClick = onCheckin,
            modifier = Modifier.padding(start = 16.dp, top = 8.dp)) { Text("Who did you talk with today?") }
        Text("Who was here on $sunday?", style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(16.dp))
        OutlinedTextField(q, { q = it }, label = { Text("Search") }, singleLine = true,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp))
        Button(enabled = picked.isNotEmpty(), modifier = Modifier.padding(12.dp), onClick = {
            val ids = picked.toList()
            scope.launch {
                runCatching { repo.markAttended(ids, sunday, isStaff) }
                    .onSuccess { already = already + ids; picked = emptySet(); msg = "Saved ${ids.size}." }
                    .onFailure { msg = "Couldn't save. Check signal and try again." }
            }
        }) { Text("Save ${picked.size}") }
        msg?.let { Text(it, modifier = Modifier.padding(horizontal = 16.dp)) }
        LazyColumn {
            items(shown, key = { it.id }) { p ->
                val here = p.id in already
                val checked = here || p.id in picked
                ListItem(headlineContent = { Text(p.displayName) },
                    leadingContent = { Checkbox(checked = checked, enabled = !here, onCheckedChange = null) },
                    modifier = Modifier.clickable(enabled = !here) { picked = if (p.id in picked) picked - p.id else picked + p.id })
            }
        }
    }
}
