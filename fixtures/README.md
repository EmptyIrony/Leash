# Shared test fixtures

Golden data read by the tests of more than one client, so a behaviour difference between them fails a test instead of
shipping. The bridge keeps its own goldens in `bridge-rs/tests/golden`.

## `protocol/`

`<Type>.json`: one sample of each bridge protocol type in `bridge-rs/src/protocol` (a result, a push, a request's params, or
a frame the app sends that is not a call: `PhoneResponse`, `PhoneRelayFrame`, `PresenceFrame`), written by the bridge from
the Rust struct. Pushes and frames are samples without their `op`, which goes beside the fields. The clients' copies of those types are generated from the same source
(`ios/Leash/Core/Protocol/BridgeProtocol.swift`, `android/.../core/protocol/BridgeProtocol.kt`), and each platform decodes
every sample into its type and encodes it back to the same JSON: bridge-rs `protocol::fixtures`,
`android/app/src/test/.../core/protocol/ProtocolFixturesTest.kt` and `ios/LeashMacTests/ProtocolFixturesTests.swift`.
Each test also fails on a sample without a type or a type without a sample.

After changing a protocol type (see "How to add a field" in `bridge-rs/src/protocol/mod.rs`), regenerate both, then review
the diff:

```sh
node tools/gen-protocol.mjs                                   # needs typeshare-cli 1.13.4; --check only compares
cd bridge-rs && LEASH_REGEN_FIXTURES=1 cargo test protocol::
```

A new type gets its sample in `bridge-rs/src/protocol/fixtures.rs` and an entry in both clients' tests. `BoardSnapshot.json` (the
Team board) is also what the clients' board mapping tests start from (`TeamModelTest`, `ProtocolFixturesTests`), and
`BridgeInfo.json` (the `ready` hello) and `SessionList.json` (session/list, the `sessions` push) what their agent and
conversation-list mapping tests start from (`ProtocolFixturesTest`, `ProtocolFixturesTests`).

Messages that carry ACP content keep it beside the typed fields, not in them: the sample is the typed part only, and the
bridge sets the content key after encoding (`update` on `UpdatePush`, `events` on `AttachResult`/`HistoryResult` with
attach's `configOptions`, `modes`, `availableCommands`, `pending`, `prompt` on `PromptParams`/`RequeueParams`/
`UnqueueResult`, `params` on `AgentRequest` and `NotificationPush`, `result` on `ResolvedPush`). Clients decode the typed part
and read the content key as JSON. `BridgeNotice` is the other way round: a typed update inside the log's loose ACP content
(`{sessionUpdate: "notice", ...BridgeNotice, _meta}`); the clients word it by its `notice` kind. So is `LeashMeta`, the
bridge's `_meta.leash` on any ACP update: the clients read it with hand-written fast paths (`LeashMeta.of`,
`leashMetaOf`) that their tests hold to the generated decoder on the sample. `CallProblem` is a failed call's
`error.problem` (the bridge's own failures, by kind; an agent's error has none and keeps its `data` as it is).

The chat streams' `session` (below) is the hub's own list item (the agent's fields plus `_leash`); the bridge sends it to
the clients flattened, as `SessionEntry` (bridge-rs `router/list.rs`; the fake bridge does the same).

## `chat/`

- `<name>.json`: a recorded ACP event stream (an attach snapshot, live socket frames, catch-up events) as the bridge sends it;
  its `attach` objects and `turn`/`resolved` frames are in the current `AttachResult`/`TurnPush`/`ResolvedPush` shapes.
  The Apple tests (`ios/LeashMacTests`, via `TestFixtures`) and the replay fake bridge (`ios/Tests/FakeBridge/fake-bridge.mjs`)
  use them too.
- `raw/<name>.json`: the same stream before the bridge's per-tool work (bridge-rs `hub/toolnotes.rs`): agy's command-output
  preamble still in the text and no `_meta.leash.tool` notes (`ToolNote`) on the tool
  events; and before its work on a project's prompts (`hub/projectnotes.rs`, with the key `fixture-key`): the wrapper
  still around them and no `_meta.leash.project`. `<name>.json` is generated from it; a stream with neither needs no raw
  copy.
- `<name>.expected.json`: parity cases for that stream. Each case has `steps` that drive a fresh `ChatStore` and an
  `expect`: a platform-neutral projection of `displayItems()` (item kinds, texts, tool ids/kinds/statuses, checklists,
  changed files with their line counts, `canCommit`, turn stats). No row ids, no localized strings. An activity has
  `working` only when it is true and `carried` only when it has one: a step above the user's latest message that the agent is
  still at (`steer-mid-step`; ChatStoreCarried.kt, ChatStore+Carried.swift).

Steps (each case starts from a store with the fixture's `session.sessionId`, `session._leash.agent` and `session.cwd`):

| op | does |
| --- | --- |
| `attach`, `from` | applies a `bridge/attach` result like AppModel: `reset` replaces the transcript (else its events are ingested, not live), then `lastSeq` and `running` |
| `frames`, `from`, `count?` | the first `count` (default all) socket frames: `update` ingests live, `turn` sets `running`, others are skipped |
| `reset`, `from` | `reset(events)` with a list of `{seq, update}` |
| `ingest`, `from` | ingests a list of `{seq, update}`, not live |
| `running`, `value` | sets `running` |

The bridge test `hub::toolnotes::tests::shared_chat_fixtures_are_the_raw_streams_annotated` checks every `<name>.json`
against its `raw/` recording run through the real annotator. After changing a raw stream or the annotator, regenerate the
streams and review the diff:

```sh
cd bridge-rs && LEASH_REGEN_FIXTURES=1 cargo test shared_chat_fixtures
```

Both `android/app/src/test/.../core/FixtureParityTest.kt` and `ios/LeashMacTests/FixtureParityTests.swift` replay every
case and compare with `expect`; the Swift ChatStore must produce exactly what Android does. They also check that the
bridge's line counts on every tool event with diff content equal what the client's own `LineDiff` (still used to draw the
hunks) counts. When a change to the chat reducer is meant to change the output, change both clients, then regenerate the
expectations from Android and review the diff:

```sh
cd android && LEASH_REGEN_FIXTURES=1 ./gradlew :app:testDebugUnitTest --tests dev.leash.personal.core.FixtureParityTest --rerun
```

To add a case, append `{"name": …, "steps": […], "expect": null}` to a `.expected.json` (or add a new stream with its own
`.expected.json`) and regenerate. A mismatch on Android also writes its output to `android/app/build/fixture-parity/`.
