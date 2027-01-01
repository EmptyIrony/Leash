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

// The Windows installer's version, MAJOR.MINOR.BUILD (at most 255.255.65535; Compose refuses anything else). Releases pass
// their own number; test builds are 0.0.N and 0.1.N, below every release, so a release always replaces them. See
// "Installer" in PLAN.md. Two different builds must never share a version: Windows refuses to install the second one.
val installerVersion = providers.gradleProperty("leashInstallerVersion").orElse("0.0.1")

// How the installed app and `:desktop:run` start. Skiko asks for a full collection every 30 s in which the window drew, and that
// stops everything for 50 ms and more: here it is done beside the app, with stops of a few ms. The heap starts small and grows
// with what is in use; its end is far above what very long conversations, large diffs and the translation model need together
// (by itself Java would take a quarter of the computer's memory). Skia's textures stay within 128 MB instead of 256.
val appJvmArgs = listOf(
    "-XX:+ExplicitGCInvokesConcurrent",
    "-Xms96m",
    "-Xmx4g",
    "-XX:G1HeapRegionSize=4m",
    "-Dskiko.gpu.resourceCacheLimit=${128 * 1024 * 1024}",
    "-Djava.net.useSystemProxies=true",
)

compose.desktop {
    application {
        mainClass = "dev.leash.personal.desktop.MainKt"
        jvmArgs(*appJvmArgs.toTypedArray())
        nativeDistributions {
            targetFormats(TargetFormat.Msi)
            packageName = "Leash"
            packageVersion = installerVersion.get()
            vendor = "Leash"
            // The installed app has only these Java modules and what they require, on top of Compose's defaults (java.base,
            // java.desktop, java.logging, jdk.crypto.ec for TLS). A missing one fails only in the installed app, so CI compares
            // this list with what jdeps finds and tries the ones nothing refers to by name (installer/RuntimeProbe.java).
            modules(
                "java.instrument", // kotlinx-coroutines' debug agent class refers to it
                "java.net.http", // MCP servers over HTTP (DesktopLocalMcpManager)
                "jdk.accessibility", // screen readers, through the Java Access Bridge
                "jdk.charsets", // GB18030 and other encodings outside java.base (fonts, PDFs)
                "jdk.localedata", // Chinese weekdays and times; without it Java has English only
                "jdk.unsupported", // sun.misc.Unsafe (PDFBox), sun.misc.Signal (coroutines)
            )
            windows {
                iconFile.set(project.file("installer/leash.ico"))
                // %LOCALAPPDATA%\LeashApp, no administrator needed. Updating and uninstalling delete this whole folder, so it must
                // hold nothing else: the default, %LOCALAPPDATA%\Leash, is where install-bridge.ps1 puts the bridge (bin\). One
                // level only: jpackage writes no removal entry for a parent folder, which WiX rejects in a per-user installer.
                perUserInstall = true
                installationPath = "LeashApp"
                // no folder page either: a folder of the user's own would be deleted with the app
                dirChooser = false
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

// A real window off the screen that is used for minutes, to see what the app keeps and what it spends (src/test/.../soak):
// `:desktop:soak --args="leaks 20"` or `--args="cpu"`, into build/soak.
tasks.register<JavaExec>("soak") {
    group = "verification"
    description = "Measures memory over repeated use (leaks) or CPU and frames per state (cpu)."
    val test = sourceSets["test"]
    dependsOn(test.classesTaskName)
    classpath = test.runtimeClasspath
    mainClass.set("dev.leash.personal.desktop.soak.SoakMainKt")
    doFirst { jvmArgs(appJvmArgs + "-XX:NativeMemoryTracking=summary") }
    outputs.upToDateWhen { false }
    javaLauncher.set(javaToolchains.launcherFor { languageVersion.set(JavaLanguageVersion.of(17)) })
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
