package church.freeway.care.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.ui.graphics.asImageBitmap
import io.github.jan.supabase.auth.auth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Card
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
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.unit.dp
import church.freeway.care.app
import church.freeway.care.data.s
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Columns
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** Muse signals waiting for the admin (RLS: admin only). Confirm the suggested person, or dismiss. */
@Composable
fun SignalCards() {
    val ctx = LocalContext.current
    val sb = ctx.app.supabase
    val uri = LocalUriHandler.current
    val scope = rememberCoroutineScope()
    var reload by remember { mutableIntStateOf(0) }
    var rows by remember { mutableStateOf<List<JsonObject>>(emptyList()) }
    LaunchedEffect(reload) {
        rows = runCatching { sb.from("pending_signals").select(Columns.raw("id,name,event_type,event_date,source_url,suggested_person_id,photo_path")) {
            filter { eq("status", "pending") } }.decodeList<JsonObject>() }.getOrDefault(emptyList())
    }
    if (rows.isEmpty()) return
    Column(Modifier.padding(horizontal = 12.dp)) {
        Text("Noticed online (confirm who)", style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary)
        rows.forEach { r ->
            Card(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
                Column(Modifier.padding(12.dp)) {
                    Text("${r.s("name")}: ${r.s("event_type")?.replace('_', ' ')}" + (r.s("event_date")?.let { " · ${shortDate(it)}" } ?: ""))
                    r.s("photo_path")?.let { SignalPhoto(it) }
                    Row {
                        r.s("source_url")?.let { u -> TextButton(onClick = { uri.openUri(u) }) { Text("See post") } }
                        if (r.s("suggested_person_id") != null) TextButton(onClick = { scope.launch {
                            runCatching { sb.postgrest.rpc("confirm_signal", buildJsonObject { put("p_signal", r.s("id")) }) }; reload++ } }) { Text("That's them") }
                        TextButton(onClick = { scope.launch {
                            runCatching { sb.postgrest.rpc("dismiss_signal", buildJsonObject { put("p_signal", r.s("id")) }) }; reload++ } }) { Text("Dismiss") }
                    }
                    if (r.s("suggested_person_id") == null) Text("No sure match. Ask Claude to confirm it with the right person.", style = MaterialTheme.typography.bodySmall)
                }
            }
        }
    }
}

/** A Muse photo from the private signal-photos bucket (pastoral staff only, by storage policy). */
@Composable
fun SignalPhoto(path: String) {
    val ctx = LocalContext.current
    var bmp by remember(path) { mutableStateOf<android.graphics.Bitmap?>(null) }
    LaunchedEffect(path) {
        bmp = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
            runCatching {
                val token = ctx.app.supabase.auth.currentSessionOrNull()?.accessToken ?: return@runCatching null
                val c = java.net.URL(church.freeway.care.BuildConfig.SUPABASE_URL.trimEnd('/') + "/storage/v1/object/authenticated/signal-photos/" + path)
                    .openConnection() as java.net.HttpURLConnection
                c.setRequestProperty("Authorization", "Bearer $token")
                c.setRequestProperty("apikey", church.freeway.care.BuildConfig.SUPABASE_ANON_KEY)
                c.inputStream.use { android.graphics.BitmapFactory.decodeStream(it) }
            }.getOrNull()
        }
    }
    bmp?.let { androidx.compose.foundation.Image(it.asImageBitmap(), contentDescription = "Photo from the post",
        modifier = Modifier.fillMaxWidth().heightIn(max = 240.dp).padding(vertical = 6.dp),
        contentScale = androidx.compose.ui.layout.ContentScale.Fit) }
}

/** Admin: make Muse's connector link. Shown once, copied to the clipboard as sensitive; only its hash is stored. */
@Composable
fun ConnectMuse() {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var msg by remember { mutableStateOf<String?>(null) }
    TextButton(onClick = { scope.launch {
        msg = runCatching {
            val tok = ctx.app.supabase.postgrest.rpc("issue_muse_token", buildJsonObject { put("p_label", "Muse") }).decodeAs<String>()
            val url = church.freeway.care.BuildConfig.SUPABASE_URL.trimEnd('/') + "/functions/v1/mcp/" + tok
            val cm = ctx.getSystemService(android.content.ClipboardManager::class.java)
            val clip = android.content.ClipData.newPlainText("Muse link", url)
            clip.description.extras = android.os.PersistableBundle().apply { putBoolean("android.content.extra.IS_SENSITIVE", true) }
            cm.setPrimaryClip(clip)
            "Copied. In Muse: Settings → Connectors → Add custom connector → paste. Making another link later adds a new one; old links keep working until revoked."
        }.getOrElse { "Couldn't make the link (admin only)." }
    } }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Connect Muse (copies a link)") }
    msg?.let { Text(it, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(horizontal = 16.dp)) }
}
