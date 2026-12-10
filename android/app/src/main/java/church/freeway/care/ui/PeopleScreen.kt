package church.freeway.care.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ListItem
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import church.freeway.care.app
import church.freeway.care.data.Bands
import church.freeway.care.data.CareLevelRepo
import church.freeway.care.data.Repo

/** People: search + filter chips, Care Level dot and band filter (§8b, pastors only). No counts shown (§9.3). Works offline from the phone copy. */
@Composable
fun PeopleScreen(onOpenPerson: (String) -> Unit) {
    val ctx = LocalContext.current
    val me = remember { Repo(ctx).myId }
    val all by ctx.app.db.people().observeAll().collectAsState(initial = emptyList())
    var q by rememberSaveable { mutableStateOf("") }
    var mine by rememberSaveable { mutableStateOf(true) }
    var guests by rememberSaveable { mutableStateOf(false) }
    var band by rememberSaveable { mutableStateOf<String?>(null) }
    // Care Level dots need the network; offline the list still works without them.
    var bands by remember { mutableStateOf<Map<String, String>>(emptyMap()) }
    LaunchedEffect(Unit) { bands = runCatching { CareLevelRepo(ctx).list().associate { it.personId to it.band } }.getOrDefault(emptyMap()) }
    val shown = all.filter { p ->
        (!mine || p.assignedPastor == me) && (!guests || p.status == "guest") && (band == null || bands[p.id] == band) &&
            (q.isBlank() || listOfNotNull(p.firstName, p.lastName, p.nickname).any { it.contains(q.trim(), ignoreCase = true) })
    }
    Column {
        OutlinedTextField(q, { q = it }, label = { Text("Search") }, singleLine = true,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp))
        Row(Modifier.padding(horizontal = 12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            FilterChip(selected = mine, onClick = { mine = !mine }, label = { Text("Mine") })
            FilterChip(selected = guests, onClick = { guests = !guests }, label = { Text("Guests") })
        }
        if (bands.isNotEmpty()) Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Bands.order.forEach { b ->
                FilterChip(selected = band == b, onClick = { band = if (band == b) null else b },
                    leadingIcon = { BandDot(b, 10) }, label = { Text(Bands.short(b)) })
            }
        }
        if (shown.isEmpty()) Centered { Text(if (all.isEmpty()) "No one synced yet." else "No one matches.") }
        else LazyColumn {
            items(shown, key = { it.id }) { p ->
                ListItem(headlineContent = { Text(p.displayName) }, supportingContent = { Text(p.status) },
                    leadingContent = { Row(verticalAlignment = androidx.compose.ui.Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        bands[p.id]?.let { BandDot(it) }; Avatar(p.photoUrl, p.displayName, 40) } },
                    modifier = Modifier.clickable { onOpenPerson(p.id) })
                HorizontalDivider()
            }
        }
    }
}
