package church.freeway.care.update

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.core.content.FileProvider
import church.freeway.care.BuildConfig
import church.freeway.care.app
import io.github.jan.supabase.auth.auth
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL

/**
 * In-app updates (same idea as Block Scheduling): the deploy publishes each signed APK to a private
 * storage bucket that only signed-in app users can read. The app compares version codes, downloads
 * the APK, and hands it to Android's installer ("Update this app?"). Every build uses the same key.
 */
object Updater {
    data class Info(val versionCode: Int, val versionName: String, val size: Long)

    private const val BASE = "/storage/v1/object/authenticated/app-releases"

    suspend fun check(context: Context): Info? = withContext(Dispatchers.IO) {
        val conn = open(context, "$BASE/version.json") ?: return@withContext null
        try {
            if (conn.responseCode != 200) return@withContext null      // nothing published yet, or offline
            val o = JSONObject(conn.inputStream.bufferedReader().use { it.readText() })
            Info(o.getInt("versionCode"), o.optString("versionName"), o.getLong("size"))
                .takeIf { it.versionCode > BuildConfig.VERSION_CODE }
        } finally { conn.disconnect() }
    }

    suspend fun download(context: Context, info: Info, progress: (Float) -> Unit): File = withContext(Dispatchers.IO) {
        val file = File(File(context.cacheDir, "updates").apply { mkdirs() }, "update.apk")
        val conn = open(context, "$BASE/app.apk") ?: error("Sign in again")
        try {
            if (conn.responseCode != 200) error("Download → ${conn.responseCode}")
            var got = 0L
            file.outputStream().use { out -> conn.inputStream.use { input ->
                val buf = ByteArray(64 * 1024)
                while (true) {
                    val r = input.read(buf); if (r < 0) break
                    out.write(buf, 0, r); got += r
                    progress((got.toFloat() / info.size).coerceIn(0f, 1f))
                }
            } }
        } finally { conn.disconnect() }
        if (file.length() != info.size) error("Download incomplete")
        file
    }

    /** Android asks once to allow installs from Freeway Care; until then this opens that setting. */
    fun canInstall(context: Context) = context.packageManager.canRequestPackageInstalls()

    fun openInstallPermission(context: Context) = context.startActivity(
        Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${context.packageName}"))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))

    /** Shows Android's own "Update this app?" prompt. */
    fun install(context: Context, apk: File) {
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", apk)
        context.startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(uri, "application/vnd.android.package-archive")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    private fun open(context: Context, path: String): HttpURLConnection? {
        val token = context.app.supabase.auth.currentSessionOrNull()?.accessToken ?: return null
        if (BuildConfig.SUPABASE_URL.isBlank()) return null
        return (URL(BuildConfig.SUPABASE_URL.trimEnd('/') + path).openConnection() as HttpURLConnection).apply {
            connectTimeout = 15_000; readTimeout = 60_000
            setRequestProperty("Authorization", "Bearer $token")
            setRequestProperty("apikey", BuildConfig.SUPABASE_ANON_KEY)
        }
    }
}
