# How this widget-sandbox differs from Telegram's

Upstream: https://github.com/TelegramMessenger/widget-sandbox. Merged 2026-12-07 on top of that: `d010eb0c` (`macos/safexpc3`,
the pin of telegram-macos 13.4.0) and `8cc07581` (`android/shim-review-fixes`, the pin of Telegram-Android 13.4.4); see
"Merged 2026-12-07" below. Base before them: Telegram's `914a5012` (branch
`macos/release-283556`, the pin of telegram-macos 13.3.0; it contains v0.6.5, Telegram's macOS line and
`js-sandbox-rust`), merged 2026-12-04; before it Telegram's v0.6.5 tag (merged 2026-11-14). Ours: branch `nanogram`, used
by Nanogram for iOS, macOS and Android. History: [CHANGELOG.md](CHANGELOG.md).

Apart from the changes below and these records, the tree equals Telegram's `d010eb0c` (macOS line) plus the parts of `8cc07581` (Android line) listed under "Merged 2026-12-07".

### Nested QuickJS is our fork
- What: the nested QuickJS submodule (`packages/ios/Sources/CQuickJS/quickjs`) points at https://github.com/klaipher/quickjs.git
  branch `nanogram` (2e9ba705) instead of TelegramMessenger/quickjs (`fbc91d85` at 914a5012). That branch is
  TelegramMessenger/quickjs fbc91d85 plus the host API of the Nanogram iOS widget runtime (see its NANOGRAM-CHANGES.md); the
  API is inert unless the host uses it, so the sandbox's own behaviour does not change.
- Where: `.gitmodules` (also `shallow = true`, so recursive clones fetch only the pinned QuickJS commit), the gitlink.
- Note: the wasm2c box (`packages/quickjs-box`) and `packages/quickjs-wasm/dist` are Telegram's, built from QuickJS
  b526a81 (`QUICKJS_VERSION`) and an older shim, so the core's `quickjs-box.test.ts` and `wasm-dist.test.ts` fail here as
  they do on 914a5012 itself. Neither app links them (the box is in `WidgetSandboxQuickJS`, for tests and tools).
- Upstream: no.

### The bot's profile surface in the desktop core's SDK policy header
- What: `WidgetSurface` (`Message`, `Profile`), `surfaceName` and `WidgetContext.surface` in
  `packages/desktop/sandbox/include/twidget/sdk_policy.h`, as Telegram's `bot-profile` branch (`733594c`, feature commit
  `fcb001d`) and Telegram-iOS 13.5 have them. The comment names the geometry in `profile.json`'s `tables.surfaces`.
- Why: 914a5012 takes `packages/desktop` whole from `js-sandbox-rust` and leaves fcb001d's desktop side out (its merge
  message says so), but the iOS WidgetRuntime's `HostState` and `Profile` use these from this header.
- Inert for the desktop core here: nothing in it reads `surface`, and the field defaults to `Message`.
- Upstream: on the `bot-profile` branch; not in 914a5012's desktop core.

## Merged 2026-12-07: telegram-macos 13.4.0 (d010eb0c) and Telegram-Android 13.4.4 (8cc07581)

Owner rule of 2026-12-07: always take upstream, port ours on top. Both lines merged whole; the conflicts were the Android
line's C++ core against the macOS line's, and the generated bundles.

### Taken as upstream has it
- macOS line `d010eb0c`: prepared widget callbacks only through host policy (`remotePreparedBridge`, `remotePreparedWallet`,
  `remotePreparedStorage` on `SandboxRemoteClient`), the DEBUG parse probe (`WidgetParseProbe`), typed `NSSecureCoding`
  start options (`SandboxConfigWire`) and typed safe area, data and outcomes (the JSON wire forms are gone). Clean merge.
- Android line, JS core: `getElementById` keeps what it found, an unchanged text or class write leaves the element out of
  the sync, the validator measures nesting depth only after an insert (`bd1a606`, `efa0076`, `8cc0758`; tests in
  `id-lookup.test.ts`, `strict-limits.test.ts`). Clean merge.
- Android line, C++ core: `JSThread::reserve(n)` / `reserved()` (threads started ahead, for Telegram Android's engine
  process whose seccomp filter refuses new threads) and `TrustedValidator::prepare(resources)` / `discardPrepared()` (the
  widget-independent part of a validator made ahead, `ae8e800`), each with a test in `packages/desktop/tests/test_main.cpp`.
- The bundles (`sandbox-bundle.js`, `validator-bundle.js`, the `.qbc` of the Swift QuickJS target and of the Android
  assets) are rebuilt from the merged sources with `build-native-bundles.ts` for ios, desktop and android, not merged as text.

### Not taken as written, and why (owner question)
- The Android line's engine switch in `packages/desktop`: `QuickJSContext` forwarding to QuickJS or Nova
  (`quickjs_context.cpp`, `quickjs_engine.h`, `nova_engine.cpp`, `QuickJSBackend`, `quickjsDefaultBackend()`,
  `quickjsAvailable()`, `novaAvailable()`, `WidgetHostOptions.engine/.validatorEngine`, `SandboxEngine`/`TrustedValidator`
  `backend` parameters, `-DTW_QUICKJS`, `-DTW_NOVA`/`TW_NOVA_DIR`, `TW_NO_QUICKJS`, `WIDGET_SANDBOX_ENGINE`). The macOS
  line's core at 914a5012/d010eb0c is Nova-only (`NovaContext`, `engine_platform`, the engine in another process) and
  `quickjs_context.cpp` does not exist in it, so taking both is not possible; this tree keeps the newer macOS design and
  ports the Android line's two features (reserve, prepare) onto it, without the `backend` parameter. What Android loses by it:
  nothing it builds with, because the Nanogram bridge (`jni/twidget`) already builds the core as Nova alone. Telegram's own
  Android 13.4.4 jni passes a backend and needs the Android line's headers; if the owner wants that call shape too, the
  switch has to be rebuilt on `NovaContext` (a QuickJS context would be back in the core). Not done without the owner's OK.
- The Nova memory-limit allowance (`4e9a284`, +3 MB for the bundle) lived in `nova_engine.cpp`; `NovaContext` here has its own
  accounting, unchanged.
- `README.md` of `packages/desktop`: the Android line's "The Nova engine (-DTW_NOVA=ON)" section describes the switch and
  is left out; `docs/changes.md` keeps it under "Android line: the Nova engine in the C++ core (not taken as written)".

### Nested QuickJS
Stays klaipher/quickjs `2e9ba705`. It contains both upstream pins (`b526a817`, the macOS line's; `fbc91d85`, the Android
line's), checked with `git merge-base --is-ancestor`. Nothing newer upstream, so no change to the quickjs manifest entry.

## Upstream now (merged 2026-12-04, 914a5012)

These were fork changes until this merge; Telegram's macOS line has them, so they are Telegram's code here.

- The Swift remote engine and agent control, a remote engine's early death reaching a late delegate, the request gate's
  wallet flag, wallet requests across the remote engine (`RemoteEngine.swift`, `SandboxEngine.swift`, `Pools.swift`,
  `WidgetHost.swift`, `RemoteEngineTests.swift`, `EngineLifecycleTests.swift`) and the bubble safe area kept for a
  recreated host (`WidgetBubble.swift`, `WidgetBubbleTests.swift`). Our copies were the macOS app's branch commits
  (Telegram's `9c08355`, `b1eae00`, `9c3daf3`, `19418e2`, `e26256b`, `015392f`); in every conflicted file ours equalled
  Telegram's own `e4306c9` (their v0.6.5 merge, an ancestor of 914a5012) byte for byte, so 914a5012's version is those
  changes plus Telegram's later work on them.
- The bot's profile page data (`packages/core/profile.json`, `packages/conformance/` `auto/46`–`48`, `manifest.json`,
  `catalogue.json`, `catalogue.md`, `channel.json`, `CLIENTS.md`): Telegram merged fcb001d (`89c14e7`); the files equal
  ours. `profile-tables.ts` and `docs/profile-v1.md` are regenerated with them, so the core's `profile.test.ts` passes
  again.
- `Json::asInt` answering the end of `int` for a number past it (`json.h`): Telegram's `433bd37`, the same fix.
- `MAX_BRIDGE_CALL_BYTES` and `MAX_HOST_CALL_BYTES` (`sdk_policy.h`): Telegram's.
- `docs/changes.md`: both of our entries are in Telegram's file verbatim.

## Not yet done
- Untagged Telegram commits after 914a5012 are not taken (we follow what telegram-macos and Telegram-iOS releases pin).
