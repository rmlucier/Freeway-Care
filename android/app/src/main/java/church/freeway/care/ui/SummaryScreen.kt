package church.freeway.care.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import church.freeway.care.app
import church.freeway.care.data.s
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.query.Order
import kotlinx.serialization.json.JsonObject

/** Wednesday summary (§12): the latest one Claude wrote for me, and the church-wide one. */
@Composable
fun SummaryScreen() {
    val ctx = LocalContext.current
    var rows by remember { mutableStateOf<List<JsonObject>?>(null) }
    LaunchedEffect(Unit) {
        rows = runCatching {
            ctx.app.supabase.from("weekly_summaries").select { order("week_of", Order.DESCENDING); limit(4) }.decodeList<JsonObject>()
        }.getOrDefault(emptyList())
    }
    Column(Modifier.verticalScroll(rememberScrollState()).padding(16.dp)) {
        CommsWeekCard()
        val r = rows
        val latestWeek = r?.firstOrNull()?.s("week_of")
        when {
            r == null -> Text("Loading…")
            latestWeek == null -> Text("No summary yet. Claude writes one Wednesday morning.", Modifier.padding(vertical = 12.dp))
            else -> r.filter { it.s("week_of") == latestWeek }.sortedBy { it.s("pastor_id") == null }.forEach { s ->
                Text(if (s.s("pastor_id") == null) "Church" else "You", style = MaterialTheme.typography.labelLarge,
                    color = MaterialTheme.colorScheme.primary)
                Markdownish(s.s("body_md") ?: "")
                HorizontalDivider(Modifier.padding(vertical = 12.dp))
            }
        }
        BoardSnapshotCard()
    }
}

/** Headings, bullets, and paragraphs. Enough for a summary; no library needed. */
@Composable
private fun Markdownish(md: String) {
    md.lines().forEach { line ->
        val t = line.trimEnd()
        when {
            t.isBlank() -> Text("")
            t.startsWith("#") -> Text(t.trimStart('#', ' ').replace("**", ""), style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(top = 8.dp))
            t.trimStart().startsWith("- ") || t.trimStart().startsWith("* ") ->
                Text("•  " + t.trimStart().drop(2).replace("**", ""), modifier = Modifier.padding(start = 8.dp))
            else -> Text(t.replace("**", ""))
        }
    }
}
