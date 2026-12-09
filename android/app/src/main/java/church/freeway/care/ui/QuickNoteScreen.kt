package church.freeway.care.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Button
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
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
import church.freeway.care.data.PersonEntity
import church.freeway.care.data.Repo
import kotlinx.coroutines.launch

/** Quick note (§9.2): pick a person → one box → Save. Works offline. Claude files it later ("file today's notes"). */
@Composable
fun QuickNoteScreen(personId: String?, source: String, onDone: () -> Unit) {
    val ctx = LocalContext.current
    val repo = remember { Repo(ctx) }
    val scope = rememberCoroutineScope()
    var who by remember { mutableStateOf<PersonEntity?>(null) }
    var q by rememberSaveable { mutableStateOf("") }
    var matches by remember { mutableStateOf<List<PersonEntity>>(emptyList()) }
    var body by rememberSaveable { mutableStateOf("") }
    LaunchedEffect(personId) { if (personId != null) who = ctx.app.db.people().get(personId) }
    LaunchedEffect(q) { matches = if (q.length >= 2) ctx.app.db.people().search(q) else emptyList() }
    Column(Modifier.padding(16.dp)) {
        val w = who
        if (w == null) {
            OutlinedTextField(q, { q = it }, label = { Text("Who?") }, singleLine = true, modifier = Modifier.fillMaxWidth())
            LazyColumn(Modifier.heightIn(max = 240.dp)) {
                items(matches, key = { it.id }) { p -> ListItem(headlineContent = { Text(p.displayName) }, modifier = Modifier.clickable { who = p }) }
            }
        } else {
            Text(w.displayName, style = MaterialTheme.typography.titleMedium, modifier = Modifier.clickable { if (personId == null) who = null })
        }
        OutlinedTextField(body, { body = it }, label = { Text("What happened?") },
            modifier = Modifier.fillMaxWidth().padding(top = 12.dp).heightIn(min = 160.dp))
        Button(enabled = who != null && body.isNotBlank(), modifier = Modifier.padding(top = 12.dp), onClick = {
            val id = who!!.id
            scope.launch { repo.addNote(id, body, source); onDone() }
        }) { Text("Save") }
    }
}
