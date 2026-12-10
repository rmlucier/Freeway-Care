package church.freeway.care

import android.app.Application
import church.freeway.care.data.AppDatabase
import church.freeway.care.sync.SyncScheduler
import io.github.jan.supabase.SupabaseClient
import io.github.jan.supabase.auth.Auth
import io.github.jan.supabase.createSupabaseClient
import io.github.jan.supabase.postgrest.Postgrest

class FreewayCareApp : Application() {
    lateinit var supabase: SupabaseClient
        private set
    val db: AppDatabase by lazy { AppDatabase.get(this) }

    override fun onCreate() {
        super.onCreate()
        church.freeway.care.auth.AppLock.init(this)
        supabase = createSupabaseClient(BuildConfig.SUPABASE_URL.ifBlank { "https://example.invalid" },
                                        BuildConfig.SUPABASE_ANON_KEY.ifBlank { "missing" }) {
            install(Auth) { scheme = "church.freeway.care"; host = "reset" }   // password-reset email link opens the app
            install(Postgrest)
        }
        SyncScheduler.schedulePeriodic(this)
        church.freeway.care.notify.NudgeWorker.schedule(this)
    }
}

val android.content.Context.app: FreewayCareApp get() = applicationContext as FreewayCareApp
