package church.freeway.care.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Card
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
import androidx.compose.ui.unit.dp
import church.freeway.care.app
import church.freeway.care.data.MusePrompt
import church.freeway.care.data.SyncStateEntity
import church.freeway.care.data.b
import church.freeway.care.data.s
import io.github.jan.supabase.postgrest.postgrest
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray

private const val CADENCE = "muse_checkin"
private const val SNOOZED = "muse_checkin_snoozed"

private data class MuseRow(val id: String, val name: String, val sent: Boolean)

private suspend fun museRows(ctx: Context): List<MuseRow> =
    ctx.app.supabase.postgrest.rpc("muse_people").decodeList<JsonObject>()
        .mapNotNull { r -> r.s("person_id")?.let { MuseRow(it, r.s("name") ?: "", r.b("already_sent")) } }

/** Copies the prompt and records which people went to Muse (audited). */
private suspend fun copyForMuse(ctx: Context, kind: String, rows: List<MuseRow>) {
    val text = if (kind == "full") MusePrompt.full(rows.map { it.name }) else MusePrompt.add(rows.map { it.name })
    val cm = ctx.getSystemService(ClipboardManager::class.java)
    val clip = ClipData.newPlainText("Muse list", text)
    clip.description.extras = android.os.PersistableBundle().apply { putBoolean("android.content.extra.IS_SENSITIVE", true) }
    cm.setPrimaryClip(clip)
    ctx.app.supabase.postgrest.rpc("muse_list_copied", buildJsonObject {
        put("p_kind", kind); putJsonArray("p_ids") { rows.forEach { add(kotlinx.serialization.json.JsonPrimitive(it.id)) } }
    })
}

/** Setup → Admin: the Muse people list, and how often Today reminds you to send Muse the new names. */
@Composable
fun MusePeopleList() {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var rows by remember { mutableStateOf<List<MuseRow>?>(null) }
    var cadence by remember { mutableStateOf("off") }
    var msg by remember { mutableStateOf<String?>(null) }
    var reload by remember { mutableIntStateOf(0) }
    LaunchedEffect(reload) {
        rows = runCatching { museRows(ctx) }.getOrNull()
        cadence = ctx.app.db.syncState().get(CADENCE) ?: "off"
    }
    val list = rows ?: return
    val fresh = list.filter { !it.sent }
    Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
        Text("Muse people list", style = MaterialTheme.typography.titleSmall)
        Text("Tells Muse who's in the church so it only watches those friends. Adults only, names only. " +
            "Muse is Meta: names you paste there can be used to improve Meta AI.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Row {
            TextButton(onClick = { scope.launch {
                msg = runCatching { copyForMuse(ctx, "full", list); "Copied ${list.size} names. Paste it into a Muse chat." }
                    .getOrElse { "Couldn't copy (admin only)." }; reload++ } }) { Text("Copy all (${list.size})") }
            if (fresh.isNotEmpty() && fresh.size < list.size) TextButton(onClick = { scope.launch {
                msg = runCatching { copyForMuse(ctx, "new", fresh); "Copied ${fresh.size} new names." }
                    .getOrElse { "Couldn't copy (admin only)." }; reload++ } }) { Text("Copy new (${fresh.size})") }
        }
        Text("Remind me on Today to send new people", style = MaterialTheme.typography.bodySmall)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            listOf("off" to "Off", "weekly" to "Weekly", "monthly" to "Monthly").forEach { (k, l) ->
                FilterChip(selected = cadence == k, onClick = { cadence = k
                    scope.launch { ctx.app.db.syncState().put(SyncStateEntity(CADENCE, k)) } }, label = { Text(l) })
            }
        }
        msg?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
    }
}

/** Today: weekly/monthly check-in when people joined the list since Muse last heard. Admin only (RPC refuses others). */
@Composable
fun MuseCheckinCard() {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var fresh by remember { mutableStateOf<List<MuseRow>>(emptyList()) }
    var show by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        val choice = ctx.app.db.syncState().get(CADENCE)
        if (MusePrompt.cadenceDays(choice) == null) return@LaunchedEffect
        val all = runCatching { museRows(ctx) }.getOrNull() ?: return@LaunchedEffect
        fresh = all.filter { !it.sent }
        val last = runCatching {
            val raw = ctx.app.supabase.postgrest.rpc("muse_list_last_copied").data.trim().trim('"')
            if (raw == "null" || raw.isEmpty()) null else java.time.OffsetDateTime.parse(raw).toInstant().toEpochMilli()
        }.getOrNull()
        val snoozed = ctx.app.db.syncState().get(SNOOZED)?.toLongOrNull()
        show = MusePrompt.due(choice, fresh.size, listOfNotNull(last, snoozed).maxOrNull(), System.currentTimeMillis())
    }
    if (!show) return
    Card(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp)) {
        Column(Modifier.padding(12.dp)) {
            Text("Muse check-in: ${fresh.size} new " + (if (fresh.size == 1) "person" else "people") + " since Muse last heard",
                style = MaterialTheme.typography.bodyMedium)
            Row {
                TextButton(onClick = { scope.launch { runCatching { copyForMuse(ctx, "new", fresh) }; show = false } }) { Text("Copy for Muse") }
                TextButton(onClick = { scope.launch {
                    ctx.app.db.syncState().put(SyncStateEntity(SNOOZED, System.currentTimeMillis().toString())); show = false } }) { Text("Later") }
            }
        }
    }
}
