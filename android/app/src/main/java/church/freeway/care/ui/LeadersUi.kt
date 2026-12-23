package church.freeway.care.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Card
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import church.freeway.care.app
import church.freeway.care.capture.Capture
import church.freeway.care.data.s
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Order
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/** Leader check-ins on Today (§10d.7): up to 2 leaders due, the question is about them. Signals are private to pastors. */
@Composable
fun LeaderCheckinCards(swipe: SwipeOffState, onOpenPerson: (String) -> Unit) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var list by remember { mutableStateOf<List<JsonObject>>(emptyList()) }
    LaunchedEffect(swipe.version) { list = runCatching { ctx.app.supabase.postgrest.rpc("leader_checkins").decodeList<JsonObject>() }.getOrDefault(emptyList()) }
    if (list.isEmpty()) return
    Column(Modifier.padding(horizontal = 12.dp)) {
        Text("Check on a leader", style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary)
        list.forEach { l ->
            val id = l.s("person_id") ?: return@forEach
            val signals = (l["signals"] as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.content } ?: emptyList()
            val roles = (l["roles"] as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.content } ?: emptyList()
            SwipeOff(swipe, id, l.s("name") ?: "") { Card(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
                Column(Modifier.padding(12.dp)) {
                    Text(l.s("name") ?: "", style = MaterialTheme.typography.titleSmall)
                    Text(roles.joinToString(" · "), style = MaterialTheme.typography.bodySmall)
                    if (signals.isNotEmpty()) Text("Might be carrying a lot: " + signals.joinToString("; "),
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
                    l.s("opener")?.let { Text("“$it”", color = MaterialTheme.colorScheme.primary, modifier = Modifier.padding(top = 4.dp)) }
                    Row {
                        l.s("phone")?.let { ph -> TextButton(onClick = {
                            ctx.openText(ph, l.s("opener"))
                            scope.launch { Capture.log(ctx, id, "sms", "out", "tap_to_text"); Capture.syncSoon(ctx) }
                        }) { Text("Text") } }
                        TextButton(onClick = { onOpenPerson(id) }) { Text("Open") }
                    }
                }
            } }
        }
    }
}

/** Latest board snapshot (admin only by RLS): counts, no names. Claude writes the one-page doc from it. */
@Composable
fun BoardSnapshotCard() {
    val ctx = LocalContext.current
    var row by remember { mutableStateOf<JsonObject?>(null) }
    LaunchedEffect(Unit) {
        row = runCatching { ctx.app.supabase.from("board_snapshots").select { order("month", Order.DESCENDING); limit(1) }
            .decodeList<JsonObject>().firstOrNull() }.getOrNull()
    }
    val d = row?.get("data") as? JsonObject ?: return
    val labels = listOf("people_in_care" to "People in care", "in_a_group_or_team" to "In a group or team",
        "people_with_a_paul" to "People with a Paul", "active_mentorships" to "Active mentorships",
        "mentoring_generations" to "Mentoring generations", "real_conversations" to "Real conversations",
        "care_tasks_completed" to "Care tasks completed", "meal_trains" to "Meal trains", "prayers_answered" to "Prayers answered",
        "testimonies_shared_with_permission" to "Testimonies shared", "new_guests" to "New guests",
        "of_those_still_connected" to "Guests still connected at 6 weeks", "out_of_reach" to "Out of reach",
        "out_of_reach_change" to "Change since last month")
    Card(Modifier.fillMaxWidth().padding(vertical = 12.dp)) {
        Column(Modifier.padding(12.dp)) {
            Text("Board snapshot · ${d.s("month") ?: ""}", style = MaterialTheme.typography.titleSmall)
            labels.forEach { (k, label) -> d.s(k)?.let { Text("$label: $it", style = MaterialTheme.typography.bodyMedium) } }
        }
    }
}
