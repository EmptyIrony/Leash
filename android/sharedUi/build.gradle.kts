import org.jetbrains.kotlin.gradle.ExperimentalKotlinGradlePluginApi
import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import org.jetbrains.kotlin.gradle.plugin.KotlinPlatformType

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

    compilerOptions {
        freeCompilerArgs.add("-Xexpect-actual-classes")
    }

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

    // jvmShared: code both targets run on a JVM (OkHttp, java.io), written once; like :shared.
    @OptIn(ExperimentalKotlinGradlePluginApi::class)
    applyDefaultHierarchyTemplate {
        common {
            group("jvmShared") {
                withCompilations {
                    it.target.platformType == KotlinPlatformType.jvm ||
                        it.target.platformType == KotlinPlatformType.androidJvm
                }
            }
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
        androidMain.dependencies {
            implementation(libs.androidx.core.ktx)
        }
        jvmMain.dependencies {
            // the desktop's PdfPages (Android has PdfRenderer)
            implementation(libs.pdfbox)
        }
        commonTest.dependencies {
            implementation(libs.kotlin.test)
        }
        jvmTest.dependencies {
            implementation(libs.junit)
            implementation(compose.desktop.currentOs)
        }
    }
}

compose.resources {
    publicResClass = true
    packageOfResClass = "dev.leash.personal.ui.res"
    generateResClass = always
}

// ChatRowsRenderTest draws a recorded stream from the shared golden fixtures (repo-root fixtures/chat): an edited fixture must
// rerun the tests, not leave them up to date.
tasks.withType<Test>().configureEach {
    inputs.files(rootProject.fileTree("../fixtures/chat"))
        .withPropertyName("sharedFixtures")
        .withPathSensitivity(PathSensitivity.RELATIVE)
}

// Keep `./gradlew testDebugUnitTest` from android/ running the sharedUi suites on both targets (like :shared).
tasks.register("testDebugUnitTest") {
    group = "verification"
    description = "Runs sharedUi unit tests on both Android host and Desktop JVM targets."
    dependsOn("testAndroidHostTest", "jvmTest")
}
