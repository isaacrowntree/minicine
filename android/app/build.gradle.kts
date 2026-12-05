plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}
android {
    namespace = "com.isaacrowntree.minicine"
    compileSdk = 37
    defaultConfig {
        applicationId = "com.isaacrowntree.minicine"
        minSdk = 26
        targetSdk = 35
        versionCode = 1
        versionName = "0.2.0"
        ndk { abiFilters += listOf("arm64-v8a") }      // phones (and Apple-silicon emulators); keeps mpv to one copy
    }
    buildFeatures { compose = true; buildConfig = true }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    buildTypes {
        // Signed with the debug key so `build.sh device` can install it without a keystore; not for a store.
        release { isMinifyEnabled = false; signingConfig = signingConfigs.getByName("debug") }
    }
}
dependencies {
    implementation(project(":core"))
    implementation(platform("androidx.compose:compose-bom:2025.11.01"))
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-core")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.activity:activity-compose:1.11.0")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.9.0")
    implementation("dev.jdtech.mpv:libmpv:1.1.0")                      // mpv itself, as on every other Minicine
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")     // scanning and drawing the pairing code
}
