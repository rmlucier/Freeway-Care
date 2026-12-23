package church.freeway.care.ui

import android.Manifest
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.biometric.BiometricManager
import androidx.compose.foundation.background
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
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
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.core.app.NotificationManagerCompat
import androidx.lifecycle.compose.LifecycleResumeEffect
import church.freeway.care.capture.Capture
import church.freeway.care.data.FamilyRepo
import church.freeway.care.data.OrientationRepo
import kotlinx.coroutines.launch

/** §13b: one thing per screen, Next lights up only once the step is actually done, progress is saved. */
private val TITLES = listOf("", "What this app is for", "You send every text", "Sign in", "Lock your notes", "Notice replies",
    "Calls and reminders", "Your day off", "Sound like you", "Does this sound like you?", "Today", "Quick note",
    "The Care tab", "When people don't reply", "When it's serious", "Connect Claude", "You're ready")

/** Practice people (app-only, never stored). */
private val PRACTICE = listOf(
    Triple("Practice Pete", "It's been 3 weeks", "Pete, I was thinking about you this morning. How did the new job start?"),
    Triple("Practice Paula", "Birthday Friday", "Paula, happy early birthday! Any plans for the weekend?"),
    Triple("Practice Sam", "New, visited Sunday", "Sam, it was great meeting you Sunday. What brought you our way?"))

@Composable
fun OrientationScreen(startStep: Int, role: String?, welcomeBack: Boolean, onFinished: () -> Unit) {
    val ctx = LocalContext.current
    val repo = remember { OrientationRepo(ctx) }
    val scope = rememberCoroutineScope()
    var step by remember { mutableIntStateOf(startStep.coerceIn(1, 16)) }
    var done by remember { mutableStateOf(false) }          // this step is actually done
    var stuck by remember { mutableStateOf(false) }
    var showWelcome by remember { mutableStateOf(welcomeBack && startStep > 1) }
    var tick by remember { mutableIntStateOf(0) }
    LifecycleResumeEffect(Unit) { tick++; onPauseOrDispose { } }
    val family = role == "children_pastor" || role == "youth_pastor"

    StatusBarIcons(lightIcons = isSystemInDarkTheme())
    // Edge-to-edge: the banner colour fills behind the status bar, its text sits below it; buttons stay above the keyboard.
    Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Bottom))) {
        Text("Practice mode. Nothing is being sent.", color = MaterialTheme.colorScheme.onTertiaryContainer,
            modifier = Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.tertiaryContainer)
                .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top)).padding(12.dp))
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(24.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("Step $step of 16", style = MaterialTheme.typography.labelLarge)
            Text(TITLES[step], style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
            StepBody(step, tick, family, repo, onDone = { done = it })
        }
        Row(Modifier.fillMaxWidth().padding(16.dp), horizontalArrangement = Arrangement.SpaceBetween) {
            TextButton(onClick = { stuck = true }) { Text("I'm stuck") }
            Button(enabled = done, onClick = {
                scope.launch {
                    runCatching {
                        if (step == 16) { repo.finish(); onFinished() }
                        else { repo.setStep(step + 1); step += 1; done = false }
                    }.onFailure { android.widget.Toast.makeText(ctx, "Couldn't save. Check your connection.", android.widget.Toast.LENGTH_LONG).show() }
                }
            }) { Text(if (step == 16) "Start" else "Next") }
        }
    }
    if (showWelcome) AlertDialog(onDismissRequest = { showWelcome = false },
        title = { Text("Welcome back") }, text = { Text("You were on step $step of 16, ${TITLES[step].lowercase()}.") },
        confirmButton = { TextButton(onClick = { showWelcome = false }) { Text("Keep going") } })
    if (stuck) StuckDialog(step, repo, onClose = { stuck = false })
}

@Composable
private fun StuckDialog(step: Int, repo: OrientationRepo, onClose: () -> Unit) {
    val ctx = LocalContext.current
    var phone by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) { phone = runCatching { repo.helpPhone() }.getOrNull() }
    AlertDialog(onDismissRequest = onClose, title = { Text("Stuck on step $step?") },
        text = { Text("That's okay. Nothing is broken and your progress is saved. Text Roy and he'll help.") },
        confirmButton = {
            TextButton(enabled = phone != null, onClick = {
                // Opens Messages with the text filled in. You press send. (Allowed in practice mode: it's a real help text.)
                ctx.startActivity(Intent(Intent.ACTION_SENDTO, Uri.parse("smsto:$phone"))
                    .putExtra("sms_body", "I'm stuck on step $step, ${TITLES[step].lowercase()}.")
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                onClose()
            }) { Text("Text Roy") }
        },
        dismissButton = { TextButton(onClick = onClose) { Text("Close") } })
}

@Composable
private fun Say(text: String) = Text(text, style = MaterialTheme.typography.bodyLarge)

@Composable
private fun StepBody(step: Int, tick: Int, family: Boolean, repo: OrientationRepo, onDone: (Boolean) -> Unit) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val perms = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { }
    when (step) {
        1 -> { Say("This app helps you remember people and reminds you who to reach out to."); Say("You do the caring. It does the remembering."); Ready(onDone, true) }
        2 -> { Say("Every text comes from your phone and you approve it."); Say("Nothing is ever sent without you."); Ready(onDone, true) }
        3 -> {
            var must by remember { mutableStateOf(repo.mustSetPassword()) }
            if (!must) { Say("You're signed in."); Ready(onDone, true) } else {
                Ready(onDone, false)
                Say("Choose your own password. You'll use it to sign in from now on.")
                var pw by remember { mutableStateOf("") }
                var err by remember { mutableStateOf<String?>(null) }
                OutlinedTextField(pw, { pw = it }, label = { Text("New password (8 or more)") }, singleLine = true,
                    visualTransformation = PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password), modifier = Modifier.fillMaxWidth())
                err?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                Button(enabled = pw.length >= 8, onClick = { scope.launch {
                    runCatching { repo.setPassword(pw) }.onSuccess { pw = ""; must = false }.onFailure { err = "That didn't save. Try again." }
                } }) { Text("Save password") }
            }
        }
        4 -> {
            val ok = remember(tick) { BiometricManager.from(ctx).canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_WEAK or
                BiometricManager.Authenticators.DEVICE_CREDENTIAL) == BiometricManager.BIOMETRIC_SUCCESS }
            Say("Turn on fingerprint or face unlock. Your notes stay locked if someone picks up your phone.")
            if (ok) Text("✓ It's on.") else OutlinedButton(onClick = {
                val i = if (Build.VERSION.SDK_INT >= 30) Intent(Settings.ACTION_BIOMETRIC_ENROLL) else Intent(Settings.ACTION_SECURITY_SETTINGS)
                ctx.startActivity(i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }) { Text("Open settings for me") }
            Ready(onDone, ok)
        }
        5 -> {
            val ok = remember(tick) { NotificationManagerCompat.getEnabledListenerPackages(ctx).contains(ctx.packageName) }
            Say("Turn on notification access so the app knows who texted you back.")
            Say("It also checks for words like hospital, hurt or died, right on your phone, so nobody's hard news gets missed.")
            Say("It keeps the name, the time and the topic. Never the words.")
            if (ok) Text("✓ It's on.") else OutlinedButton(onClick = {
                ctx.startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }) { Text("Open settings for me") }
            Ready(onDone, ok)
        }
        6 -> {
            val calls = remember(tick) { Capture.granted(ctx, Manifest.permission.READ_CALL_LOG) }
            val notes = remember(tick) { Build.VERSION.SDK_INT < 33 || Capture.granted(ctx, Manifest.permission.POST_NOTIFICATIONS) }
            if (!calls) {
                Say("Allow calls, so calls with your people count as a conversation. Other calls are skipped.")
                OutlinedButton(onClick = { perms.launch(Manifest.permission.READ_CALL_LOG) }) { Text("Allow calls") }
            } else if (!notes) {
                Say("Allow notifications, so the app can remind you in the morning.")
                OutlinedButton(onClick = { if (Build.VERSION.SDK_INT >= 33) perms.launch(Manifest.permission.POST_NOTIFICATIONS) }) { Text("Allow notifications") }
            } else {
                Text("✓ Both on.")
                Card { Text("Tip: text from the app's Text button so it remembers. If you text straight from Messages, tap Talked ✓ on the card.",
                    modifier = Modifier.padding(16.dp)) }
            }
            Ready(onDone, calls && notes)
        }
        7 -> {
            Say("Pick your day off. The app goes quiet that day.")
            RestSettings()
            if (family) {
                var chosen by remember { mutableStateOf(false) }
                var ask by remember { mutableStateOf(false) }
                Spacer(Modifier.height(8.dp))
                OutlinedButton(onClick = { ask = true }) { Text(if (chosen) "✓ Family rhythm set" else "How often to connect with each family") }
                if (ask) RhythmChooser(onChosen = { d -> scope.launch { runCatching { FamilyRepo(ctx).setRhythm(d) }.onSuccess { chosen = true }; ask = false } },
                    onDismiss = { ask = false })
                Ready(onDone, chosen)
            } else Ready(onDone, true)
        }
        8 -> VoiceSamplesStep(repo, onDone)
        9 -> {
            var samples by remember { mutableStateOf<List<String>>(emptyList()) }
            LaunchedEffect(Unit) { samples = runCatching { repo.voiceSamples() }.getOrDefault(emptyList()) }
            var notQuite by remember { mutableStateOf(false) }
            var change by remember { mutableStateOf("") }
            var saved by remember { mutableStateOf(false) }
            Say("Here's how a draft could sound, built from what you pasted:")
            Card { Text(sampleDraft(samples), modifier = Modifier.padding(16.dp)) }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(onClick = { saved = true; notQuite = false }) { Text("Yes") }
                OutlinedButton(onClick = { notQuite = true }) { Text("Not quite") }
            }
            if (notQuite) {
                OutlinedTextField(change, { change = it }, label = { Text("What would you change?") }, modifier = Modifier.fillMaxWidth())
                Button(enabled = change.isNotBlank(), onClick = { scope.launch {
                    runCatching { repo.saveVoiceSamples(samples, myChurch(ctx) ?: return@launch, change.trim()) }.onSuccess { saved = true; notQuite = false }
                } }) { Text("Save") }
            }
            if (saved) Text("✓ Got it. Drafts will learn from this.")
            Ready(onDone, saved)
        }
        10 -> {
            var tapped by remember { mutableStateOf(false) }
            var draft by remember { mutableStateOf<String?>(null) }
            Say("These are practice people. Tap Text on Pete.")
            PRACTICE.forEach { (name, why, opener) ->
                Card(Modifier.fillMaxWidth()) { Row(Modifier.padding(12.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                    Column(Modifier.weight(1f)) { Text(name, fontWeight = FontWeight.Bold); Text(why) }
                    TextButton(onClick = { draft = opener; if (name.endsWith("Pete")) tapped = true }) { Text("Text") }
                } }
            }
            if (tapped) Say("That's your whole morning: three of these.")
            draft?.let { d -> AlertDialog(onDismissRequest = { draft = null }, title = { Text("Practice. Nothing is sent.") },
                text = { Text("Messages would open with this, and you'd change anything you want and press send:\n\n$d") },
                confirmButton = { TextButton(onClick = { draft = null }) { Text("OK") } }) }
            Ready(onDone, tapped)
        }
        11 -> {
            var note by remember { mutableStateOf("") }
            var saved by remember { mutableStateOf(false) }
            Say("The + Note button is for anything you learn. Say one thing you learned about Pete.")
            OutlinedTextField(note, { note = it }, label = { Text("Pete told me…") }, modifier = Modifier.fillMaxWidth())
            Button(enabled = note.isNotBlank() && !saved, onClick = { saved = true }) { Text("Save note") }
            if (saved) Say("Claude will sort that into the right place. (This practice note was not kept.)")
            Ready(onDone, saved)
        }
        12 -> { Say("Prayer requests and private notes live in the Care tab."); Say("Only you can see them unless you choose to share. It asks for your fingerprint first."); Ready(onDone, true) }
        13 -> { Say("Silence is normal."); Say("The app won't have you send the same text twice. It'll suggest a new angle in about a week, and after a few tries, a call or a Sunday conversation instead."); Ready(onDone, true) }
        14 -> {
            Say("If someone needs more than a text, tell Roy or tell Claude \"Pete needs care\". They go to the top of Today with a Needs care flag.")
            Say("If someone might be in danger, follow the crisis steps: call 911 first, then Roy.")
            Say("If a child or vulnerable adult may be harmed, call Michigan Centralized Intake at 855-444-3911 and tell Roy. Clergy are mandated reporters in Michigan.")
            Ready(onDone, true)
        }
        15 -> {
            Say("Optional. You can do this later.")
            Say("Open Claude → Settings → Connectors → Add → paste your code from Roy.")
            Say("Test it: ask Claude \"Who's on my list today?\"")
            Ready(onDone, true)
        }
        else -> { Say("Practice mode turns off now."); Say("Your first real people will be here tomorrow morning."); Ready(onDone, true) }
    }
}

@Composable
private fun VoiceSamplesStep(repo: OrientationRepo, onDone: (Boolean) -> Unit) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var samples by remember { mutableStateOf<List<String>>(emptyList()) }
    var paste by remember { mutableStateOf("") }
    LaunchedEffect(Unit) { samples = runCatching { repo.voiceSamples() }.getOrDefault(emptyList()) }
    Say("Copy 20 or more of your own texts to people at church and paste them here. Put a blank line between texts.")
    Say("Good ones: checking in, encouraging, inviting, birthday texts. This is how drafts learn to sound like you.")
    Text("${samples.size} of 20", style = MaterialTheme.typography.titleLarge)
    OutlinedTextField(paste, { paste = it }, label = { Text("Paste texts here") }, minLines = 4, modifier = Modifier.fillMaxWidth())
    Button(enabled = paste.isNotBlank(), onClick = { scope.launch {
        val more = splitSamples(paste)
        val all = (samples + more).distinct()
        runCatching { repo.saveVoiceSamples(all, myChurch(ctx) ?: return@launch) }.onSuccess { samples = all; paste = "" }
    } }) { Text("Add") }
    Ready(onDone, samples.size >= 20)
}

/** One pasted block → separate texts (blank line between them). */
fun splitSamples(s: String): List<String> = s.split(Regex("\\n\\s*\\n")).map { it.trim() }.filter { it.length >= 8 }

/** A simple preview built from their own greeting and sign-off habits. Real drafts come from Claude. */
fun sampleDraft(samples: List<String>): String {
    val greet = samples.mapNotNull { Regex("^(Hey|Hi|Hello|Morning|Good morning)\\b", RegexOption.IGNORE_CASE).find(it)?.value }
        .groupingBy { it }.eachCount().maxByOrNull { it.value }?.key ?: "Hey"
    val emoji = samples.count { Regex("[\\x{1F300}-\\x{1FAFF}]").containsMatchIn(it) } > samples.size / 3
    return "$greet Pete, I was thinking about you this morning. How did the first week at the new job go?" + if (emoji) " 🙏" else ""
}

/** Mark the step done/not done after composition (never set state while composing). */
@Composable
private fun Ready(onDone: (Boolean) -> Unit, v: Boolean) = LaunchedEffect(v) { onDone(v) }
