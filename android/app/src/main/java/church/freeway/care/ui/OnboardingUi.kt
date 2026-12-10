package church.freeway.care.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import church.freeway.care.data.LeaderPerson
import church.freeway.care.data.OrientationRepo
import church.freeway.care.data.OrientationState
import church.freeway.care.data.b
import church.freeway.care.data.s
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

// ── After orientation (§13b): Day 1 tip, Day 7 check ────────────────────────
@Composable
fun OrientationCards() {
    val ctx = LocalContext.current
    val repo = remember { OrientationRepo(ctx) }
    val scope = rememberCoroutineScope()
    var st by remember { mutableStateOf<OrientationState?>(null) }
    var answered by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) { st = runCatching { repo.state() }.getOrNull() }
    val s = st ?: return
    if (s.day1Tip) Card(Modifier.fillMaxWidth().padding(12.dp)) {
        Column(Modifier.padding(16.dp)) {
            Text("Tap Text, change anything you want, send.", fontWeight = FontWeight.Bold)
            TextButton(onClick = { scope.launch { runCatching { repo.tipSeen() }; st = s.copy(day1Tip = false) } }) { Text("Got it") }
        }
    }
    if (s.day7Check) Card(Modifier.fillMaxWidth().padding(12.dp)) {
        Column(Modifier.padding(16.dp)) {
            if (answered != null) Text(answered!!) else {
                Text("How's it going? ${s.dailyCount} people a day is…", fontWeight = FontWeight.Bold)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    listOf("too_many" to "Too many", "about_right" to "About right", "too_few" to "Too few").forEach { (k, l) ->
                        OutlinedButton(onClick = { scope.launch {
                            runCatching { repo.day7(k) }.onSuccess { n -> answered = "Thanks. You'll see $n a day from tomorrow." }
                        } }) { Text(l) }
                    }
                }
            }
        }
    }
}

// ── Setup: walk me through again; admin invite + who's where ─────────────────
@Composable
fun OrientationSettings(isAdmin: Boolean, onReplay: () -> Unit) {
    val ctx = LocalContext.current
    val repo = remember { OrientationRepo(ctx) }
    val scope = rememberCoroutineScope()
    SectionTitle("Getting started")
    TextButton(onClick = { scope.launch { runCatching { repo.replay(1) }.onSuccess { onReplay() } } },
        modifier = Modifier.padding(horizontal = 8.dp)) { Text("Walk me through it again") }
    if (!isAdmin) return
    var rows by remember { mutableStateOf<List<JsonObject>>(emptyList()) }
    var reload by remember { mutableIntStateOf(0) }
    LaunchedEffect(reload) { rows = runCatching { repo.overview() }.getOrDefault(emptyList()) }
    SectionTitle("Who's set up")
    rows.forEach { r ->
        ListItem(headlineContent = { Text(r.s("name") ?: "") },
            supportingContent = { Text(if (r.b("done")) "Done" else "Step ${r.s("step")} of 16") })
    }
    HorizontalDivider()
    InviteForm(onInvited = { reload++ })
}

@Composable
@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
private fun InviteForm(onInvited: () -> Unit) {
    val ctx = LocalContext.current
    val repo = remember { OrientationRepo(ctx) }
    val scope = rememberCoroutineScope()
    var name by remember { mutableStateOf("") }
    var email by remember { mutableStateOf("") }
    var phone by remember { mutableStateOf("") }
    var gender by remember { mutableStateOf("f") }
    var role by remember { mutableStateOf("pastor") }
    var busy by remember { mutableStateOf(false) }
    var msg by remember { mutableStateOf<String?>(null) }
    SectionTitle("Invite a pastor")
    Column(Modifier.padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        OutlinedTextField(name, { name = it }, label = { Text("Name") }, singleLine = true, modifier = Modifier.fillMaxWidth())
        OutlinedTextField(email, { email = it.trim() }, label = { Text("Email") }, singleLine = true,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Email), modifier = Modifier.fillMaxWidth())
        OutlinedTextField(phone, { phone = it }, label = { Text("Mobile") }, singleLine = true,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Phone), modifier = Modifier.fillMaxWidth())
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            listOf("f" to "Woman", "m" to "Man").forEach { (k, l) -> FilterChip(gender == k, { gender = k }, { Text(l) }) }
        }
        androidx.compose.foundation.layout.FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            listOf("pastor" to "Pastor", "staff" to "Staff", "children_pastor" to "Kids", "youth_pastor" to "Youth", "leader" to "Leader")
                .forEach { (k, l) -> FilterChip(role == k, { role = k }, { Text(l) }) }
        }
        msg?.let { Text(it, color = MaterialTheme.colorScheme.secondary) }
        Button(enabled = !busy && name.isNotBlank() && email.contains("@") && e164(phone) != null, onClick = {
            busy = true; msg = null
            scope.launch {
                runCatching { repo.invite(email, name.trim(), e164(phone)!!, gender, role) }.onSuccess { r ->
                    if (r.b("ok")) {
                        // Opens Messages with the invite filled in. You press send.
                        ctx.startActivity(android.content.Intent(android.content.Intent.ACTION_SENDTO, android.net.Uri.parse("smsto:${r.s("phone")}"))
                            .putExtra("sms_body", r.s("text")).addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK))
                        msg = "Account made. Send the text from Messages."
                        name = ""; email = ""; phone = ""; onInvited()
                    } else msg = when (r.s("error")) {
                        "already_has_account" -> "That email already has an account."
                        "admin_only" -> "Only the admin can invite."
                        else -> "Check the name, email and phone."
                    }
                }.onFailure { msg = "Couldn't reach the server." }
                busy = false
            }
        }) { Text("Invite and text them") }
    }
}


/** US mobile → +1XXXXXXXXXX, else null. */
fun e164(raw: String): String? {
    val d = raw.filter { it.isDigit() }
    return when { d.length == 10 -> "+1$d"; d.length == 11 && d.startsWith("1") -> "+$d"; else -> null }
}

// ── Leaders (§4): only their assigned people ──────────────────────────────────
@Composable
fun LeaderPeopleScreen(onOpen: (String) -> Unit) {
    val ctx = LocalContext.current
    val repo = remember { OrientationRepo(ctx) }
    var people by remember { mutableStateOf<List<LeaderPerson>?>(null) }
    LaunchedEffect(Unit) { people = runCatching { repo.leaderPeople() }.getOrDefault(emptyList()) }
    val list = people
    when {
        list == null -> Centered { Text("Loading…") }
        list.isEmpty() -> Centered { Text("No one is assigned to you yet. Roy will add your people.") }
        else -> LazyColumn {
            items(list, key = { it.id }) { p ->
                ListItem(modifier = Modifier.clickable { onOpen(p.id) },
                    headlineContent = { Text(p.name) },
                    supportingContent = { Text(listOfNotNull(p.bandLabel, p.daysSince?.let { "you talked $it days ago" } ?: "no conversation yet").joinToString(" · ")) })
                HorizontalDivider()
            }
        }
    }
}

@Composable
fun LeaderPersonScreen(id: String) {
    val ctx = LocalContext.current
    val repo = remember { OrientationRepo(ctx) }
    val scope = rememberCoroutineScope()
    var p by remember { mutableStateOf<JsonObject?>(null) }
    var reload by remember { mutableIntStateOf(0) }
    var promise by remember { mutableStateOf("") }
    LaunchedEffect(reload) { p = runCatching { repo.leaderPerson(id) }.getOrNull() }
    val x = p ?: return Centered { Text("Loading…") }
    fun arr(k: String) = (x[k] as? JsonArray)?.mapNotNull { it as? JsonObject } ?: emptyList()
    Column(Modifier.verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(x.s("name") ?: "", style = MaterialTheme.typography.headlineSmall)
        x.s("band_label")?.let { label ->
            Text(label, fontWeight = FontWeight.Bold)
            (x["reasons"] as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.content }?.forEach { Text("• $it") }
        }
        x.s("birthday")?.let { Text("Birthday $it") }
        arr("family").forEach { f -> Text("${f.s("name")}${f.s("birthday")?.let { " · $it" } ?: ""}") }
        x.s("next_step")?.let { Text("Next step: $it") }
        val phone = x.s("phone")
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            if (phone != null && !x.b("do_not_text")) Button(onClick = {
                scope.launch { runCatching { repo.leaderLogContact(id, "sms", "tap_to_text") } }
                ctx.openText(phone, null)
            }) { Text("Text") }
            if (phone != null) OutlinedButton(onClick = {
                scope.launch { runCatching { repo.leaderLogContact(id, "call", "tap_to_call") } }
                ctx.openDialer(phone)
            }) { Text("Call") }
            OutlinedButton(onClick = { scope.launch { runCatching { repo.leaderLogContact(id, "in_person", "manual") }; reload++ } }) { Text("Talked in person") }
        }
        SectionTitle("Your promises")
        arr("my_promises").forEach { r ->
            ListItem(headlineContent = { Text(r.s("promise") ?: "") },
                trailingContent = { TextButton(onClick = { scope.launch { runCatching { repo.leaderFinishPromise(r.s("id")!!, "done") }; reload++ } }) { Text("Done") } })
        }
        OutlinedTextField(promise, { promise = it }, label = { Text("I said I'd…") }, modifier = Modifier.fillMaxWidth())
        TextButton(enabled = promise.isNotBlank(), onClick = { scope.launch {
            runCatching { repo.leaderAddPromise(id, promise.trim()) }; promise = ""; reload++ } }) { Text("Add promise") }
        SectionTitle("Your conversations")
        arr("my_contacts").forEach { c -> Text("${shortDate(c.s("at"))} · ${c.s("channel")}") }
    }
}
