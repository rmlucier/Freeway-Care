package church.freeway.care.ui

import androidx.compose.foundation.layout.Column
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
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import church.freeway.care.app
import church.freeway.care.data.s
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** Live pushes on Today (§10b): your people by status, names only, no percentages. */
@Composable
fun PushCards() {
    val ctx = LocalContext.current
    val sb = ctx.app.supabase
    var pushes by remember { mutableStateOf<List<JsonObject>>(emptyList()) }
    LaunchedEffect(Unit) {
        pushes = runCatching {
            sb.from("pushes").select { filter { isIn("status", listOf("live", "closing")) } }.decodeList<JsonObject>().mapNotNull { p ->
                sb.postgrest.rpc("push_status", buildJsonObject { put("p_push", p.s("id")) }).decodeAs<JsonElement>() as? JsonObject
            }
        }.getOrDefault(emptyList())
    }
    if (pushes.isEmpty()) return
    Column(Modifier.padding(horizontal = 12.dp)) {
        pushes.forEach { st ->
            var open by remember { mutableStateOf(false) }
            val mine = (st["mine"] as? JsonArray)?.mapNotNull { it as? JsonObject } ?: emptyList()
            val waiting = mine.filter { it.s("status") in listOf("not_asked", "asked") }
            Card(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
                Column(Modifier.padding(12.dp)) {
                    Text(st.s("push") ?: "", style = MaterialTheme.typography.titleSmall)
                    Text(st.s("ask") ?: "", style = MaterialTheme.typography.bodySmall)
                    Text(if (waiting.isEmpty()) "Everyone you asked has answered." else "${waiting.size} of your people haven't answered yet.")
                    if (mine.isNotEmpty()) TextButton(onClick = { open = !open }) { Text(if (open) "Hide" else "Who") }
                    if (open) mine.forEach { m -> Text("${m.s("name")} · ${m.s("status")?.replace('_', ' ')}", style = MaterialTheme.typography.bodySmall) }
                }
            }
        }
    }
}
