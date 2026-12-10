package church.freeway.care.update

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch

/** "Update available" bar. One tap downloads, then Android asks "Update this app?". */
@Composable
fun UpdateBar() {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var info by remember { mutableStateOf<Updater.Info?>(null) }
    var progress by remember { mutableStateOf<Float?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) { info = runCatching { Updater.check(ctx) }.getOrNull() }
    val i = info ?: return
    Column(Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.primaryContainer).padding(horizontal = 16.dp, vertical = 6.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween, modifier = Modifier.fillMaxWidth()) {
            Text(error ?: if (progress != null) "Downloading update…" else "Update available (${i.versionName})",
                color = MaterialTheme.colorScheme.onPrimaryContainer)
            if (progress == null) TextButton(onClick = {
                if (!Updater.canInstall(ctx)) { Updater.openInstallPermission(ctx); return@TextButton }
                error = null; progress = 0f
                scope.launch {
                    runCatching { Updater.download(ctx, i) { progress = it } }
                        .onSuccess { progress = null; Updater.install(ctx, it) }
                        .onFailure { progress = null; error = "Update didn't download. Try again." }
                }
            }) { Text("Update") }
        }
        progress?.let { LinearProgressIndicator(progress = { it }, modifier = Modifier.fillMaxWidth()) }
    }
}
