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
 * (or just "under 16"), and the same sliders as the profile.
 */
@Composable
fun AdjustPanel(personId: String, onChanged: () -> Unit) {
    val ctx = LocalContext.current
    var person by remember(personId) { mutableStateOf<JsonObject?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var reload by remember { mutableIntStateOf(0) }
    LaunchedEffect(personId, reload) {
        runCatching { Repo(ctx).person(personId) }.onSuccess { person = it }.onFailure { error = "Couldn't load. Check your signal." }
    }
    Column(Modifier.fillMaxWidth().padding(top = Space.s)) {
        error?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall) }
        val p = person ?: return@Column
        KidControl(personId, p) { reload++; onChanged() }
        MyListButton(personId, p.s("assigned_pastor")) { reload++; onChanged() }
        ProfileSliders(personId, p.s("attend_pattern"), p.s("path_stage"))
    }
}

/**
 * Mark someone as a kid when there's no real birthday on file (Roy, 2026-12-23: "I have no idea his age").
 * One tap is enough; a rough age is optional. Shows nothing for people with a real birthday.
 */
@Composable
fun KidControl(personId: String, p: JsonObject, onChanged: () -> Unit) {
    val guess = ProfileEdit.roughAge(p.s("birthdate"), p.s("estimated_birthdate"))
    if (p.s("birthdate") != null && guess == null) return
    val unknown = guess != null && p.s("kid_age_unknown") == "true"
    val ctx = LocalContext.current
    val edit = remember { ProfileEdit(ctx) }
    val scope = rememberCoroutineScope()
    var error by remember(personId) { mutableStateOf<String?>(null) }
    var agesOpen by remember(personId) { mutableStateOf(false) }
    val save: (suspend () -> Unit) -> Unit = { change ->
        scope.launch {
            runCatching { change() }.onSuccess { error = null; agesOpen = false; onChanged() }
                .onFailure { error = "Couldn't save. Check your signal and try again." }
        }
    }
    Column(Modifier.fillMaxWidth()) {
        Row(verticalAlignment = androidx.compose.ui.Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
            if (guess == null) OutlinedButton(onClick = { save { edit.setUnder16(personId) } }) { Text("Under 16: off my list") }
            else {
                Text(if (unknown) "Under 16" else "About $guess", style = MaterialTheme.typography.labelLarge, modifier = Modifier.weight(1f))
                TextButton(onClick = { save { edit.setRoughAge(personId, null) } }) { Text("Undo") }
            }
            TextButton(onClick = { agesOpen = !agesOpen }) { Text("Set rough age") }
        }
        if (agesOpen) Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(Space.s)) {
            (0..17).forEach { age ->
                FilterChip(selected = guess == age && !unknown, onClick = { save { edit.setRoughAge(personId, age) } },
                    label = { Text(if (age == 0) "Baby" else "$age") })
            }
        }
        error?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall) }
    }
}
