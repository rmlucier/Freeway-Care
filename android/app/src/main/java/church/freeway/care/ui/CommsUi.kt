package church.freeway.care.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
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
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.unit.dp
import church.freeway.care.app
import church.freeway.care.data.Repo
import church.freeway.care.data.s
import io.github.jan.supabase.postgrest.from
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.time.DayOfWeek
import java.time.LocalDate
import java.time.temporal.TemporalAdjusters

/** This week's comms plan (§10c): the one big message, the stage line, the Thursday email. Roy approves and sends from PCO. */
@Composable
fun CommsWeekCard() {
    val ctx = LocalContext.current
    val sb = ctx.app.supabase
    val clip = LocalClipboardManager.current
    val scope = rememberCoroutineScope()
    val monday = remember { LocalDate.now().with(TemporalAdjusters.previousOrSame(DayOfWeek.MONDAY)) }
    var reload by remember { mutableIntStateOf(0) }
    var week by remember { mutableStateOf<JsonObject?>(null) }
    var big by remember { mutableStateOf<String?>(null) }
    var admin by remember { mutableStateOf(false) }
    var showEmail by remember { mutableStateOf(false) }
    LaunchedEffect(reload) {
        admin = runCatching { Repo(ctx).myRole() == "admin" }.getOrDefault(false)
        week = runCatching { sb.from("comms_weeks").select { filter { eq("week_of", monday.toString()) } }.decodeList<JsonObject>().firstOrNull() }.getOrNull()
        big = runCatching { sb.from("comms_months").select { filter { eq("month", monday.plusDays(6).withDayOfMonth(1).toString()) } }
            .decodeList<JsonObject>().firstOrNull()?.s("big_message") }.getOrNull()
    }
    val w = week
    if (w == null && big == null) return
    Card(Modifier.fillMaxWidth().padding(bottom = 12.dp)) {
        Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text("This week's one thing", style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary)
            big?.let { Text("Big message: $it", style = MaterialTheme.typography.bodyLarge) }
            w?.s("big_message_angle")?.let { Text("Angle: $it") }
            w?.s("stage_line")?.let { Text("Stage: “$it”") }
            w?.s("email_subject")?.let { subj ->
                Text("Email (${w.s("email_status")}): $subj")
                Row {
                    TextButton(onClick = { showEmail = !showEmail }) { Text(if (showEmail) "Hide email" else "Read email") }
                    TextButton(onClick = { clip.setText(AnnotatedString("$subj\n\n" + (w.s("email_body_md") ?: ""))) }) { Text("Copy for PCO") }
                }
                if (showEmail) Text(w.s("email_body_md") ?: "", style = MaterialTheme.typography.bodyMedium)
                if (admin && w.s("email_status") != "sent") Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (w.s("email_status") == "draft") OutlinedButton(onClick = { scope.launch { setStatus(sb, monday, "approved"); reload++ } }) { Text("Approve") }
                    OutlinedButton(onClick = { scope.launch { setStatus(sb, monday, "sent"); reload++ } }) { Text("Scheduled in PCO") }
                }
            }
            w?.s("broadcast_text")?.let { Text("Church text: $it", style = MaterialTheme.typography.bodySmall) }
        }
    }
}

private suspend fun setStatus(sb: io.github.jan.supabase.SupabaseClient, monday: LocalDate, status: String) = runCatching {
    sb.from("comms_weeks").update(buildJsonObject { put("email_status", status) }) { filter { eq("week_of", monday.toString()) } }
}
