import org.jetbrains.compose.desktop.application.dsl.TargetFormat

// Leash for Windows: Compose Desktop on the JVM, laid out like the Mac app (ios/LeashMac). Logic comes from :shared, leaf UI
// from :sharedUi; this module holds the desktop screens and the Windows platform pieces only.
plugins {
    alias(libs.plugins.kotlin.jvm)
    alias(libs.plugins.compose.multiplatform)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

kotlin {
    jvmToolchain(17)
}

dependencies {
    implementation(project(":shared"))
    implementation(project(":sharedUi"))
    implementation(compose.desktop.currentOs)
    implementation(libs.kotlinx.coroutines.swing)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.okhttp)
    implementation(libs.jna)
    implementation(libs.jna.platform)

    testImplementation(libs.kotlin.test)
    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)
}

compose.desktop {
    application {
        mainClass = "dev.leash.personal.desktop.MainKt"
        nativeDistributions {
            targetFormats(TargetFormat.Msi)
            packageName = "Leash"
            packageVersion = "1.0.0"
            windows {
                menuGroup = "Leash"
                upgradeUuid = "6f6c2a0e-6b1f-4a57-9d43-2f3c6c1e5a11"
            }
        }
    }
}

// Off-screen screenshots of the desktop screens on the demo bridge (light/dark, en/zh) into build/screens/*.png. The renderer
// lives in src/test (not shipped); screens are listed in its ScreenRegistry. -Pscreens=a,b renders only those.
tasks.register<JavaExec>("renderScreens") {
    group = "verification"
    description = "Renders the registered desktop screens to build/screens/*.png."
    val test = sourceSets["test"]
    dependsOn(test.classesTaskName)
    classpath = test.runtimeClasspath
    mainClass.set("dev.leash.personal.desktop.screens.RenderScreensKt")
    val out = layout.buildDirectory.dir("screens")
    outputs.dir(out)
    outputs.upToDateWhen { false }
    systemProperty("java.awt.headless", "true")
    javaLauncher.set(javaToolchains.launcherFor { languageVersion.set(JavaLanguageVersion.of(17)) })
    val only = providers.gradleProperty("screens").orElse("")
    argumentProviders.add(CommandLineArgumentProvider { listOf(out.get().asFile.absolutePath, only.get()) })
}

// `./gradlew testDebugUnitTest` from android/ runs every module's unit tests: include the desktop's.
tasks.register("testDebugUnitTest") {
    group = "verification"
    description = "Runs the desktop JVM unit tests (alias of test)."
    dependsOn("test")
}

compose.resources {
    packageOfResClass = "dev.leash.personal.desktop.res"
    generateResClass = always
}
