import org.jetbrains.kotlin.gradle.ExperimentalKotlinGradlePluginApi
import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import org.jetbrains.kotlin.gradle.plugin.KotlinPlatformType

plugins {
    alias(libs.plugins.kotlin.multiplatform)
    alias(libs.plugins.android.kotlin.multiplatform.library)
    // the bridge's wire types (core/protocol/BridgeProtocol.kt, generated from bridge-rs/src/protocol)
    alias(libs.plugins.kotlin.serialization)
}

kotlin {
    jvmToolchain(17)

    compilerOptions {
        freeCompilerArgs.add("-Xexpect-actual-classes")
    }

    android {
        namespace = "dev.leash.personal.shared"
        compileSdk = 37
        minSdk = 29
        compilerOptions {
            jvmTarget.set(JvmTarget.JVM_17)
        }
        withHostTest {}
    }

    jvm {
        compilerOptions {
            jvmTarget.set(JvmTarget.JVM_17)
        }
    }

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
            api(libs.kotlinx.coroutines.core)
            api(libs.kotlinx.serialization.json)
        }
        commonTest.dependencies {
            implementation(libs.kotlin.test)
            implementation(libs.kotlinx.coroutines.test)
        }
        val jvmSharedMain by getting {
            dependencies {
                api(libs.okhttp)
            }
        }
        val jvmSharedTest by getting {
            dependencies {
                implementation(libs.junit)
                implementation(libs.okhttp.mockwebserver)
            }
        }
    }
}

// FixtureParityTest and ProtocolFixturesTest read the shared golden fixtures (repo-root fixtures/):
// an edited fixture must rerun the unit tests, not leave them up to date.
tasks.withType<Test>().configureEach {
    inputs.files(rootProject.fileTree("../fixtures"))
        .withPropertyName("sharedFixtures")
        .withPathSensitivity(PathSensitivity.RELATIVE)
}

// Keep `./gradlew testDebugUnitTest` from android/ executing shared Android-host and Desktop-JVM suites too.
tasks.register("testDebugUnitTest") {
    group = "verification"
    description = "Runs shared KMP unit tests on both Android host and Desktop JVM targets."
    dependsOn("testAndroidHostTest", "jvmTest")
}
