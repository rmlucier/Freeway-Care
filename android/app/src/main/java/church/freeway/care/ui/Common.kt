package church.freeway.care.ui

import androidx.compose.foundation.background
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.layout.size
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.net.Uri
import androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_WEAK
import androidx.biometric.BiometricManager.Authenticators.DEVICE_CREDENTIAL
import androidx.biometric.BiometricPrompt
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity

@Composable
fun Centered(content: @Composable () -> Unit) =
    Column(Modifier.fillMaxSize().padding(24.dp), verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally) { content() }

@Composable
fun SectionTitle(text: String) =
    Text(text, style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary,
        modifier = Modifier.padding(start = 16.dp, top = 16.dp, bottom = 4.dp))

fun Context.activity(): FragmentActivity? = when (this) {
    is FragmentActivity -> this
    is ContextWrapper -> baseContext.activity()
    else -> null
}

/** Ask for fingerprint/face/PIN before showing something sensitive (Care tab). */
fun Context.withBiometric(title: String, onOk: () -> Unit) {
    val act = activity() ?: return
    BiometricPrompt(act, ContextCompat.getMainExecutor(act), object : BiometricPrompt.AuthenticationCallback() {
        override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) = onOk()
    }).authenticate(BiometricPrompt.PromptInfo.Builder().setTitle(title)
        .setAllowedAuthenticators(BIOMETRIC_WEAK or DEVICE_CREDENTIAL).build())
}

/**
 * Prayer and the Care tab. The app lock already asked for fingerprint/face, so they open straight away.
 * In strict mode (lock "Immediately") they ask again every time, as before (§6).
 */
@Composable
fun SensitiveGate(blurb: String, promptTitle: String, content: @Composable () -> Unit) {
    val ctx = androidx.compose.ui.platform.LocalContext.current
    val strict = church.freeway.care.auth.AppLock.timeoutMin.collectAsState().value <= 0
    var unlocked by remember { mutableStateOf(false) }
    if (!strict || unlocked) return content()
    Centered {
        Text(blurb)
        androidx.compose.material3.Button(onClick = { ctx.withBiometric(promptTitle) { unlocked = true } },
            modifier = Modifier.padding(top = 12.dp)) { Text("Unlock") }
    }
}

/** Open Google Messages (or the default SMS app) to this person with the opener prefilled. The pastor sends it. */
fun Context.openText(phone: String, body: String?) {
    if (church.freeway.care.data.PracticeMode.on.value) {
        android.widget.Toast.makeText(this, "Practice mode. Nothing is being sent.", android.widget.Toast.LENGTH_LONG).show()
        return
    }
    val i = Intent(Intent.ACTION_SENDTO, Uri.parse("smsto:$phone"))
    if (!body.isNullOrBlank()) i.putExtra("sms_body", body)
    startActivity(i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
}

/** Open the dialer with the number filled in. The pastor presses call. */
fun Context.openDialer(phone: String) =
    startActivity(Intent(Intent.ACTION_DIAL, Uri.parse("tel:$phone")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))

fun shortDate(iso: String?): String = iso?.take(10) ?: ""


/** PCO profile photo (public PCO avatar URL), or initials when there isn't one. */
@androidx.compose.runtime.Composable
fun Avatar(url: String?, name: String, size: Int = 40, modifier: Modifier = Modifier) {
    val m = modifier.size(size.dp).clip(androidx.compose.foundation.shape.CircleShape)
    if (url != null) coil.compose.AsyncImage(model = url, contentDescription = null, modifier = m,
        contentScale = androidx.compose.ui.layout.ContentScale.Crop)
    else androidx.compose.foundation.layout.Box(m.background(androidx.compose.material3.MaterialTheme.colorScheme.primaryContainer),
        contentAlignment = androidx.compose.ui.Alignment.Center) {
        androidx.compose.material3.Text(name.split(" ").mapNotNull { it.firstOrNull()?.uppercase() }.take(2).joinToString(""),
            color = androidx.compose.material3.MaterialTheme.colorScheme.onPrimaryContainer,
            style = if (size >= 56) androidx.compose.material3.MaterialTheme.typography.titleLarge else androidx.compose.material3.MaterialTheme.typography.labelLarge)
    }
}
