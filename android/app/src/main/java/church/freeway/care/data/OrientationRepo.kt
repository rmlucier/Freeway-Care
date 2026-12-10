package church.freeway.care.data

import android.content.Context
import church.freeway.care.BuildConfig
import church.freeway.care.app
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.put
import java.net.HttpURLConnection
import java.net.URL

/** Practice mode (§13b): on until the last orientation step. Nothing is sent while it is on. */
object PracticeMode {
    val on = MutableStateFlow(false)
}

data class OrientationState(val step: Int, val practice: Boolean, val done: Boolean, val role: String?,
                            val day1Tip: Boolean, val day7Check: Boolean, val dailyCount: Int)

data class LeaderPerson(val id: String, val name: String, val phone: String?, val doNotText: Boolean,
                        val bandLabel: String?, val band: String?, val reasons: List<String>, val daysSince: Int?)

class OrientationRepo(context: Context) {
    private val sb = context.app.supabase

    suspend fun state(): OrientationState {
        val o = sb.postgrest.rpc("orientation_state").decodeAs<JsonObject>()
        return OrientationState(o.s("step")?.toIntOrNull() ?: 1, o.b("practice_mode"), o.b("done"), o.s("role"),
            o.b("day1_tip"), o.b("day7_check"), o.s("daily_count")?.toIntOrNull() ?: 3).also { PracticeMode.on.value = it.practice }
    }
    suspend fun setStep(step: Int) { sb.postgrest.rpc("set_orientation_step", buildJsonObject { put("p_step", step) }) }
    suspend fun finish() { sb.postgrest.rpc("finish_orientation"); PracticeMode.on.value = false }
    suspend fun replay(step: Int = 1) { sb.postgrest.rpc("replay_orientation", buildJsonObject { put("p_step", step) }) }
    suspend fun tipSeen() { sb.postgrest.rpc("orientation_tip_seen") }
    suspend fun day7(answer: String): Int = sb.postgrest.rpc("orientation_day7", buildJsonObject { put("p_answer", answer) }).decodeAs()
    suspend fun overview(): List<JsonObject> = sb.postgrest.rpc("orientation_overview").decodeList()

    /** Admin's phone for "I'm stuck → Text Roy". */
    suspend fun helpPhone(): String? = sb.from("pastors").select { filter { eq("role", "admin"); eq("active", true) } }
        .decodeList<JsonObject>().firstOrNull()?.s("phone_e164")

    /** Invitees sign in with a one-time code and must choose their own password. */
    fun mustSetPassword(): Boolean =
        (sb.auth.currentUserOrNull()?.userMetadata?.get("must_set_password") as? JsonPrimitive)?.content == "true"
    suspend fun setPassword(pw: String) {
        sb.auth.updateUser { password = pw; data = buildJsonObject { put("must_set_password", false) } }
    }

    // Voice samples (§13b step 8): their own texts, kept in their own voice profile only.
    suspend fun voiceSamples(): List<String> {
        val me = sb.auth.currentUserOrNull()?.id ?: return emptyList()
        val row = sb.from("voice_profiles").select { filter { eq("pastor_id", me) } }.decodeList<JsonObject>().firstOrNull()
        return (row?.get("samples") as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.content } ?: emptyList()
    }
    suspend fun saveVoiceSamples(samples: List<String>, churchId: String, feedback: String? = null) {
        val me = sb.auth.currentUserOrNull()?.id ?: return
        sb.from("voice_profiles").upsert(buildJsonObject {
            put("pastor_id", me); put("church_id", churchId)
            put("samples", JsonArray(samples.map { JsonPrimitive(it) }))
            if (feedback != null) put("profile_md", "Pastor's note on drafts: $feedback")
        })
    }

    /** Admin: make the account and get the text to send. The admin taps send in Messages. */
    suspend fun invite(email: String, name: String, phone: String, gender: String, role: String): JsonObject = withContext(Dispatchers.IO) {
        val token = sb.auth.currentSessionOrNull()?.accessToken ?: error("Sign in again")
        val c = URL(BuildConfig.SUPABASE_URL.trimEnd('/') + "/functions/v1/invite").openConnection() as HttpURLConnection
        c.requestMethod = "POST"; c.doOutput = true; c.connectTimeout = 15000; c.readTimeout = 30000
        c.setRequestProperty("authorization", "Bearer $token")
        c.setRequestProperty("apikey", BuildConfig.SUPABASE_ANON_KEY)
        c.setRequestProperty("content-type", "application/json")
        val body = buildJsonObject { put("email", email); put("name", name); put("phone", phone); put("gender", gender); put("role", role) }
        c.outputStream.use { it.write(body.toString().toByteArray()) }
        val text = (if (c.responseCode < 400) c.inputStream else c.errorStream).bufferedReader().use { it.readText() }
        Json.parseToJsonElement(text).jsonObject
    }

    // Leaders (§4): only their assigned people.
    suspend fun leaderPeople(): List<LeaderPerson> = sb.postgrest.rpc("leader_my_people").decodeList<JsonObject>().map {
        LeaderPerson(it.s("person_id")!!, it.s("name") ?: "", it.s("phone"), it.b("do_not_text"), it.s("band_label"), it.s("band"),
            (it["reasons"] as? JsonArray)?.mapNotNull { r -> (r as? JsonPrimitive)?.content } ?: emptyList(), it.s("days_since")?.toIntOrNull())
    }
    suspend fun leaderPerson(id: String): JsonObject = sb.postgrest.rpc("leader_person", buildJsonObject { put("p", id) }).decodeAs()
    suspend fun leaderLogContact(id: String, channel: String, source: String) {
        sb.postgrest.rpc("leader_log_contact", buildJsonObject { put("p_person", id); put("p_channel", channel); put("p_source", source) })
    }
    suspend fun leaderAddPromise(id: String, text: String) {
        sb.postgrest.rpc("leader_add_promise", buildJsonObject { put("p_person", id); put("p_promise", text) })
    }
    suspend fun leaderFinishPromise(id: String, status: String) {
        sb.postgrest.rpc("leader_finish_promise", buildJsonObject { put("p_id", id); put("p_status", status) })
    }
}
