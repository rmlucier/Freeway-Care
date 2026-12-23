package church.freeway.care.ui

import android.Manifest
import android.content.Intent
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ListItem
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.core.app.NotificationManagerCompat
import androidx.lifecycle.compose.LifecycleResumeEffect
import church.freeway.care.capture.Capture
import kotlinx.coroutines.launch
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateOf
import church.freeway.care.app
import church.freeway.care.data.s
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.postgrest.from
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.time.LocalDate

/** Phone setup for background capture, plus sign-out. Each switch explains exactly what is kept. */
@Composable
fun SetupScreen(isStaff: Boolean, onSignOut: () -> Unit, isFamily: Boolean = false, isAdmin: Boolean = false, onReplay: () -> Unit = {},
                onAdmin: ((String) -> Unit)? = null) {
    val ctx = LocalContext.current
    var tick by remember { mutableIntStateOf(0) }
    LifecycleResumeEffect(Unit) { tick++; onPauseOrDispose { } }
    val perms = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { tick++ }
    val listenerOn = remember(tick) { NotificationManagerCompat.getEnabledListenerPackages(ctx).contains(ctx.packageName) }
    val callsOn = remember(tick) { Capture.granted(ctx, Manifest.permission.READ_CALL_LOG) }
    val contactsOn = remember(tick) { Capture.granted(ctx, Manifest.permission.READ_CONTACTS) }

    Column(Modifier.verticalScroll(rememberScrollState())) {
        LockSetting()
        HorizontalDivider()
        if (!isStaff) {
            SectionTitle("Notice who texts you")
            Item("Incoming texts", "Who texted and when, from Messages notifications (SMS and RCS). This phone also checks for words like hospital, hurt or died, and keeps only the topic. The message is never saved or sent.",
                listenerOn) { ctx.startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
            Item("Calls", "Calls with people in Freeway Care (number, direction, time). Other calls are skipped.",
                callsOn) { perms.launch(Manifest.permission.READ_CALL_LOG) }
            Item("Contacts", "Matches a name in a text notification to the right person. Contacts are read on the phone and never uploaded.",
                contactsOn) { perms.launch(Manifest.permission.READ_CONTACTS) }
            Text("Texts you send straight from Messages aren't seen. Tap Talked ✓ on the card to mark that person done for the week.",
                modifier = Modifier.padding(16.dp))
            if (android.os.Build.VERSION.SDK_INT >= 33) Item("Reminders",
                "7am Today list, promises due, Sunday 1pm check-in. Nothing else, no badges.",
                Capture.granted(ctx, Manifest.permission.POST_NOTIFICATIONS).also { tick }) { perms.launch(Manifest.permission.POST_NOTIFICATIONS) }
            HorizontalDivider()
            RestSettings()
            HorizontalDivider()
        }
        if (isFamily) {
            val repo = remember { church.freeway.care.data.FamilyRepo(ctx) }
            val scope = rememberCoroutineScope()
            var choose by remember { mutableStateOf(false) }
            var days by remember { mutableStateOf<Int?>(null) }
            LaunchedEffect(Unit) { days = runCatching { repo.settings()?.rhythmDays }.getOrNull() }
            SectionTitle("Families")
            ListItem(headlineContent = { Text("How often to connect with each family") },
                supportingContent = { Text(when (days) { 7 -> "Once a week"; 14 -> "Once every 2 weeks"; 30 -> "Once a month"; else -> "Not set" }) },
                trailingContent = { OutlinedButton(onClick = { choose = true }) { Text("Change") } })
            if (choose) RhythmChooser(onChosen = { d -> scope.launch { runCatching { repo.setRhythm(d) }; days = d; choose = false } },
                onDismiss = { choose = false })
            HorizontalDivider()
            RestSettings()
            HorizontalDivider()
        }
        OrientationSettings(isAdmin = isAdmin, onReplay = onReplay)
        HorizontalDivider()
        if (onAdmin != null) {
            SectionTitle("Admin")
            TextButton(onClick = { onAdmin("cleanup") }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Clean up people (archive the long gone)") }
            TextButton(onClick = { onAdmin("datarequests") }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Data requests") }
            TextButton(onClick = { onAdmin("audit") }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Audit log") }
            ConnectMuse()
            MusePeopleList()
            HorizontalDivider()
        }
        TextButton(onClick = onSignOut, modifier = Modifier.padding(16.dp)) { Text("Sign out (wipes this phone's copy)") }
    }
}

@Composable
private fun Item(title: String, detail: String, on: Boolean, enable: () -> Unit) {
    ListItem(headlineContent = { Text(title) }, supportingContent = { Text(detail) },
        trailingContent = { if (on) Text("On") else OutlinedButton(onClick = enable) { Text("Turn on") } })
}

/** Shared a conversation into the app: pick who it was with; logs that you talked. The shared text is never read. */
@Composable
fun ShareScreen(onDone: () -> Unit) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    PeopleScreen(onOpenPerson = { id ->
        scope.launch {
            Capture.log(ctx, id, "sms", "out", "share")
            Capture.syncSoon(ctx)
            onDone()
        }
    })
}

/** Rest (§13a.3): weekly day off + time off. No picks or notifications then. */
@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
internal fun RestSettings() {
    val ctx = LocalContext.current
    val sb = ctx.app.supabase
    val scope = rememberCoroutineScope()
    var reload by remember { mutableIntStateOf(0) }
    var rows by remember { mutableStateOf<List<JsonObject>>(emptyList()) }
    var startPick by remember { mutableStateOf<LocalDate?>(null) }
    LaunchedEffect(reload) {
        val me = sb.auth.currentUserOrNull()?.id ?: return@LaunchedEffect
        rows = runCatching { sb.from("pastor_rest").select { filter { eq("pastor_id", me) } }.decodeList<JsonObject>() }.getOrDefault(emptyList())
    }
    val dayOff = rows.firstOrNull { it.s("weekday") != null }?.s("weekday")?.toIntOrNull()
    val days = listOf("Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat")
    SectionTitle("Rest")
    Text("Day off", modifier = Modifier.padding(horizontal = 16.dp))
    androidx.compose.foundation.layout.FlowRow(Modifier.padding(horizontal = 12.dp)) {
        (listOf<Int?>(null) + (0..6)).forEach { d ->
            androidx.compose.material3.FilterChip(selected = dayOff == d, label = { Text(d?.let { days[it] } ?: "None") },
                modifier = Modifier.padding(4.dp),
                onClick = {
                    scope.launch {
                        val me = sb.auth.currentUserOrNull()?.id ?: return@launch
                        runCatching {
                            rows.filter { it.s("weekday") != null }.forEach { r -> sb.from("pastor_rest").delete { filter { eq("id", r.s("id")!!) } } }
                            if (d != null) sb.from("pastor_rest").insert(buildJsonObject {
                                put("pastor_id", me); put("weekday", d); put("church_id", rows.firstOrNull()?.s("church_id") ?: myChurch(ctx))
                            })
                        }
                        reload++
                    }
                })
        }
    }
    val today = LocalDate.now().toString()
    rows.filter { it.s("starts_on") != null && (it.s("ends_on") ?: "") >= today }.forEach { r ->
        ListItem(headlineContent = { Text("Off ${r.s("starts_on")} to ${r.s("ends_on")}") },
            supportingContent = { r.s("note")?.let { Text(it) } },
            trailingContent = { TextButton(onClick = { scope.launch { runCatching { sb.from("pastor_rest").delete { filter { eq("id", r.s("id")!!) } } }; reload++ } }) { Text("Remove") } })
    }
    TextButton(modifier = Modifier.padding(horizontal = 8.dp), onClick = {
        val now = LocalDate.now()
        android.app.DatePickerDialog(ctx, { _, y, m, d ->
            val start = LocalDate.of(y, m + 1, d)
            android.app.DatePickerDialog(ctx, { _, y2, m2, d2 ->
                val end = LocalDate.of(y2, m2 + 1, d2)
                if (!end.isBefore(start)) scope.launch {
                    val me = sb.auth.currentUserOrNull()?.id ?: return@launch
                    runCatching {
                        sb.from("pastor_rest").insert(buildJsonObject {
                            put("pastor_id", me); put("starts_on", start.toString()); put("ends_on", end.toString())
                            put("church_id", myChurch(ctx))
                        })
                    }
                    reload++
                }
            }, start.year, start.monthValue - 1, start.dayOfMonth).apply { setTitle("Last day off") }.show()
        }, now.year, now.monthValue - 1, now.dayOfMonth).apply { setTitle("First day off") }.show()
    }) { Text("+ Add time off") }
}

internal suspend fun myChurch(ctx: android.content.Context): String? {
    val sb = ctx.app.supabase
    val me = sb.auth.currentUserOrNull()?.id ?: return null
    return sb.from("pastors").select { filter { eq("id", me) } }.decodeList<JsonObject>().firstOrNull()?.s("church_id")
}

/** How long Freeway Care can be off the screen before it asks for fingerprint/face again (§6). */
@Composable
private fun LockSetting() {
    val min by church.freeway.care.auth.AppLock.timeoutMin.collectAsState()
    var open by remember { mutableStateOf(false) }
    SectionTitle("App lock")
    ListItem(headlineContent = { Text("Ask for fingerprint") },
        supportingContent = { Text((church.freeway.care.auth.AppLock.OPTIONS.firstOrNull { it.first == min }?.second ?: "After $min minutes") +
            " away from the app. Screenshots stay blocked." + if (min == 0) " Prayer and Care also ask every time." else "") },
        trailingContent = { androidx.compose.foundation.layout.Box {
            OutlinedButton(onClick = { open = true }) { Text("Change") }
            androidx.compose.material3.DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
                church.freeway.care.auth.AppLock.OPTIONS.forEach { (m, label) ->
                    androidx.compose.material3.DropdownMenuItem(text = { Text(label) },
                        onClick = { church.freeway.care.auth.AppLock.setTimeout(m); open = false })
                }
            }
        } })
}
