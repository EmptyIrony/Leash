# Leash Agent Guidelines

## Required Verification

- **Apple (`ios/Leash`, `ios/LeashMac`, `ios/SharedDesign`)**:
  - Passing `node tools/lint-apple.mjs` is mandatory for any change under `ios/`. Follow its diagnostics until it exits `0`.
  - Run `./tools/run-apple-tests.sh --mac-only` (if present locally) or `xcodebuild test -project ios/Leash.xcodeproj -scheme LeashMac -configuration Debug -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO`, and verify the `Leash` iOS build compiles cleanly.
- **Rust bridge (`bridge-rs/`)**:
  - Run `cargo test` in `bridge-rs/` (and `node scenarios/run.mjs` for protocol/hub changes).
- **Android (`android/`)**:
  - Run `./gradlew testDebugUnitTest` in `android/`.
