# Shared test fixtures

Golden data read by the tests of more than one client, so a behaviour difference between them fails a test instead of
shipping. The bridge keeps its own goldens in `bridge-rs/tests/golden`.

## `chat/`

- `<name>.json`: a recorded ACP event stream (an attach snapshot, live socket frames, catch-up events). The Apple tests
  (`ios/LeashMacTests`, via `TestFixtures`) and the replay fake bridge (`ios/Tests/FakeBridge/fake-bridge.mjs`) use them too.
- `<name>.expected.json`: parity cases for that stream. Each case has `steps` that drive a fresh `ChatStore` and an
  `expect`: a platform-neutral projection of `displayItems()` (item kinds, texts, tool ids/kinds/statuses, checklists,
  changed files with their line counts, `canCommit`, turn stats). No row ids, no localized strings.

Steps (each case starts from a store with the fixture's `session.sessionId`, `session._leash.agent` and `session.cwd`):

| op | does |
| --- | --- |
| `attach`, `from` | applies a `bridge/attach` result like AppModel: `reset` replaces the transcript (else its events are ingested, not live), then `lastSeq` and `running` |
| `frames`, `from`, `count?` | the first `count` (default all) socket frames: `update` ingests live, `turn` sets `running`, others are skipped |
| `reset`, `from` | `reset(events)` with a list of `{seq, update}` |
| `ingest`, `from` | ingests a list of `{seq, update}`, not live |
| `running`, `value` | sets `running` |

Both `android/app/src/test/.../core/FixtureParityTest.kt` and `ios/LeashMacTests/FixtureParityTests.swift` replay every
case and compare with `expect`; the Swift ChatStore must produce exactly what Android does. When a change to the chat
reducer is meant to change the output, change both clients, then regenerate the expectations from Android and review the diff:

```sh
cd android && LEASH_REGEN_FIXTURES=1 ./gradlew :app:testDebugUnitTest --tests dev.leash.personal.core.FixtureParityTest --rerun
```

To add a case, append `{"name": …, "steps": […], "expect": null}` to a `.expected.json` (or add a new stream with its own
`.expected.json`) and regenerate. A mismatch on Android also writes its output to `android/app/build/fixture-parity/`.
