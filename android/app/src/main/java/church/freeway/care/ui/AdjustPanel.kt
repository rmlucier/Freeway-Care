package church.freeway.care.ui

import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.FilterChip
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
import church.freeway.care.data.ProfileEdit
import church.freeway.care.data.Repo
import church.freeway.care.data.s
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject

/**
 * Fix someone on the Today card, without opening the profile (Roy, 2026-12-22): a rough age when there's no birthday
 * ("he's like 4": under-16s leave the list), and the same sliders as the profile.
 */
@Composable
fun AdjustPanel(personId: String, onChanged: () -> Unit) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val edit = remember { ProfileEdit(ctx) }
    var person by remember(personId) { mutableStateOf<JsonObject?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var reload by remember { mutableIntStateOf(0) }
    LaunchedEffect(personId, reload) {
        runCatching { Repo(ctx).person(personId) }.onSuccess { person = it }.onFailure { error = "Couldn't load. Check your signal." }
    }
    Column(Modifier.fillMaxWidth().padding(top = Space.s)) {
        error?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall) }
        val p = person ?: return@Column
        val guess = ProfileEdit.roughAge(p.s("birthdate"), p.s("estimated_birthdate"))
        if (p.s("birthdate") == null || guess != null) {
            val save: (Int?) -> Unit = { age ->
                scope.launch {
                    runCatching { edit.setRoughAge(personId, age) }
                        .onSuccess { error = null; reload++; onChanged() }
                        .onFailure { error = "Couldn't save the age. Check your signal and try again." }
                }
            }
            Row(Modifier.fillMaxWidth(), verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                Text("A kid? Tap about how old", style = MaterialTheme.typography.labelLarge, modifier = Modifier.weight(1f))
                if (guess != null) TextButton(onClick = { save(null) }) { Text("Clear") }
            }
            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                (0..17).forEach { age ->
                    FilterChip(selected = guess == age, onClick = { save(age) }, label = { Text(if (age == 0) "Baby" else "$age") })
                }
            }
            Text("Under 16 comes off this list.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        ProfileSliders(personId, p.s("attend_pattern"), p.s("path_stage"))
    }
}
