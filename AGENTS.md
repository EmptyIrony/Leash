# Leash Agent Guidelines

## Required Verification

- **Apple (`ios/Leash`, `ios/LeashMac`, `ios/SharedDesign`)**:
  - Passing `node tools/lint-apple.mjs` is mandatory for any change under `ios/`. Follow its diagnostics until it exits `0`.
  - Run `./tools/run-apple-tests.sh --mac-only` (if present locally) or `xcodebuild test -project ios/Leash.xcodeproj -scheme LeashMac -configuration Debug -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO`, and verify the `Leash` iOS build compiles cleanly.
  - A Mac Debug build, which the tests run in, has the bundle ID `$(LEASH_BUNDLE_ID).debug` and with it its own preferences, files and Keychain items, never the installed app's; it refuses to start with another ID (`MacDebugData.swift`), and every test run empties its preferences.
- **Rust bridge (`bridge-rs/`)**:
  - Run `cargo test` in `bridge-rs/` (and `node scenarios/run.mjs` for protocol/hub changes).
- **Android, Windows & Kotlin Multiplatform (`android/shared`, `android/sharedUi`, `android/app`, `android/desktop`)**:
  - Run `./gradlew testDebugUnitTest` in `android/` on the Windows worker (runs `:shared` and `:sharedUi` tests on both targets, `:app:testDebugUnitTest` and `:desktop:test`), plus `:app:assembleDebug` and `:desktop:classes`. See `android/desktop/PLAN.md` for how to build there.
- **Protocol (`bridge-rs/src/protocol`, generated files, `fixtures/`)**:
  - Run `node tools/gen-protocol.mjs --check` and the protocol fixture tests on all three platforms.

## Architecture Rules

Leash has three implementations: the Rust bridge (`bridge-rs/`), the Apple apps (Swift; iOS and macOS share `ios/Leash/Core`) and the Kotlin Multiplatform client (`android/shared` core and `android/sharedUi` leaf Compose UI, both targeting Android + Desktop JVM, plus the Android app in `android/app` and the Windows app in `android/desktop`, laid out like the Mac app). Most features touch all three.

- **Ship together, no compatibility shims.** The bridge and the apps are always updated together: change a wire shape in the bridge and both apps in the same commit, with no legacy fallbacks. List any manual step (bridge restart, remote `bridge/remote/helper.mjs` update, app rebuilds) in the commit or report instead.
- **Fat bridge, thin clients.** Logic that does not depend on per-device state (the current time, unsaved slider drafts, live animation or scroll state, platform APIs) belongs in the bridge; the apps render what it sends.
- **Kinds, not text.** The bridge sends kinds and numbers, never user-facing sentences. The apps word them: `Localizable.xcstrings` (en + zh-Hans) on Apple; on Kotlin, `values` + `values-zh-rCN` Android resources in `android/app` and `composeResources/values` + `values-zh-rCN` in `android/sharedUi` and `android/desktop`. English from the bridge is for logs only.
- **Bridge protocol is generated.** Every bridge-owned message is a Rust type in `bridge-rs/src/protocol/` (serde + `typeshare`). The Swift and Kotlin copies (`ios/Leash/Core/Protocol/BridgeProtocol.swift`, `android/shared/src/commonMain/kotlin/dev/leash/personal/core/protocol/BridgeProtocol.kt`) are generated: never edit them by hand, and never hand-parse bridge-owned JSON (`j["x"]?.string`) in the apps.
  - To add or change a message: edit the Rust type (see "How to add a field" in `bridge-rs/src/protocol/mod.rs`), run `node tools/gen-protocol.mjs` (needs typeshare-cli 1.13.4), refresh the sample with `cd bridge-rs && LEASH_REGEN_FIXTURES=1 cargo test protocol::`, add the type to both apps' `ProtocolFixtures` tests, and handle it in the apps' `op` switch.
  - typeshare has limits: no 64-bit integers (use the `Count`/`Millis` aliases) and no data-carrying enums (use one struct per message).
  - The apps decode bridge-owned shapes strictly (`ProtocolError` on Apple, `Issue.ProtocolMismatch` on Android) and never fill in defaults. ACP content from agents (update content, prompts, agent results) stays loosely typed JSON beside the typed fields.
  - The streaming hot paths (the `update` op and `_meta.leash`) use hand-written strict readers. Tests hold them to the generated decoders, so keep both in sync.
- **Client parity is tested.** `fixtures/` holds shared golden data: `fixtures/protocol` samples that all three implementations round-trip, and `fixtures/chat` streams with expected `ChatStore` projections that both apps must produce. If a change alters an expected projection, the change must be intentional, regenerated as described in `fixtures/README.md`, and explained in the commit.
