package church.freeway.care

import android.content.Intent
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.ProcessLifecycleOwner
import church.freeway.care.auth.AppLock
import church.freeway.care.ui.FreewayCareRoot
import io.github.jan.supabase.auth.handleDeeplinks

class MainActivity : FragmentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Pastoral data: no screenshots, no preview in the recent-apps switcher.
        window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)
        ProcessLifecycleOwner.get().lifecycle.addObserver(AppLock)
        handle(intent)
        // Draw under the system bars; each screen picks light or dark status-bar icons (see StatusBarIcons).
        enableEdgeToEdge()
        setContent { FreewayCareRoot(onUnlock = { AppLock.prompt(this) }) }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handle(intent)
    }

    private fun handle(intent: Intent?) {
        // Password-reset email link (church.freeway.care://reset#access_token=…): sign in, then ask for a new password.
        if (intent?.data?.scheme == "church.freeway.care") {
            app.supabase.handleDeeplinks(intent) { church.freeway.care.ui.LaunchRequest.setPassword.value = true }
        }
        when (val open = intent?.getStringExtra(EXTRA_OPEN)) {
            null -> {}
            "note" -> church.freeway.care.ui.LaunchRequest.openNote.value = true
            else -> church.freeway.care.ui.LaunchRequest.route.value = open   // today | checkin | person:<id>
        }
        // Shared from Messages: only "a conversation happened". The shared text is never read.
        if (intent?.action == Intent.ACTION_SEND) church.freeway.care.ui.LaunchRequest.share.value = true
    }

    companion object { const val EXTRA_OPEN = "open" }
}
