import org.jetbrains.kotlin.gradle.dsl.JvmTarget

// Leaf Compose UI shared by the Android app and the Windows desktop app: design system, markdown, chat entries, diffs, tool
// cards, usage charts. Screens (phone layout vs desktop columns) stay in :app and :desktop. Strings live in composeResources
// (values + values-zh-rCN), so a moved component brings its wording with it.
plugins {
    alias(libs.plugins.kotlin.multiplatform)
    alias(libs.plugins.android.kotlin.multiplatform.library)
    alias(libs.plugins.compose.multiplatform)
    alias(libs.plugins.kotlin.compose)
}

kotlin {
    jvmToolchain(17)

    android {
        namespace = "dev.leash.personal.sharedui"
        compileSdk = 37
        minSdk = 29
        compilerOptions {
            jvmTarget.set(JvmTarget.JVM_17)
        }
        androidResources {
            enable = true
        }
        withHostTest {}
    }

    jvm {
        compilerOptions {
            jvmTarget.set(JvmTarget.JVM_17)
        }
    }

    sourceSets {
        commonMain.dependencies {
            api(project(":shared"))
            api(libs.cmp.runtime)
            api(libs.cmp.foundation)
            api(libs.cmp.ui)
            api(libs.cmp.material3)
            api(libs.cmp.resources)
            api(libs.cmp.icons.extended)
            api(libs.haze)
            api(libs.haze.blur)
            api(libs.haze.glass)
        }
        commonTest.dependencies {
            implementation(libs.kotlin.test)
        }
    }
}

compose.resources {
    publicResClass = true
    packageOfResClass = "dev.leash.personal.ui.res"
    generateResClass = always
}
