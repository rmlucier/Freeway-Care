package church.freeway.care.ui

import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import church.freeway.care.data.BatchRepo
import church.freeway.care.data.s
import church.freeway.care.send.BatchSendService
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject

/** Batches list (admin). Claude builds them; this is where they're reviewed and sent. */
@Composable
fun BatchesScreen(onOpen: (String) -> Unit) {
    val ctx = LocalContext.current
    val repo = remember { BatchRepo(ctx) }
    var list by remember { mutableStateOf<List<JsonObject>?>(null) }
    LaunchedEffect(Unit) { list = runCatching { repo.batches() }.getOrDefault(emptyList()) }
    val l = list ?: return Centered { Text("Loading…") }
    if (l.isEmpty()) return Centered { Text("No batches yet. Ask Claude: \"draft a Christmas Eve batch for my people.\"") }
    LazyColumn {
        items(l) { b ->
            ListItem(modifier = Modifier.clickable { b.s("id")?.let(onOpen) },
                headlineContent = { Text(b.s("name") ?: "") },
                supportingContent = { Text(listOfNotNull(b.s("occasion"), statusLabel(b.s("status"))).joinToString(" · ")) })
            HorizontalDivider()
        }
    }
}

private fun statusLabel(s: String?) = when (s) {
    "draft" -> "Claude is drafting"; "review" -> "ready for your review"; "sending" -> "sending"
    "paused" -> "paused"; "done" -> "sent"; "cancelled" -> "cancelled"; else -> s ?: ""
}

private fun recipient(d: JsonObject): String =
    (d["threads"] as? JsonObject)?.s("label")
        ?: (d["people"] as? JsonObject)?.let { listOfNotNull(it.s("nickname") ?: it.s("first_name"), it.s("last_name")).joinToString(" ") }
        ?: ""

/** Every phone on a draft: the person's, or each thread member's (for a group text). */
private fun phones(d: JsonObject): List<String> =
    (d["people"] as? JsonObject)?.s("phone_e164")?.let { listOf(it) }
        ?: ((d["threads"] as? JsonObject)?.get("thread_members") as? kotlinx.serialization.json.JsonArray)
            ?.mapNotNull { ((it as? JsonObject)?.get("people") as? JsonObject)?.s("phone_e164") }.orEmpty()

/**
 * One batch: review each draft (Approve / Edit / Skip), then Send with a confirm showing the count
 * and the first 3 texts. Sending runs in a foreground service; Pause/Cancel stop it server-side.
 */
@Composable
fun BatchScreen(id: String) {
    val ctx = LocalContext.current
    val repo = remember { BatchRepo(ctx) }
    val scope = rememberCoroutineScope()
    var reload by remember { mutableIntStateOf(0) }
    var batch by remember { mutableStateOf<JsonObject?>(null) }
    var drafts by remember { mutableStateOf<List<JsonObject>?>(null) }
    var editing by remember { mutableStateOf<JsonObject?>(null) }
    var confirming by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val progress by BatchSendService.progress.collectAsState()
    val running = progress.running && progress.batchId == id
    LaunchedEffect(reload) {
        runCatching { batch = repo.batch(id); drafts = repo.drafts(id) }.onFailure { error = "Couldn't load. Check your connection." }
    }
    LaunchedEffect(running) { while (running) { delay(10_000); reload++ } }
    val smsPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { granted ->
        if (granted[Manifest.permission.SEND_SMS] == true) confirming = true
        else error = "Freeway Care needs permission to send SMS for batches."
    }
    val b = batch ?: return Centered { Text(error ?: "Loading…") }
    val d = drafts.orEmpty()
    val status = b.s("status")
    val pending = d.filter { it.s("status") == "pending" }
    val approved = d.filter { it.s("status") == "approved" }
    val needsHand = d.filter { it.s("status") in listOf("manual", "unknown") }

    Column {
        Column(Modifier.padding(16.dp)) {
            Text(b.s("name") ?: "", style = MaterialTheme.typography.titleLarge)
            Text("${d.count { it.s("status") == "sent" }} sent · ${approved.size} approved · ${pending.size} to review · ${d.count { it.s("status") == "skipped" }} skipped")
            error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            if (running) Text(progress.message, style = MaterialTheme.typography.bodySmall)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.padding(top = 8.dp)) {
                when {
                    status in listOf("review", "paused") && approved.isNotEmpty() && pending.isEmpty() -> Button(onClick = {
                        val need = listOf(Manifest.permission.SEND_SMS) +
                            (if (android.os.Build.VERSION.SDK_INT >= 33) listOf(Manifest.permission.POST_NOTIFICATIONS) else emptyList())
                        if (ContextCompat.checkSelfPermission(ctx, Manifest.permission.SEND_SMS) == PackageManager.PERMISSION_GRANTED) confirming = true
                        else smsPermission.launch(need.toTypedArray())
                    }) { Text(if (status == "paused") "Resume (${approved.size})" else "Send ${approved.size}") }
                    status == "review" && pending.isNotEmpty() -> Text("Review every draft to send. Unreviewed drafts never go out.")
                    status == "sending" -> {
                        OutlinedButton(onClick = { scope.launch { runCatching { repo.setBatchStatus(id, "paused") }; reload++ } }) { Text("Pause") }
                        if (!running) Button(onClick = { BatchSendService.start(ctx, id) }) { Text("Continue") }
                    }
                }
                if (status in listOf("review", "sending", "paused")) TextButton(onClick = {
                    scope.launch { runCatching { repo.setBatchStatus(id, "cancelled") }; reload++ }
                }) { Text("Cancel batch") }
            }
        }
        HorizontalDivider()
        LazyColumn {
            if (needsHand.isNotEmpty()) {
                item { SectionTitle("Send these yourself") }
                items(needsHand, key = { "h" + it.s("id") }) { dr ->
                    ListItem(headlineContent = { Text(recipient(dr)) },
                        supportingContent = { Text(if (dr.s("status") == "manual") "Group text: open Messages, add everyone, send" else "App stopped mid-send. Check Messages before resending.") },
                        trailingContent = {
                            TextButton(onClick = { scope.launch { runCatching { repo.markManualSent(dr.s("id")!!) }; reload++ } }) { Text("Sent ✓") }
                        })
                    Text(dr.s("body") ?: "", modifier = Modifier.padding(horizontal = 16.dp))
                    phones(dr).takeIf { it.isNotEmpty() }?.let { ph ->
                        TextButton(onClick = { ctx.openText(ph.joinToString(";"), dr.s("body")) }, modifier = Modifier.padding(start = 8.dp)) { Text("Open in Messages") }
                    }
                    HorizontalDivider()
                }
            }
            items(d.filter { it.s("status") !in listOf("manual", "unknown") }, key = { it.s("id") ?: "" }) { dr ->
                DraftCard(dr, canReview = status == "review" || status == "paused",
                    onApprove = { scope.launch { runCatching { repo.setStatus(dr.s("id")!!, "approved") }; reload++ } },
                    onSkip = { scope.launch { runCatching { repo.setStatus(dr.s("id")!!, "skipped") }; reload++ } },
                    onEdit = { editing = dr })
            }
        }
    }

    editing?.let { dr ->
        var text by remember(dr) { mutableStateOf(dr.s("body") ?: "") }
        AlertDialog(onDismissRequest = { editing = null }, title = { Text(recipient(dr)) },
            text = { OutlinedTextField(text, { text = it }, minLines = 3, modifier = Modifier.fillMaxWidth()) },
            confirmButton = { TextButton(enabled = text.isNotBlank(), onClick = {
                val original = dr.s("body") ?: ""
                scope.launch { runCatching { repo.edit(dr.s("id")!!, original, text.trim()) }; editing = null; reload++ }
            }) { Text("Save + approve") } },
            dismissButton = { TextButton(onClick = { editing = null }) { Text("Cancel") } })
    }

    if (confirming) {
        AlertDialog(onDismissRequest = { confirming = false },
            title = { Text("Send ${approved.size} texts?") },
            text = {
                Column {
                    Text("From your phone, one every 30–60 seconds, only between 8am and 9pm. First three:")
                    approved.take(3).forEach { Text("• ${recipient(it)}: ${it.s("body")}", modifier = Modifier.padding(top = 6.dp)) }
                }
            },
            confirmButton = { TextButton(onClick = {
                confirming = false
                scope.launch {
                    runCatching { repo.setBatchStatus(id, "sending") }
                        .onSuccess { BatchSendService.start(ctx, id) }
                        .onFailure { error = "Couldn't start: ${it.message}" }
                    reload++
                }
            }) { Text("Send") } },
            dismissButton = { TextButton(onClick = { confirming = false }) { Text("Not yet") } })
    }
}

@Composable
private fun DraftCard(d: JsonObject, canReview: Boolean, onApprove: () -> Unit, onSkip: () -> Unit, onEdit: () -> Unit) {
    val st = d.s("status")
    Card(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp)) {
        Column(Modifier.padding(12.dp)) {
            Text("${recipient(d)} · $st", style = MaterialTheme.typography.labelMedium)
            Text(d.s("body") ?: "", style = MaterialTheme.typography.bodyLarge, modifier = Modifier.padding(vertical = 6.dp))
            d.s("error")?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            if (canReview && st in listOf("pending", "approved", "skipped")) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (st != "approved") Button(onClick = onApprove) { Text("Approve") }
                OutlinedButton(onClick = onEdit) { Text("Edit") }
                if (st != "skipped") TextButton(onClick = onSkip) { Text("Skip") }
            }
        }
    }
}
