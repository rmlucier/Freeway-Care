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

/** Phone setup for background capture, plus sign-out. Each switch explains exactly what is kept. */
@Composable
fun SetupScreen(isStaff: Boolean, onSignOut: () -> Unit) {
    val ctx = LocalContext.current
    var tick by remember { mutableIntStateOf(0) }
    LifecycleResumeEffect(Unit) { tick++; onPauseOrDispose { } }
    val perms = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { tick++ }
    val listenerOn = remember(tick) { NotificationManagerCompat.getEnabledListenerPackages(ctx).contains(ctx.packageName) }
    val callsOn = remember(tick) { Capture.granted(ctx, Manifest.permission.READ_CALL_LOG) }
    val contactsOn = remember(tick) { Capture.granted(ctx, Manifest.permission.READ_CONTACTS) }

    Column(Modifier.verticalScroll(rememberScrollState())) {
        if (!isStaff) {
            SectionTitle("Notice who texts you")
            Item("Incoming texts", "Who texted and when, from Messages notifications (SMS and RCS). Never the message. Group chats are ignored.",
                listenerOn) { ctx.startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
            Item("Calls", "Calls with people in Freeway Care (number, direction, time). Other calls are skipped.",
                callsOn) { perms.launch(Manifest.permission.READ_CALL_LOG) }
            Item("Contacts", "Matches a name in a text notification to the right person. Contacts are read on the phone and never uploaded.",
                contactsOn) { perms.launch(Manifest.permission.READ_CONTACTS) }
            Text("Texts you send straight from Messages aren't seen. Tap Replied ✓ on a waiting card to clear it.",
                modifier = Modifier.padding(16.dp))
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
