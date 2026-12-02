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

    // Reproducible builds.  AGP otherwise embeds a dependency metadata blob that
    // carries the absolute build path, and generates BuildConfig.java from the
    // build environment; neither adds anything the app uses.  With both off, two
    // clean builds of the same commit produce byte-identical APKs.
    dependenciesInfo {
        includeInApk = false
        includeInBundle = false
    }

    buildFeatures {
        buildConfig = false
    }

    // The shipped app depends only on the shared setup framework and the
    // native accessible terminal view it draws with.  The framework brings
    // the Termux RUN_COMMAND integration transitively.  No AndroidX in the
    // APK, no analytics.  INTERNET is only for the framework's loopback output
    // socket; nothing leaves the device.  Everything below is either one of
    // those libraries or test-only and never enters the APK.
    lint {
        abortOnError = true
        warningsAsErrors = false
    }
}

dependencies {
    implementation(libs.android.accessible.terminal)
    implementation(libs.termux.setup.framework)

    // Device-free recipe validation; never packaged.
    testImplementation(libs.junit)

    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.androidx.test.rules)
    androidTestImplementation(libs.androidx.test.ext.junit)
    androidTestImplementation(libs.androidx.test.uiautomator)
}
