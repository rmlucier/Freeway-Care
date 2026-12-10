package church.freeway.care.auth

import android.content.Context
import android.content.SharedPreferences
import android.os.Build
import android.os.SystemClock
import android.provider.Settings
import androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_STRONG
import androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_WEAK
import androidx.biometric.BiometricManager.Authenticators.DEVICE_CREDENTIAL
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/** When the app has been away long enough that it must ask for fingerprint/face/PIN again (SPEC §6). */
object LockLogic {
    /** -1 = it was already locked (or never unlocked) when it left the screen. */
    const val NONE = -1L

    fun shouldLock(awayAt: Long, awayBoot: Int, now: Long, boot: Int, timeoutMin: Int): Boolean =
        awayAt == NONE || timeoutMin <= 0 || boot != awayBoot || now < awayAt || now - awayAt >= timeoutMin * 60_000L
}

/**
 * The app locks after it has been off the screen for the chosen time (default 15 minutes; "Immediately" restores
 * the old lock-on-every-background). It opens only with fingerprint/face or the phone's PIN.
 * Unlocking also opens the Care tab and Prayer for that session, so there's one prompt, not three.
 * The clock is elapsedRealtime + boot count, so changing the phone's time or rebooting can't skip the lock.
 */
object AppLock : DefaultLifecycleObserver {
    val OPTIONS = listOf(0 to "Immediately", 5 to "After 5 minutes", 15 to "After 15 minutes", 60 to "After 1 hour")
    const val DEFAULT_MIN = 15

    private var prefs: SharedPreferences? = null
    private val _locked = MutableStateFlow(true)
    val locked: StateFlow<Boolean> = _locked
    private val _timeout = MutableStateFlow(DEFAULT_MIN)
    val timeoutMin: StateFlow<Int> = _timeout

    /** Call from Application.onCreate. A cold start inside the window (Android killed the app in the background) stays unlocked. */
    fun init(ctx: Context) {
        val p = ctx.getSharedPreferences("app_lock", Context.MODE_PRIVATE)
        prefs = p
        _timeout.value = p.getInt("timeout_min", DEFAULT_MIN)
        _locked.value = LockLogic.shouldLock(p.getLong("away_at", LockLogic.NONE), p.getInt("away_boot", -1),
            SystemClock.elapsedRealtime(), bootCount(ctx), _timeout.value)
        appCtx = ctx.applicationContext
    }

    private var appCtx: Context? = null
    private fun bootCount(ctx: Context?): Int =
        ctx?.let { runCatching { Settings.Global.getInt(it.contentResolver, Settings.Global.BOOT_COUNT) }.getOrNull() } ?: -1

    fun setTimeout(min: Int) {
        _timeout.value = min
        prefs?.edit()?.putInt("timeout_min", min)?.apply()
    }

    override fun onStop(owner: LifecycleOwner) {
        val away = if (_locked.value) LockLogic.NONE else SystemClock.elapsedRealtime()
        prefs?.edit()?.putLong("away_at", away)?.putInt("away_boot", bootCount(appCtx))?.apply()
        if (_timeout.value <= 0) _locked.value = true
    }

    override fun onStart(owner: LifecycleOwner) {
        if (_locked.value) return
        val p = prefs ?: return
        if (LockLogic.shouldLock(p.getLong("away_at", LockLogic.NONE), p.getInt("away_boot", -1),
                SystemClock.elapsedRealtime(), bootCount(appCtx), _timeout.value)) _locked.value = true
    }

    /** Typing the password just now is proof enough; don't ask for a fingerprint on top. */
    fun unlockAfterSignIn() { _locked.value = false }

    // API 29 can't combine STRONG with DEVICE_CREDENTIAL; WEAK + credential is the supported pair there.
    private val authenticators = if (Build.VERSION.SDK_INT >= 30) BIOMETRIC_STRONG or DEVICE_CREDENTIAL else BIOMETRIC_WEAK or DEVICE_CREDENTIAL

    fun prompt(activity: FragmentActivity) {
        val prompt = BiometricPrompt(activity, ContextCompat.getMainExecutor(activity),
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) { _locked.value = false }
            })
        prompt.authenticate(BiometricPrompt.PromptInfo.Builder()
            .setTitle("Unlock Freeway Care")
            .setAllowedAuthenticators(authenticators)
            .build())
    }
}
