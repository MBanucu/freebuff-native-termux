plugins {
    alias(libs.plugins.android.application)
}

android {
    namespace = "io.github.mbanucu.freebuffnative"
    compileSdk = libs.versions.compileSdk.get().toInt()

    defaultConfig {
        applicationId = "io.github.mbanucu.freebuffnative"
        minSdk = libs.versions.minSdk.get().toInt()
        targetSdk = libs.versions.targetSdk.get().toInt()
        // fastlane/metadata/android/en-US/changelogs/<versionCode>.txt must match.
        versionCode = libs.versions.appVersionCode.get().toInt()
        versionName = libs.versions.appVersionName.get()
        // Test-only: the instrumentation test drives the UI through accessibility.
        // The runner connects UiAutomation without suppressing screenstream's
        // accessibility recorder, so the per-test marks and frames survive.
        testInstrumentationRunner =
            "io.github.mbanucu.freebuffnative.ScreenstreamTestRunner"
    }

    buildTypes {
        release {
            isMinifyEnabled = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    // The shipped app depends only on the Termux RUN_COMMAND integration
    // modules: no AndroidX, no analytics, no networking.  Everything below is
    // either those two libraries or test-only and never enters the APK.
    lint {
        abortOnError = true
        warningsAsErrors = false
    }
}

dependencies {
    implementation(libs.termux.run.command)
    implementation(libs.termux.result)

    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.androidx.test.rules)
    androidTestImplementation(libs.androidx.test.ext.junit)
    androidTestImplementation(libs.androidx.test.uiautomator)
}
