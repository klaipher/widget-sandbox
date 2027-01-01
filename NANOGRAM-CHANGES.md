# How this widget-sandbox differs from Telegram's

Upstream: https://github.com/TelegramMessenger/widget-sandbox. Three Telegram commits are merged into `nanogram`:
`914a5012` (branch `macos/release-283556`, the pin of telegram-macos 13.3.0; it contains v0.6.5, Telegram's macOS line and
`js-sandbox-rust`; merged 2026-12-04), `d010eb0c` (`macos/safexpc3`, the pin of telegram-macos 13.4.0) and `8cc07581`
(`android/shim-review-fixes`, the pin of Telegram-Android 13.4.4), both of the last two merged 2026-12-07; see "Merged
2026-12-07" below. Before them Telegram's v0.6.5 tag (merged 2026-11-14). Ours: branch `nanogram`, used by Nanogram for iOS,
macOS and Android. History: [CHANGELOG.md](CHANGELOG.md).

Apart from the changes below and these records, the tree is `914a5012` (its `packages/desktop` core, `packages/rust`,
`packages/quickjs-box`) with `d010eb0c`'s Swift and JS work and `8cc07581`'s fixes merged in, and in `packages/desktop` the
engine switch of `8cc07581` re-added on top (see "Merged 2026-12-07").

### Swift 7 upcoming features
- What: six upcoming features on every Swift target and test, the clean diagnostic groups as errors (`Package.swift`);
  explicit `any` and `public import` in the sources.
- Upstream: no. A merge that brings upstream Swift code needs `any`, an import of every module whose members it uses
  and `public import` where the public API needs the module; a `public extension` of an imported type without it makes
  the members internal without a diagnostic. A new `nonisolated async` function that must leave the caller's actor is
  `@concurrent`.

### Foundation hour cycles

The Swift Intl bridge uses `Locale.Components.hourCycle` to preserve the requested calendar and numbering system when
overriding the clock format. The package still supports macOS 10.13 through 12, where only the dictionary API exists.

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

### Swift language marks for Nanogram for iOS
- What: `PluralRules.swift`'s `NSDecimalRound` call says `unsafe` (strict memory safety), and `WidgetParseProbe.swift`'s
  observer (debug builds) says `@safe nonisolated(unsafe)`: it is read and written under its lock (Swift 6 language mode).
  No change in behaviour.
- Where: `packages/ios/Sources/WidgetSandbox`.
- Upstream: no.

### Swift 6 language mode, strict memory safety and `Span`
- What: the Swift targets build in the Swift 6 language mode with strict memory safety as an error (`Lifetimes` feature
  for the `~Escapable` scanners; in a local checkout `-disable-dynamic-actor-isolation`). Parsers of widget output take
  `Span`; `QuickJSEngine`'s words and ops handlers receive `Span<Double>`, `Span<Int32>` and `Span<UInt8>`; locks are
  `Mutex` / `Atomic`. Two files are new: `SpanBytes.swift`, `Guarded.swift`.
- Where: `Package.swift`, `packages/ios/Sources`, `packages/ios/Tests/WidgetSandboxTests`.
- Upstream: no. When merging, port upstream's parser changes onto the `Span` versions.

### Rust lints and fuzz target
- What: `unwrap`/`expect`/`panic` denied outside tests in the crates of `packages/rust` that have none; a fuzz target for
  the frame reader.
- Where: those crates' `lib.rs`, `packages/rust/fuzz/`.
- Upstream: no.

### Rust C interfaces and edition (2026-12-30)
- What: unsafe lints and safety comments in `engine_ffi`; `apps/renderer-blitz` on edition 2024 with newer `serde`,
  `serde_json` and `url`.
- Where: `packages/rust/crates/engine_ffi/src/`, `apps/renderer-blitz/`.
- Upstream: yes, as is.

### Canvas gradient lifetime on Nova

`SandboxEngine` counts gradient definitions in Canvas words and JSON, including inline JSON in binary batches.
After 2048 definitions since an explicit collection, it collects at the end of a settled JS task and charges the work
to the widget's CPU quota. This gives Nova a chance to reclaim dropped gradients before the shim fills its 4096
slots. `NovaCanvasGradientTests` covers prolonged churn, saved paints and the 4096-live-gradient cap.

## Merged 2026-12-07: telegram-macos 13.4.0 (d010eb0c) and Telegram-Android 13.4.4 (8cc07581)

Owner rule of 2026-12-07: always take upstream, port ours on top, and the widget-sandbox fork must let both upstream lines
compile unchanged. The facts the merge is built on: `d010eb0c` (telegram-macos 13.4.0) is a sibling of `914a5012`, not a
descendant: its `packages/desktop` is `fcb001d`'s QuickJS core (`quickjs_context.cpp`, `WidgetSafeArea`, no `nova_context`).
`8cc07581` (Telegram-Android 13.4.4) is that same core plus the tdesktop fixes, the Nova switch (`QuickJSContext` forwarding to
QuickJS or Nova), `JSThread::reserve` and `TrustedValidator::prepare`. The Nova-only `NovaContext` core, the engine in another
process and the hosted mode exist only in `914a5012`, which is the 13.3.0 Mac pin. The Mac never compiles `packages/desktop`;
iOS compiles only `gesture_policy`, `sdk_policy` and `cpu_budget`; Android is the only app that builds this core, and it
compiles Telegram's own `jni/twidget/twidget-bridge.cpp`.

### Taken as upstream has it
- macOS line `d010eb0c`: prepared widget callbacks only through host policy (`remotePreparedBridge`, `remotePreparedWallet`,
  `remotePreparedStorage` on `SandboxRemoteClient`), the DEBUG parse probe (`WidgetParseProbe`), typed `NSSecureCoding`
  start options (`SandboxConfigWire`) and typed safe area, data and outcomes (the JSON wire forms are gone). Clean merge.
- Android line, JS core: `getElementById` keeps what it found, an unchanged text or class write leaves the element out of
  the sync, the validator measures nesting depth only after an insert (`bd1a606`, `efa0076`, `8cc0758`; tests in
  `id-lookup.test.ts`, `strict-limits.test.ts`). Clean merge.
- Android line, C++ core: `JSThread::reserve(n)` / `reserved()` (threads started ahead, for Telegram Android's engine
  process whose seccomp filter refuses new threads) and `TrustedValidator::prepare(resources, backend)` / `discardPrepared()` (the
  widget-independent part of a validator made ahead, `ae8e800`), each with a test in `packages/desktop/tests/test_main.cpp`.
- Android line, the engine switch, taken from `8cc07581` verbatim where the two cores allow it: `QuickJSContext`,
  `QuickJSBackend {Native, Nova}`, `quickjsDefaultBackend()`, `quickjsAvailable()`, `novaAvailable()`, `novaDescription()`
  (`quickjs_context.h`, `quickjs_context.cpp`, `quickjs_engine.h`), `WidgetHostOptions.engine` / `.validatorEngine`, the
  `backend` parameter of `SandboxEngine`, `SandboxEngine::make` and `TrustedValidator`, the `engine` diagnostic and the
  `Engine fault: …` death of a backend the build cannot run, and the `TW_NOVA_ENGINE` / `TW_NO_QUICKJS` build switches that
  Telegram-Android 13.4.4's `twidget.cmake` sets.
- `docs/changes.md` is `8cc07581`'s text again: the four Android-line headings keep their `Unreleased: ` prefix and there is no
  Nanogram paragraph in it (the notes live here).
- The bundles (`sandbox-bundle.js`, `validator-bundle.js`, the `.qbc` of the Swift QuickJS target and of the desktop and
  Android assets) are rebuilt from the merged sources with `build-native-bundles.ts`, not merged as text.

### Ours on top of both lines (packages/desktop)
- One core, two engines. The macOS line's design stays: `NovaContext` is the one Nova wrapper (used by `nova_engine.cpp`
  behind `QuickJSContext`, and directly by the tests), and `QuickJSContext` is the facade over it and over native quickjs-ng; the
  engine in another process, the hosted mode and `engine_platform` go through `SandboxEngine` and `QuickJSContext`. `nova_engine.cpp`
  is Telegram's file's counterpart written as a thin `QuickJSEngine` over `NovaContext`, so there is one Nova wrapper, not two.
  NovaContext's interrupt handler asks its owner on every poll (`NovaContext::poll`, set by `NovaEngine` to
  `QuickJSContext::pollInterrupt`, as Telegram's `nova_engine.cpp` does), so a deadline the owner changes inside a host call
  (`inProcessStop`, a spent query limit, the wait of a layout query) is seen at the next poll; without `poll` the context reads its
  own `deadline` / `cpuDeadline` (the macOS line's behaviour, used by the tests). The flags (`interrupted`, `uncatchable`) are
  handed back to the owner after each call. Test: `the_engine_switch_names_what_this_build_has` (a host function sets
  `cpuDeadline` to -inf, the script stops at once). The tests that build a `NovaContext` directly are under `TW_NOVA_ENGINE`, so
  `-DTW_NOVA=OFF -DTW_QUICKJS=ON` still links the test target.
  The Native engine is `quickjs_context.cpp` as `8cc07581` has it (the clock and the CPU time come from `engine_platform`).
  `quickjsAvailable()` and `quickjsDefaultBackend()` are in `engine_backend.cpp`, so the host's side (`WidgetHostOptions`'
  defaults) still links without an engine.
- Default engine: this fork's CMake defaults to `-DTW_NOVA=ON -DTW_QUICKJS=OFF` (Nova alone, as the macOS line and Android
  have it, and the default backend is Nova); `-DTW_QUICKJS=ON` adds native quickjs-ng and makes Native the default again
  (`WIDGET_SANDBOX_ENGINE=nova` picks Nova). Telegram's option name for the Nova checkout (`TW_NOVA_DIR`) is `TW_NOVA_ROOT` here
  (and `TW_NOVA_LIBRARY` / `TW_NOVA_INCLUDE`). Android's `twidget.cmake` does not use the CMake and defines `TW_NOVA_ENGINE=1`
  and `TW_NO_QUICKJS=1` itself.
- Nova's memory allowance: `NovaContext` asks the library for the widget's limit plus 3 MB (`4e9a284`'s number, the same as the
  Swift `NovaEngine`), because Nova counts every allocated byte and holds about 3 MB more than QuickJS with our bundle
  evaluated; a limit of 0 stays 0. Without it the default 8 MB would leave a widget about 3 MB. `NovaContext::memoryLimit_`
  (the check of a result's size) is still the widget's own limit. Tests: the 4 MB flood stops within 4 + 3 + 1 MB; the two
  string tests ask for more than 11 MB now.
- `fcb001d`'s desktop side (the bot's profile page), ported onto the macOS line's engine and host split: `WidgetSafeArea`,
  `surface::` (`kPageMaxHeight` 4000, `checkViewportHeight`, `height`, `keepsResizeAnchor`), `SandboxConfig.safeArea`,
  `SandboxEngine::safeArea` (a `kInProcess` entry), `WidgetHostOptions.safeArea` / `.viewportHeight`,
  `WidgetHost::setSafeArea` / `setViewportHeight`, the renderer messages `surface` and `deviceSafeArea` sent before the content layer, the
  boot config's `deviceSafeArea` and `surface`, no chat type on a page, no resize anchor on a page, a page's height at least its viewport.
  The remote protocol (and Swift's `SandboxConfigWire`) carries the content layer alone, so a widget whose engine runs in another
  process takes the device layer through the renderer only and the engine side gets none after boot; the Android bridge runs the
  engine in process, where it all arrives. Test: `sdk_profile_surface_layers_height_and_anchor` (`fcb001d`'s) and the new
  message order in `sdk_content_safe_area_reaches_the_renderer_and_the_widget`.
- The desktop `.qbc` are shipped again (`build-native-bundles.ts` writes them for the desktop target, as 13.4's desktop core does):
  native QuickJS boots from them, Nova ignores them. `SandboxResources` has `sandboxBytecode` / `validatorBytecode` back.
- `packages/rust` is e4601ae1's (Telegram-Android 13.4.6's pin, `android/rust`, merged 2026-12-26) without a change of
  ours; Android builds it. Its C++ counterpart is `packages/desktop`'s core, which is now
  Nova by default and no longer Nova alone.
- `packages/desktop/README.md`: the engine paragraph and the file table name both engines.

### Nested QuickJS
Stays klaipher/quickjs `2e9ba705`. It contains both upstream pins (`b526a817`, the macOS line's; `fbc91d85`, the Android
line's), checked with `git merge-base --is-ancestor`. Nothing newer upstream, so no change to the quickjs manifest entry.

## Upstream now (merged 2026-12-07, 8cc07581)

- `WidgetSurface` (`Message`, `Profile`), `surfaceName` and `WidgetContext.surface` in the desktop core's `sdk_policy.h`:
  Telegram's `fcb001d` has them there and `8cc07581`'s core carries them (this file's earlier "profile surface" entry, a fork
  addition of 2026-12-04, is gone). Our comment on `WidgetSurface` names `profile.json`'s `tables.surfaces`; upstream's names
  `surface::` in `sandbox_engine.h`, which is back (see above), so the comment is upstream's again.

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
- The device's safe area does not cross the remote engine's wire (Telegram's Swift wire does not carry it either).
- `iOS`: `third-party/widget-sandbox/BUILD` of nanogram-ios must add `WidgetParseProbe.swift` to `WidgetSandboxIntl`'s `srcs` with the pin bump
  (the Intl bridge section of `SandboxEngine.swift` calls it under `#if DEBUG`), and `shared-libraries.json` / the Android assets
  (`WidgetSandbox/WidgetJS`, `manifest.txt`) follow the new commit.

The nested QuickJS pin includes QuickJS-NG 0.19.0 with the Telegram host API and native interrupt hooks.
