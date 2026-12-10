import java.util.Properties

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
    alias(libs.plugins.ksp)
}

// Supabase URL + publishable key: android/local.properties (git-ignored) > env vars (CI: repo variables).
// Only the publishable key belongs in the app. Never a secret or service_role key. Not committed.
fun props(path: String) = Properties().apply {
    val f = rootProject.file(path); if (f.exists()) f.inputStream().use { load(it) }
}
val local = props("local.properties")
fun cfg(key: String) = (local.getProperty(key) ?: System.getenv(key)?.takeIf { it.isNotBlank() } ?: "").replace("\"", "")

android {
    namespace = "church.freeway.care"
    compileSdk = 35
    defaultConfig {
        applicationId = "church.freeway.care"
        minSdk = 29
        targetSdk = 35
        // CI (ops/publish-app.sh) stamps each release; the in-app updater compares versionCode.
        versionCode = System.getenv("APP_VERSION_CODE")?.toIntOrNull() ?: 1
        versionName = "0.1.$versionCode"
        buildConfigField("String", "SUPABASE_URL", "\"${cfg("SUPABASE_URL")}\"")
        buildConfigField("String", "SUPABASE_ANON_KEY", "\"${cfg("SUPABASE_ANON_KEY")}\"")
    }
    signingConfigs {
        // One permanent key so each new APK installs as an update over the last (kept by ops/publish-app.sh).
        // Builds without it (PRs, local) fall back to the debug key.
        create("release") {
            val path = System.getenv("FREEWAY_KEYSTORE_PATH")
            if (path != null && file(path).exists()) {
                storeFile = file(path)
                storePassword = System.getenv("FREEWAY_KEYSTORE_PASSWORD")
                keyAlias = "freeway"
                keyPassword = System.getenv("FREEWAY_KEYSTORE_PASSWORD")
            } else {
                initWith(getByName("debug"))
            }
        }
    }
    buildTypes {
        release { isMinifyEnabled = false; signingConfig = signingConfigs.getByName("release") }
    }
    buildFeatures { compose = true; buildConfig = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}

ksp { arg("room.schemaLocation", "$projectDir/schemas") }

dependencies {
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.navigation.compose)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.androidx.lifecycle.process)
    implementation(platform(libs.compose.bom))
    implementation(libs.compose.ui)
    implementation(libs.compose.material3)
    implementation(libs.compose.icons)
    implementation(libs.compose.tooling.preview)
    implementation(libs.room.runtime)
    implementation(libs.room.ktx)
    ksp(libs.room.compiler)
    implementation(libs.work.runtime)
    implementation(libs.biometric)
    implementation(libs.fragment)
    implementation(platform(libs.supabase.bom))
    implementation(libs.supabase.auth)
    implementation(libs.supabase.postgrest)
    implementation(libs.ktor.okhttp)
    implementation(libs.serialization.json)
    implementation(libs.coil.compose)
    testImplementation(libs.junit)
}
