package church.freeway.care.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.AlertDialog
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
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import church.freeway.care.data.Bands
import church.freeway.care.data.Ring
import church.freeway.care.data.RingMove
import church.freeway.care.data.RingRepo
import church.freeway.care.data.Rings
import kotlinx.coroutines.launch
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.sin

/** Ring chip on the Person header: tap for why; pastors can pin. */
@Composable
fun PersonRing(personId: String, isPastor: Boolean) {
    val ctx = LocalContext.current
    val repo = remember { RingRepo(ctx) }
    val scope = rememberCoroutineScope()
    var ring by remember { mutableStateOf<Ring?>(null) }
    var show by remember { mutableStateOf(false) }
    var reload by remember { mutableIntStateOf(0) }
    LaunchedEffect(personId, reload) { ring = runCatching { repo.list().firstOrNull { it.personId == personId } }.getOrNull() }
    val r = ring ?: return
    Row(Modifier.clickable { show = true }.padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        BandDotColor(Rings.color(r.ring))
        Text(Rings.label(r.ring) + if (r.overridden) " (pinned)" else "", style = MaterialTheme.typography.labelLarge)
    }
    if (show) RingWhyDialog(r, isPastor, onDismiss = { show = false }) { newRing, reason ->
        scope.launch { runCatching { repo.override(personId, newRing, reason) }; show = false; reload++ }
    }
}

@Composable
private fun BandDotColor(argb: Long) = Canvas(Modifier.padding(1.dp).height(12.dp).aspectRatio(1f)) {
    drawCircle(Color(argb))
}

@Composable
private fun RingWhyDialog(r: Ring, isPastor: Boolean, onDismiss: () -> Unit, onPin: (String?, String) -> Unit) {
    var pinning by remember { mutableStateOf(false) }
    var pick by remember { mutableStateOf(r.ring.takeIf { it != "new" } ?: "connected") }
    var reason by remember { mutableStateOf("") }
    AlertDialog(onDismissRequest = onDismiss, title = { Text(Rings.label(r.ring)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(Rings.why(r))
                if (r.overridden) Text("Pinned: ${r.overrideReason ?: ""}", style = MaterialTheme.typography.bodySmall)
                Text("A map for where to send love, not a rank. Only pastors and staff see it.", style = MaterialTheme.typography.bodySmall)
                if (pinning) {
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        listOf("core", "connected", "fringe").forEach { x ->
                            FilterChip(selected = pick == x, onClick = { pick = x }, label = { Text(Rings.label(x)) })
                        }
                    }
                    OutlinedTextField(reason, { reason = it }, label = { Text("Reason (required)") }, singleLine = true)
                    Text("Pinned for 90 days.", style = MaterialTheme.typography.bodySmall)
                }
            }
        },
        confirmButton = {
            if (!isPastor) TextButton(onClick = onDismiss) { Text("Close") }
            else if (!pinning) TextButton(onClick = { pinning = true }) { Text("Pin a ring") }
            else TextButton(enabled = reason.isNotBlank(), onClick = { onPin(pick, reason.trim()) }) { Text("Pin") }
        },
        dismissButton = {
            if (isPastor && r.overridden && !pinning) TextButton(onClick = { onPin(null, "cleared") }) { Text("Unpin") }
            else if (isPastor) TextButton(onClick = onDismiss) { Text("Close") }
        })
}

private val VIEWS = listOf("Rings", "Moving out", "Moving in", "Disagree")

/** Rings dashboard (§8c), pastors and staff. Dots are colored by Care Level band so both ratings read at once. */
@Composable
fun RingsScreen(onOpenPerson: ((String) -> Unit)?, onVibe: () -> Unit, onNetwork: () -> Unit = {}) {
    val ctx = LocalContext.current
    val repo = remember { RingRepo(ctx) }
    var all by remember { mutableStateOf<List<Ring>?>(null) }
    var moves by remember { mutableStateOf<List<RingMove>>(emptyList()) }
    var error by remember { mutableStateOf<String?>(null) }
    var view by rememberSaveable { mutableIntStateOf(0) }
    var picked by remember { mutableStateOf<Ring?>(null) }
    LaunchedEffect(Unit) {
        runCatching { all = repo.list(); moves = repo.movement(30) }.onFailure { error = "Couldn't load. Check your connection." }
    }
    val list = all ?: return Centered { Text(error ?: "Loading…") }
    Column {
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            VIEWS.forEachIndexed { i, v -> FilterChip(selected = view == i, onClick = { view = i }, label = { Text(v) }) }
            OutlinedButton(onClick = onNetwork) { Text("Network") }
            OutlinedButton(onClick = onVibe) { Text("Vibe check") }
        }
        when (view) {
            0 -> Column {
                RingsCanvas(list) { picked = it }
                Row(Modifier.fillMaxWidth().padding(8.dp), horizontalArrangement = Arrangement.SpaceEvenly) {
                    Rings.order.forEach { r -> Text("${Rings.label(r)} ${list.count { it.ring == r }}", style = MaterialTheme.typography.labelMedium) }
                }
                picked?.let { p ->
                    Card(Modifier.fillMaxWidth().padding(12.dp)) {
                        Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            Text(p.name, style = MaterialTheme.typography.titleMedium)
                            Text(Rings.why(p), style = MaterialTheme.typography.bodySmall)
                            p.careBand?.let { Text("Care Level: ${Bands.label(it)}", style = MaterialTheme.typography.bodySmall) }
                            if (onOpenPerson != null) TextButton(onClick = { onOpenPerson(p.personId) }) { Text("Open") }
                        }
                    }
                }
            }
            1, 2 -> MoveList(moves.filter { it.out == (view == 1) }, onOpenPerson,
                empty = if (view == 1) "No one dropped a ring in 30 days." else "No one moved in yet.",
                hint = if (view == 1) "Add to picks, invite to a group or event, or ask someone close to them."
                       else "Celebrate the thing they joined. Never mention the ring.")
            else -> {
                val d = list.filter { it.disagree }
                if (d.isEmpty()) Centered { Text("Data and staff agree on everyone.") }
                else LazyColumn { items(d, key = { it.personId }) { r -> RingRow(r, onOpenPerson) } }
            }
        }
    }
}

@Composable
private fun RingRow(r: Ring, onOpenPerson: ((String) -> Unit)?) {
    ListItem(headlineContent = { Text(r.name) }, supportingContent = { Text(Rings.why(r)) },
        leadingContent = { BandDotColor(Rings.color(r.ring)) },
        trailingContent = { r.assignedPastor?.let { Text(it, style = MaterialTheme.typography.labelSmall) } },
        modifier = if (onOpenPerson != null) Modifier.clickable { onOpenPerson(r.personId) } else Modifier)
    HorizontalDivider()
}

@Composable
private fun MoveList(moves: List<RingMove>, onOpenPerson: ((String) -> Unit)?, empty: String, hint: String) {
    if (moves.isEmpty()) return Centered { Text(empty) }
    Column {
        Text(hint, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(horizontal = 16.dp))
        LazyColumn {
            items(moves, key = { it.personId }) { m ->
                ListItem(headlineContent = { Text(m.name) },
                    supportingContent = { Text("${Rings.label(m.from)} → ${Rings.label(m.to)}: ${m.reasons.joinToString(" · ")}") },
                    modifier = if (onOpenPerson != null) Modifier.clickable { onOpenPerson(m.personId) } else Modifier)
                HorizontalDivider()
            }
        }
    }
}

/** Three concentric rings (core in the middle), New on the outer edge. Tap a dot for its card. */
@Composable
private fun RingsCanvas(list: List<Ring>, onPick: (Ring) -> Unit) {
    val byRing = Rings.order.associateWith { r -> list.filter { it.ring == r } }
    val grey = MaterialTheme.colorScheme.outlineVariant
    val dots = remember(list) { mutableListOf<Pair<Offset, Ring>>() }
    // Rings draw outward from the centre, then dots pop in ring by ring (300 ms total).
    val reduce = LocalReduceMotion.current
    val grow = remember { androidx.compose.animation.core.Animatable(if (reduce) 1f else 0f) }
    LaunchedEffect(list) { grow.animateTo(1f, androidx.compose.animation.core.tween(Motion.LONG, easing = androidx.compose.animation.core.FastOutSlowInEasing)) }
    Canvas(Modifier.fillMaxWidth().aspectRatio(1f).padding(12.dp).pointerInput(list) {
        detectTapGestures { tap -> dots.minByOrNull { hypot(it.first.x - tap.x, it.first.y - tap.y) }
            ?.takeIf { hypot(it.first.x - tap.x, it.first.y - tap.y) < 40f }?.let { onPick(it.second) } }
    }) {
        val c = center
        val unit = size.minDimension / 2f / 4f
        dots.clear()
        val g = grow.value
        for (i in 1..3) drawCircle(grey, radius = unit * i * (0.6f + 0.4f * g), center = c, style = Stroke(width = 2f), alpha = g)
        Rings.order.forEachIndexed { ri, r ->
            val people = byRing[r].orEmpty()
            val pop = ((g - ri * 0.15f) / 0.55f).coerceIn(0f, 1f)
            people.forEachIndexed { i, p ->
                // spread on a few sub-orbits inside the ring so dots don't stack
                val lane = (i % 3) * 0.28f + 0.22f
                val rad = unit * (ri + lane)
                val ang = (i.toFloat() / people.size.coerceAtLeast(1)) * 2f * Math.PI.toFloat() + ri
                val pos = Offset(c.x + rad * cos(ang), c.y + rad * sin(ang))
                val dotColor = Color(p.careBand?.let { Bands.color(it) } ?: Rings.color(r))
                drawCircle(dotColor, radius = 9f * pop, center = pos)
                if (r == "new") drawCircle(Color(Rings.color("new")), radius = 12f * pop, center = pos, style = Stroke(width = 3f))
                dots += pos to p
            }
        }
    }
}

/** Monthly vibe check: 10 cards, one tap each. No free text (§8c). */
@Composable
fun VibeScreen(onDone: () -> Unit) {
    val ctx = LocalContext.current
    val repo = remember { RingRepo(ctx) }
    val scope = rememberCoroutineScope()
    var queue by remember { mutableStateOf<List<Pair<String, String>>?>(null) }
    var i by rememberSaveable { mutableIntStateOf(0) }
    LaunchedEffect(Unit) { queue = runCatching { repo.vibeQueue() }.getOrDefault(emptyList()) }
    val q = queue ?: return Centered { Text("Loading…") }
    if (i >= q.size) return Centered {
        Text(if (q.isEmpty()) "Nothing to check this month." else "Done. Thank you.")
        Spacer(Modifier.height(12.dp)); Button(onClick = onDone) { Text("Close") }
    }
    val (pid, name) = q[i]
    Centered {
        Text("${i + 1} of ${q.size}", style = MaterialTheme.typography.labelMedium)
        Text(name, style = MaterialTheme.typography.headlineMedium, modifier = Modifier.padding(16.dp))
        Text("How woven into church life are they?", style = MaterialTheme.typography.bodyMedium)
        Spacer(Modifier.height(16.dp))
        listOf("core" to "Core", "connected" to "Connected", "fringe" to "Fringe", "unknown" to "Don't know").forEach { (v, label) ->
            OutlinedButton(onClick = { scope.launch { runCatching { repo.recordVibe(pid, v) }; i++ } },
                modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp)) { Text(label) }
        }
    }
}
