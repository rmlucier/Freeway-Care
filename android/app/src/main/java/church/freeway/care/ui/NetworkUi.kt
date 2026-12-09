package church.freeway.care.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import church.freeway.care.app
import church.freeway.care.data.Bands
import church.freeway.care.data.CareLevelRepo
import church.freeway.care.data.RingRepo
import church.freeway.care.data.Rings
import church.freeway.care.data.s
import io.github.jan.supabase.postgrest.postgrest
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject

private data class TreeRow(val id: String, val name: String, val depth: Int, val stalled: Boolean)
private data class Reach(val id: String, val name: String, val why: List<String>)
private data class Net(val insights: List<String>, val tree: List<TreeRow>, val out: List<Reach>,
                       val band: Map<String, String>, val ring: Map<String, String>)

/** Network view (§8b): mentoring tree by generation, out of reach, plain-word insights. Pastors and staff. */
@Composable
fun NetworkScreen(onOpenPerson: ((String) -> Unit)?) {
    val ctx = LocalContext.current
    var net by remember { mutableStateOf<Net?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var byRing by rememberSaveable { mutableStateOf(false) }
    var showOut by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(Unit) { runCatching { load(ctx) }.onSuccess { net = it }.onFailure { error = "Couldn't load. Check your connection." } }
    val n = net ?: return Centered { Text(error ?: "Loading…") }
    fun dot(id: String): Long = if (byRing) Rings.color(n.ring[id] ?: "new") else Bands.color(n.band[id] ?: "new")
    LazyColumn {
        item {
            Row(Modifier.padding(horizontal = 12.dp, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilterChip(selected = !byRing, onClick = { byRing = false }, label = { Text("Color: Care Level") })
                FilterChip(selected = byRing, onClick = { byRing = true }, label = { Text("Color: Ring") })
                FilterChip(selected = showOut, onClick = { showOut = !showOut }, label = { Text("Out of reach only") })
            }
            n.insights.forEach { Text(it, style = MaterialTheme.typography.bodyMedium, modifier = Modifier.padding(horizontal = 16.dp, vertical = 2.dp)) }
        }
        if (!showOut) {
            item { SectionTitle("Mentoring tree") }
            if (n.tree.isEmpty()) item { Text("No Paul → Timothy pairs yet.", modifier = Modifier.padding(16.dp)) }
            items(n.tree) { t ->
                Row(Modifier.padding(start = (16 + 20 * t.depth).dp, top = 6.dp, bottom = 6.dp)
                    .then(if (onOpenPerson != null) Modifier.clickable { onOpenPerson(t.id) } else Modifier),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (t.depth > 0) Text("↳", color = Color.Gray)
                    BandDotArgb(dot(t.id))
                    Text(t.name + if (t.stalled) "  (stalled)" else "")
                }
            }
        }
        item { SectionTitle("Out of reach (${n.out.size})") }
        items(n.out, key = { "o-" + it.id }) { r ->
            ListItem(headlineContent = { Text(r.name) }, supportingContent = { Text(r.why.joinToString(" · ")) },
                leadingContent = { BandDotArgb(dot(r.id)) },
                modifier = if (onOpenPerson != null) Modifier.clickable { onOpenPerson(r.id) } else Modifier)
            HorizontalDivider()
        }
    }
}

@Composable
private fun BandDotArgb(argb: Long) = Box(Modifier.size(12.dp).background(Color(argb), CircleShape))

private fun JsonObject.strs(k: String) = (this[k] as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.content } ?: emptyList()

private suspend fun load(ctx: android.content.Context): Net {
    val pg = ctx.app.supabase.postgrest
    val ov = pg.rpc("network_overview").decodeAs<JsonObject>()
    val edges = pg.rpc("network_edges").decodeList<JsonObject>().filter { it.s("kind") == "paul_timothy" }
    val out = pg.rpc("out_of_reach").decodeList<JsonObject>().map { Reach(it.s("person_id") ?: "", it.s("name") ?: "", it.strs("reasons")) }
    val levels = CareLevelRepo(ctx).list()
    val rings = runCatching { RingRepo(ctx).list() }.getOrDefault(emptyList())
    val names = levels.associate { it.personId to it.name }

    // Tree: roots are Pauls with no Paul of their own; children in order. Guard against loops.
    val kids = edges.groupBy({ it.s("from_person") ?: "" }, { (it.s("to_person") ?: "") to (it.s("status") == "stalled") })
    val mentees = edges.mapNotNull { it.s("to_person") }.toSet()
    val tree = mutableListOf<TreeRow>()
    fun walk(id: String, depth: Int, stalled: Boolean, seen: Set<String>) {
        tree += TreeRow(id, names[id] ?: "someone", depth, stalled)
        kids[id].orEmpty().forEach { (k, st) -> if (k !in seen && depth < 10) walk(k, depth + 1, st, seen + k) }
    }
    kids.keys.filter { it !in mentees }.sortedBy { names[it] ?: "" }.forEach { walk(it, 0, false, setOf(it)) }

    val insights = buildList {
        ov["generations"]?.jsonArray?.firstOrNull()?.jsonObject?.let { g ->
            add("Generations: ${g.s("chain")} (${g.s("depth")} deep).")
        }
        val pauls = ov.strs("available_pauls")
        if (pauls.isNotEmpty()) add("Available Pauls: ${pauls.take(5).joinToString(", ")}.")
        ov["out_of_reach"]?.jsonObject?.let { o ->
            add("Out of reach: ${o.s("count")} people (${o.s("men")} men, ${o.s("women")} women).")
        }
        ov["mentorships"]?.jsonObject?.let { m ->
            val stalled = m.s("stalled")?.toIntOrNull() ?: 0
            if (stalled > 0) add("$stalled stalled mentorship${if (stalled > 1) "s" else ""}: check in with the Paul.")
        }
    }
    return Net(insights, tree, out, levels.associate { it.personId to it.band }, rings.associate { it.personId to it.ring })
}
