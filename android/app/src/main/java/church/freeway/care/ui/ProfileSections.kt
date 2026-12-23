package church.freeway.care.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import church.freeway.care.data.ProfileEdit
import church.freeway.care.data.Repo
import church.freeway.care.data.s
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject

/** A field on the edit dialog: column, label, keyboard. */
private data class F(val col: String, val label: String, val kb: KeyboardType = KeyboardType.Text, val date: Boolean = false)

/** Edit one or more values; Save returns an error to show or null. Remove shows only for existing rows. */
@Composable
private fun EditDialog(title: String, fields: List<F>, initial: Map<String, String?>, onDismiss: () -> Unit,
                       onRemove: (() -> Unit)? = null, onSave: suspend (Map<String, String>) -> String?) {
    val scope = rememberCoroutineScope()
    val vals = remember { mutableStateMapOf<String, String>().apply { fields.forEach { put(it.col, initial[it.col] ?: "") } } }
    var err by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    AlertDialog(onDismissRequest = onDismiss, title = { Text(title) },
        text = { Column {
            fields.forEach { f ->
                OutlinedTextField(vals[f.col] ?: "", { vals[f.col] = it }, label = { Text(f.label) }, singleLine = f.col !in LONG,
                    placeholder = { if (f.date) Text("3/14/1980") },
                    keyboardOptions = KeyboardOptions(keyboardType = f.kb), modifier = Modifier.padding(vertical = 4.dp))
            }
            err?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall) }
        } },
        confirmButton = { TextButton(enabled = !busy, onClick = { busy = true; scope.launch {
            err = runCatching { onSave(vals.toMap()) }.getOrElse { "Couldn't save. Check your signal and try again." }
            busy = false; if (err == null) onDismiss()
        } }) { Text("Save") } },
        dismissButton = { Column {
            if (onRemove != null) TextButton(onClick = { onRemove(); onDismiss() }) { Text("Remove", color = MaterialTheme.colorScheme.error) }
            TextButton(onClick = onDismiss) { Text("Cancel") }
        } })
}

private val LONG = setOf("how_its_going", "goal", "dream")

/** Phone, email, birthday, names. Tap a row to add or change it. */
@Composable
fun ContactSection(id: String, p: JsonObject, onChanged: () -> Unit) {
    val ctx = LocalContext.current
    val edit = remember { ProfileEdit(ctx) }
    var open by remember { mutableStateOf<F?>(null) }
    val guess = ProfileEdit.roughAge(p.s("birthdate"), p.s("estimated_birthdate"))   // never shown as a real birthday
    val birthday = if (guess == null) ProfileEdit.showDate(p.s("birthdate")) else null
    val rows = listOf(
        F("phone_e164", "Phone", KeyboardType.Phone) to p.s("phone_e164")?.let(::prettyPhone),
        F("email", "Email", KeyboardType.Email) to p.s("email"),
        F("birthdate", "Birthday", date = true) to (birthday ?: guess?.let { if (p.s("kid_age_unknown") == "true") "Under 16 (age unknown)" else "About $it (a guess)" }),
        F("nickname", "Goes by") to p.s("nickname"),
        F("first_name", "First name") to p.s("first_name"),
        F("last_name", "Last name") to p.s("last_name"),
    )
    SectionTitle("Contact")
    rows.forEach { (f, shown) ->
        ListItem(overlineContent = { Text(f.label) },
            headlineContent = { Text(shown ?: "Add", color = if (shown == null) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface) },
            modifier = Modifier.clickable { open = f })
    }
    open?.let { f ->
        EditDialog(f.label, listOf(f), mapOf(f.col to (if (f.date) birthday else p.s(f.col))), onDismiss = { open = null }) { v ->
            edit.setBasic(id, f.col, v[f.col] ?: "").also { if (it == null) onChanged() }
        }
    }
}

private fun prettyPhone(e164: String): String =
    if (e164.startsWith("+1") && e164.length == 12) "(${e164.substring(2, 5)}) ${e164.substring(5, 8)}-${e164.substring(8)}" else e164

/** Others in the household (from PCO). Tap to open. */
@Composable
fun HouseholdSection(id: String, householdId: String?, onOpenPerson: (String) -> Unit) {
    if (householdId == null) return
    val ctx = LocalContext.current
    var people by remember { mutableStateOf<List<JsonObject>>(emptyList()) }
    LaunchedEffect(householdId) { people = runCatching { ProfileEdit(ctx).household(householdId, id) }.getOrDefault(emptyList()) }
    if (people.isEmpty()) return
    SectionTitle("Household")
    people.forEach { o ->
        ListItem(headlineContent = { Text(listOfNotNull(o.s("nickname") ?: o.s("first_name"), o.s("last_name")).joinToString(" ")) },
            modifier = Modifier.clickable { o.s("id")?.let(onOpenPerson) })
    }
}

/** A profile table shown as a section: its fields and how one row reads. */
private data class Sec(val table: String, val title: String, val fields: List<F>, val line: (JsonObject) -> String)

private val SECTIONS = listOf(
    Sec("relationships", "Family", listOf(F("relation", "Who (wife, son, …)"), F("name", "Name"), F("birthdate", "Birthday", date = true),
        F("anniversary", "Anniversary", date = true))) { o ->
        listOfNotNull(o.s("relation"), o.s("name"), ProfileEdit.showDate(o.s("birthdate"))?.let { "b. $it" },
            ProfileEdit.showDate(o.s("anniversary"))?.let { "anniv. $it" }).joinToString(" · ") },
    Sec("work", "Work", listOf(F("job_title", "Job"), F("employer", "Where"), F("how_its_going", "How it's going"))) { o ->
        listOfNotNull(o.s("job_title"), o.s("employer"), o.s("how_its_going")).joinToString(" · ") },
    Sec("life_goals", "Goals", listOf(F("goal", "Goal"))) { it.s("goal") ?: "" },
    Sec("dreams", "Dreams", listOf(F("dream", "Dream"))) { it.s("dream") ?: "" },
    Sec("bible_reading", "Bible", listOf(F("book_or_plan", "Reading"))) { it.s("book_or_plan") ?: "" },
    Sec("gifts_skills", "Gifts and skills", listOf(F("skill", "Gift or skill"))) { it.s("skill") ?: "" },
    Sec("interests", "Interests", listOf(F("interest", "Interest"))) { it.s("interest") ?: "" },
)

/**
 * Family, work, goals, dreams, Bible, gifts, interests, and groups/teams. Every section shows, with + Add, so the
 * profile fills in as you go. §7: anything beyond family needs the person's OK to keep notes, asked once here.
 */
@Composable
fun AboutSections(repo: Repo, id: String, consent: Boolean, onConsent: () -> Unit) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val edit = remember { ProfileEdit(ctx) }
    var reload by remember { mutableIntStateOf(0) }
    var data by remember { mutableStateOf<Map<String, List<JsonObject>>>(emptyMap()) }
    var editing by remember { mutableStateOf<Pair<Sec, JsonObject?>?>(null) }
    var askConsent by remember { mutableStateOf(false) }
    LaunchedEffect(id, reload) { data = runCatching { repo.about(id) }.getOrDefault(emptyMap()) }
    SECTIONS.forEach { sec ->
        SectionTitle(sec.title)
        data[sec.table].orEmpty().forEach { o ->
            ListItem(headlineContent = { Text(sec.line(o)) }, modifier = Modifier.clickable { editing = sec to o })
        }
        TextButton(onClick = { if (consent || sec.table == "relationships") editing = sec to null else askConsent = true },
            modifier = Modifier.padding(horizontal = 8.dp)) { Text("+ Add") }
    }
    val groups = data["groups"].orEmpty()
    if (groups.isNotEmpty()) {
        SectionTitle("Groups and teams")
        groups.forEach { o ->
            val g = o["groups"] as? JsonObject
            ListItem(headlineContent = { Text(g?.s("name") ?: "") }, supportingContent = { o.s("role")?.let { Text(it) } })
        }
    }
    editing?.let { (sec, row) ->
        EditDialog(if (row == null) "Add: ${sec.title}" else sec.title, sec.fields,
            sec.fields.associate { f -> f.col to row?.s(f.col)?.let { if (f.date) ProfileEdit.showDate(it) else it } },
            onDismiss = { editing = null },
            onRemove = row?.s("id")?.let { rid -> { scope.launch { runCatching { edit.deleteRow(sec.table, rid) }; reload++ } } }) { v ->
            val bad = sec.fields.firstOrNull { f -> f.date && v[f.col].orEmpty().isNotBlank() && ProfileEdit.parseDate(v[f.col]!!) == null }
            if (bad != null) return@EditDialog "${bad.label}: use a date like 3/14/1980."
            if (sec.fields.first().let { v[it.col].isNullOrBlank() }) return@EditDialog "${sec.fields.first().label} is needed."
            edit.saveRow(sec.table, id, row?.s("id"), v); reload++; null
        }
    }
    if (askConsent) AlertDialog(onDismissRequest = { askConsent = false },
        title = { Text("Ask first") },
        text = { Text("\"I keep a few notes so I can pray for you and remember what matters to you. Is that okay?\"\n\nTap Yes only if they said yes. It's logged with today's date and your name.") },
        confirmButton = { TextButton(onClick = { scope.launch { runCatching { edit.recordConsent(id) }; askConsent = false; onConsent() } }) { Text("Yes, they said OK") } },
        dismissButton = { TextButton(onClick = { askConsent = false }) { Text("Not yet") } })
}
