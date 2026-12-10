package church.freeway.care.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.SuggestionChip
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
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.unit.dp
import church.freeway.care.data.Bands
import church.freeway.care.data.CareLevel
import church.freeway.care.data.CareLevelRepo
import church.freeway.care.data.Repo
import church.freeway.care.data.Ring
import church.freeway.care.data.RingRepo
import church.freeway.care.data.Rings
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

/** Least → most, so every slider reads left = further out, right = further in. */
val ATTEND_STEPS = listOf("rarely" to "Not in a year+", "holidays" to "Holidays only", "few_months" to "Every few months",
    "monthly" to "Monthly", "often" to "2–3× a month", "weekly" to "Weekly")
/** Nine stops, three per ring: the ring is the zone, the stop is where in it. */
private val RING_STOPS = listOf("Fringe −", "Fringe", "Fringe +", "Connected −", "Connected", "Connected +", "Core −", "Core", "Core +")
private val PATH_STEPS = listOf("guest" to "Guest", "connect" to "Connect", "cultivate" to "Cultivate", "contribute" to "Contribute", "lead" to "Lead")
private val REASONS = listOf("Pastor's read", "Recent conversation", "Life change", "Stepped up", "Stepped back")

/**
 * Profile sliders (Roy, 2026-12-10): drag by feel, saves on release.
 * Only the two ratings (§8b Care Level, §8c ring) plus two plain facts (how often they come, path stage). No new ratings.
 * A ring/Care Level slide is a pastor override: it needs a reason (one-tap chips, default "Pastor's read"),
 * can be reset to auto, and is audit-logged by the database. Never shown to the person.
 */
@Composable
fun ProfileSliders(personId: String, attend: String?, path: String?) {
    val ctx = LocalContext.current
    val repo = remember { Repo(ctx) }
    val rings = remember { RingRepo(ctx) }
    val levels = remember { CareLevelRepo(ctx) }
    val scope = rememberCoroutineScope()
    var ring by remember { mutableStateOf<Ring?>(null) }
    var ringPos by remember { mutableStateOf<Int?>(null) }
    var care by remember { mutableStateOf<CareLevel?>(null) }
    var reload by remember { mutableIntStateOf(0) }
    LaunchedEffect(personId, reload) {
        ring = runCatching { rings.list().firstOrNull { it.personId == personId } }.getOrNull()
        ringPos = runCatching { rings.position(personId) }.getOrNull()
        care = runCatching { levels.list().firstOrNull { it.personId == personId } }.getOrNull()
    }
    // Which override just changed, so its reason chips can show: "ring" | "care" | null
    var reasonFor by remember { mutableStateOf<String?>(null) }
    var reasonValue by remember { mutableStateOf<Any?>(null) }

    Column(Modifier.fillMaxWidth().padding(top = Space.s), verticalArrangement = Arrangement.spacedBy(Space.xs)) {
        ring?.let { r ->
            StepSlider("Connectedness", RING_STOPS, ringPos?.minus(1),
                emptyLabel = if (r.ring == "new") "New (first 6 weeks)" else null,
                color = Color(Rings.color(r.ring)), pinned = r.overridden,
                why = r.reasons.take(2).joinToString(" · "),
                onReset = { scope.launch { runCatching { rings.override(personId, null, "Reset to auto") }; reasonFor = null; reload++ } }) { i ->
                scope.launch {
                    runCatching { rings.setPosition(personId, i + 1, REASONS[0]) }
                    reasonFor = "ring"; reasonValue = i + 1; reload++
                }
            }
            ReasonChips(reasonFor == "ring") { why ->
                scope.launch { runCatching { rings.setPosition(personId, reasonValue as Int, why) }; reasonFor = null; reload++ }
            }
        }
        care?.let { c ->
            StepSlider("Care Level", (1..10).map { "${it} · ${Bands.short(church.freeway.care.data.careBand(it))}" }, c.level?.minus(1),
                emptyLabel = if (c.level == null) "New (first 6 weeks)" else null,
                color = Color(Bands.color(c.band)), pinned = c.overridden,
                why = c.reasons.take(2).joinToString(" · "),
                onReset = { scope.launch { runCatching { levels.override(personId, null, "Reset to auto") }; reasonFor = null; reload++ } }) { i ->
                scope.launch {
                    runCatching { levels.override(personId, i + 1, REASONS[0]) }
                    reasonFor = "care"; reasonValue = i + 1; reload++
                }
            }
            ReasonChips(reasonFor == "care") { why ->
                scope.launch { runCatching { levels.override(personId, reasonValue as Int, why) }; reasonFor = null; reload++ }
            }
        }
        var att by remember(personId) { mutableStateOf(attend) }
        StepSlider("Comes", ATTEND_STEPS.map { it.second }, ATTEND_STEPS.indexOfFirst { it.first == att }.takeIf { it >= 0 },
            emptyLabel = "Not set", color = MaterialTheme.colorScheme.primary, pinned = false, why = null,
            onReset = if (att != null) ({ scope.launch { runCatching { repo.setAttendPattern(personId, null) }.onSuccess { att = null; reload++ } }; Unit }) else null,
            resetLabel = "Clear") { i ->
            scope.launch { runCatching { repo.setAttendPattern(personId, ATTEND_STEPS[i].first) }.onSuccess { att = ATTEND_STEPS[i].first; reload++ } }
        }
        var stage by remember(personId) { mutableStateOf(path) }
        StepSlider("Path", PATH_STEPS.map { it.second }, PATH_STEPS.indexOfFirst { it.first == stage }.takeIf { it >= 0 },
            emptyLabel = "Not set", color = MaterialTheme.colorScheme.secondary, pinned = false, why = null, onReset = null) { i ->
            scope.launch { runCatching { repo.setPathStage(personId, PATH_STEPS[i].first) }.onSuccess { stage = PATH_STEPS[i].first } }
        }
    }
}

/** One labelled slider over fixed steps. Ticks with haptics on each step; saves once on release. */
@Composable
private fun StepSlider(title: String, labels: List<String>, current: Int?, emptyLabel: String? = null, color: Color,
                       pinned: Boolean, why: String?, onReset: (() -> Unit)?, resetLabel: String = "Reset to auto",
                       onSet: (Int) -> Unit) {
    val haptic = LocalHapticFeedback.current
    var pos by remember(current) { mutableStateOf((current ?: 0).toFloat()) }
    var touched by remember(current) { mutableStateOf(false) }
    val step = pos.roundToInt().coerceIn(0, labels.lastIndex)
    Column {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(title, style = MaterialTheme.typography.labelLarge, modifier = Modifier.weight(1f))
            Text(if (current == null && !touched) (emptyLabel ?: "") else labels[step] + if (pinned && !touched) " · pinned" else "",
                style = MaterialTheme.typography.labelLarge, color = color)
            if (onReset != null && (pinned || resetLabel != "Reset to auto")) TextButton(onClick = onReset) {
                Text(resetLabel, style = MaterialTheme.typography.labelMedium)
            }
        }
        Slider(value = pos, valueRange = 0f..labels.lastIndex.toFloat(), steps = (labels.size - 2).coerceAtLeast(0),
            onValueChange = { v ->
                if (v.roundToInt() != pos.roundToInt()) haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                pos = v; touched = true
            },
            onValueChangeFinished = { if (step != current) onSet(step) else touched = false },
            colors = SliderDefaults.colors(thumbColor = color, activeTrackColor = color.copy(alpha = if (current == null && !touched) 0.25f else 0.8f)))
        if (!why.isNullOrBlank()) Text(why, style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
    }
}

/** After a slide: why? One tap replaces the default reason. */
@Composable
private fun ReasonChips(visible: Boolean, onPick: (String) -> Unit) {
    AnimatedVisibility(visible) {
        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(Space.s)) {
            REASONS.drop(1).forEach { r -> SuggestionChip(onClick = { onPick(r) }, label = { Text(r) }) }
        }
    }
}
