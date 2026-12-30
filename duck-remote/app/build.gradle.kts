plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "com.duckremote.app"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.duckremote.app"
        minSdk = 26
        targetSdk = 35
        versionCode = 27
        versionName = "3.6"
    }
    buildTypes {
        release {
            isMinifyEnabled = false
            // Sideloaded only: signed with this computer's Android debug key.
            // Use a private release key before publishing to a store.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}

dependencies { testImplementation("junit:junit:4.13.2") }
