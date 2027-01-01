# widget-sandbox (Nanogram fork) changelog

Branch `nanogram`. Base: Telegram's 914a5012 (telegram-macos 13.3.0's pin, merged 2026-12-04) plus d010eb0c (telegram-macos 13.4.0's pin) and 8cc07581 (Telegram-Android 13.4.4's pin), both merged 2026-12-07; before them v0.6.5, merged 2026-11-14, and the v0.6.3 line. Newest first.

## Unreleased

- Mac widgets keep drawing through long Canvas animations that recreate gradients.
- Widgets start from compiled bytecode again. QuickJS-NG 0.19.0 raised the bytecode version to 30 while the shipped
  `.qbc` files were still version 29, so every engine fell back to parsing the source. They are rebuilt for iOS, Android
  and desktop, and the boxed QuickJS is rebuilt from the same commit (0061317).
- The box imports `random_get` (at most 256 bytes, bounds-checked): QuickJS 0.19.0 seeds its hash tables and
  `Math.random` from the system's entropy.
- `Intl.PluralRules` gives the ordinals of the system ICU of iOS and macOS 27 for Bulgarian and Spanish, in the Swift,
  Rust and C++ rules alike. (For Bulgarian the system is ahead of the released CLDR: it also has `zero` and `many`.)
- The box takes entropy from `arc4random_buf` on Apple systems: the iOS SDK has no `getentropy` header.
- `tools/build.sh test` of the box reads the bytecode where it lives since the JavaScript moved to its own product.

- Update the nested QuickJS fork to its tested QuickJS-NG 0.19.0 merge, with the size-boundary, module-loading and
  bytecode-header fixes (0061317).

- **Wrong-thread calls are checked in debug builds** (2026-12-30): `-disable-dynamic-actor-isolation` is gone from
  `Package.swift`.
- **Rust safety** (2026-12-30): the Blitz renderer owns its CoreGraphics and CoreText objects through handles, which fixes a use
  after free when a font or image cache is emptied on another thread (82fbc5a, 7154e37). The engine's C interface refuses null
  tables and handles instead of reading through them (b7f7245).
- **Swift 7 upcoming features** (2026-12-30): the Swift targets and their tests turn on `ExistentialAny`,
  `InternalImportsByDefault`, `MemberImportVisibility`, `NonisolatedNonsendingByDefault`, `InferIsolatedConformances` and
  `ImmutableWeakCaptures`; a new use of a deprecated call and six other clean diagnostic groups is an error, also a
  deprecated call in C and C++. Sources say `any` and `public import`; the public symbols are the same as before.
- **Rust** (2026-12-30): the engine's C interface states why each unsafe block holds, one operation a block, under
  clippy lints, and refuses a length over `isize::MAX`. `apps/renderer-blitz` (a prototype, in no app) is on edition
  2024, with `serde` 1.0.230, `serde_json` 1.0.157 and `url` 2.5.9.
- **Swift 6 language mode and strict memory safety as an error** for the Swift targets of the package (2026-12-30; the
  tools version is 6.2). The parsers of what a widget sends (canvas, element and style batches, JSON, binary ops, icon
  stand-ins, the validator's name checks) read through `Span`, so every index is checked in release builds too; the engine
  handlers pass `Span`s. Shared state sits behind `Mutex` (`Guarded`) or `Atomic`; public API stays callable as before.
  - Fixed on the way: a `JSThread` timer's cancelled flag was written from any thread and read on the JS thread without
    synchronisation; `EnginePool` and `ValidatorPool` read their settings off the main thread while it wrote them.
  - `WKNavigationDelegate` / `WKUIDelegate` methods carry the SDK's `@MainActor @Sendable` handler types: in the Swift 6
    mode the old signatures only nearly match and WebKit would not call them.
  - Follow-up: the UIKit branches of `WidgetHost` and `WidgetShellPool` carry the marks too (two uses failed an iOS build
    under strict memory safety), and `WidgetShellPool.taken` / `misses` are public again.
  - `Span.isASCII` is one checked loop the compiler vectorizes (the first form stopped early and was not); binary op
    decoding uses it in place of its own 8-byte pointer scan. Word sets compare the first byte before the rest; canvas
    command kinds are compared as bytes, without a `String`.
  - Checked: old and new parsers give the same results on 2 million mutated inputs; the test target type-checks. Parser
    times against the pointer versions (release, host, cycles): JSON -15 %, canvas batches -13 %, style batches -2 %,
    canvas words -1 to -3 %, binary op decoding +2 to +4 % (+0.5 % for the whole validation of a binary batch).
- `WidgetParseProbe.swift` (debug builds): the observer says it is read and written under its lock, so the file builds in the
  Swift 6 language mode (2026-12-29). No change in behaviour.
- Rust safety pass (2026-12-30): `twidget_bundle_stamp`, `twidget_cpu_budget`, `twidget_gesture`, `twidget_host`,
  `twidget_intl` and `twidget_sdk_policy` deny `unwrap`, `expect` and `panic` outside tests; new fuzz target
  `packages/rust/fuzz` (`frames`: the stream's frame reader). No change in behaviour.
- `PluralRules.swift`: the one `NSDecimalRound` call says `unsafe`; Nanogram for iOS builds this file with strict memory safety
  (2026-12-29). No change in behaviour.
- **Telegram's `android/rust` line merged up to e4601ae1** (2026-12-26, r1226; Telegram-Android 13.4.6's pin).
  - The CSS sanitizer decodes escaped names before it checks them (297e9a05). Telegram rebuilt the Android validator
    bundle only; here `build-native-bundles.ts` rebuilt it for iOS and macOS, Android and desktop (`.js` and `.qbc`;
    nothing else in the bundles changed).
  - `packages/rust` is e4601ae1's: the desktop core in Rust with the profile page, `twidget_intl`, a validator part made
    ahead and Nova's bundle room. Android 13.4.6 builds it.
  - Checked: `tsx --test` of `packages/core`: the new sanitizer cases pass; what fails is the QuickJS box built from
    b526a81 (as before), the cases that need headless Chromium and timing cases.

- 2026-12-20, platform floor 26 (Nanogram owner decision): every Package.swift here declares 26 (macOS, and iOS where listed), the
  apps' own minimum, so SwiftPM test builds compile like the app.

- Widget dates (10608c3) now select the hour cycle through typed Foundation locale components on iOS 16 and macOS 13 or later.
  Added regression coverage for calendar and numeral preferences and the precedence of `hour12`.

- Desktop core, review fixes: `NovaContext::poll` makes the interrupt read the owner's deadlines on every poll (Telegram's behaviour; a
  stopped widget, a spent query limit or a layout query's wait no longer waited for the end of the CPU slice; test added); the tests that
  use `NovaContext` directly are guarded by `TW_NOVA_ENGINE`; `build-native-bundles.ts` is `d010eb0c`'s again (the bare block was
  not needed).
- Merged Telegram's macOS line `d010eb0c` (`macos/safexpc3`, telegram-macos 13.4.0): typed `NSSecureCoding` start options and
  typed safe area, data and outcomes across the engine process (`SandboxConfigWire`, `SandboxRemoteCoding.values(safeArea:)`,
  `.safeArea(_:)`, `.wire(outcome:)`, `.outcome(answered:result:failure:)`; `encode(config:)`, `decodeConfig`, `encode/decodeSafeArea`,
  `encode/decode(data:)`, `encode/decodeOutcome` are gone), prepared widget callbacks through host policy
  (`SandboxRemoteClient.remotePreparedBridge/Wallet/Storage`), the DEBUG-only parse probe.
- Desktop core: the engine switch of Telegram-Android 13.4.4 (`8cc07581`) is back on top of the macOS line's Nova core, so one commit
  lets both upstream lines compile unchanged (Telegram's `jni/twidget/twidget-bridge.cpp` and `twidget.cmake` build as they ship;
  checked with the NDK's clang++ for aarch64 Android with `TW_NOVA_ENGINE=1 TW_NO_QUICKJS=1`: 0 errors on every
  `packages/desktop/sandbox/src/*.cpp` and on the bridge). `QuickJSContext` / `QuickJSBackend {Native, Nova}` (`quickjs_context.h`,
  `quickjs_context.cpp`, `quickjs_engine.h`, `nova_engine.cpp` as a thin engine over `NovaContext`, `engine_backend.cpp`),
  `quickjsDefaultBackend()`, `quickjsAvailable()`, `novaAvailable()`, `novaDescription()`, `WidgetHostOptions.engine` / `.validatorEngine`,
  the `backend` parameter of `SandboxEngine`, `SandboxEngine::make`, `TrustedValidator` and `TrustedValidator::prepare`, the
  `engine` diagnostic and `Engine fault: …` death, `-DTW_NOVA` / `-DTW_QUICKJS` (here Nova on, QuickJS off by default), the shipped desktop
  `.qbc` again (`build-native-bundles.ts`, `SandboxResources::sandboxBytecode`). `NovaContext` keeps the macOS line's design and now
  gives the engine the widget's limit plus 3 MB for the bundle (as `4e9a284` and the Swift `NovaEngine` do). `fcb001d`'s desktop side
  (the bot's profile page: `WidgetSafeArea`, `surface::`, `WidgetHostOptions.safeArea` / `.viewportHeight`, `setSafeArea`,
  `setViewportHeight`, the `surface` and `deviceSafeArea` renderer messages) ported onto the macOS line's split (in process; the remote wire
  carries the content layer alone, as Swift's does). `docs/changes.md` is `8cc07581`'s text again. Checks on the host (macOS, Apple clang, Nova
  a0d05eaa from the Mac's deps, built with plain clang++ at -O0, no cmake): `twidget-tests` of `test_main.cpp` 106 tests on Nova, 0 failures but
  `cpu_quota_throttles_greedy_timer`, which fails the same on 914a5012's tree at -O0 (timing); with quickjs-ng linked in, default and
  `WIDGET_SANDBOX_ENGINE=nova`, the same; the other test files compile (`-fsyntax-only`); `shipped-bundles` passes for ios, android and desktop.
- Merged Telegram's Android line `8cc07581` (`android/shim-review-fixes`, Telegram-Android 13.4.4): the id-lookup cache, unchanged-write and
  depth-walk fixes of the sandbox shim and validator; `JSThread::reserve`; `TrustedValidator::prepare`. Conflicts (all in
  `packages/desktop` and the generated bundles) were first resolved in favour of the macOS line's Nova core with the Android line's two features
  ported onto it; the engine switch followed in the entry above. Bundles rebuilt. Checks: core unit tests as on 204de74 (the failures left are
  the same environment ones: Chromium, the wasm dist and the quickjs-box pin), freshness of the shipped bundles passing. No C++ or Swift build
  through the apps.

- Merged Telegram's widget-sandbox 914a5012 (`macos/release-283556`, the pin of telegram-macos 13.3.0; merge 3f32d2c). What it brings, by platform:
  - Swift package: the engines leave the `WidgetSandbox` library. Nova (a JavaScript engine in Rust) is `WidgetSandboxNova` (binary target `NovaEngineFFI`, `packages/nova-engine/NovaEngineFFI.xcframework`, built by the app, not committed; `registerNovaEngine()`, `QuickJSBackend.useNovaEverywhere()`), native and boxed QuickJS are `WidgetSandboxQuickJS` (`registerQuickJSEngines()`, with the `.qbc` bytecode), the JS bundles are `WidgetSandboxResources`; `CQuickJSBox` is QuickJS in a wasm2c box. New in `WidgetSandbox`: `MainTimeMeter` (main-thread time per widget and a service breaker), `WidgetNativeWatchdog`, `RemoteCallbackBudget`, `WidgetValidator` (validators in another process), parsed-message renderers, per-task script limits, pending promise jobs that go on, nested timers clamped to 4 ms, idle tasks kept off the remote wire, the profile surface across XPC. The bundles moved from `Sources/WidgetSandbox/WidgetJS/` to `Sources/WidgetSandboxResources/WidgetJS/` (`.js`) and `Sources/WidgetSandboxQuickJS/WidgetJS/` (`.qbc`).
  - Desktop core (`packages/desktop`, C++): runs on Nova instead of QuickJS (`quickjs_context.{h,cpp}` gone, `nova_context.{h,cpp}`, `engine_platform`; CMake needs `TW_NOVA_ROOT` or `TW_NOVA_LIBRARY`/`TW_NOVA_INCLUDE`), the engine in another process over a framed byte stream (`remote_*`, `sandbox_engine_client.cpp`, `sandbox_engine_shared.cpp`, `widget_host_local.cpp`), a hosted mode, MSVC and 32-bit Windows builds; `WidgetRequestFailure::NotAllowed`. `packages/desktop/WidgetJS/*.qbc` are gone.
  - New: `packages/rust` (the desktop core's engine end and policies in Rust, a path dependency on a nova-safe checkout beside widget-sandbox), `packages/quickjs-box`, `packages/nova-engine` (README only). Android Kotlin: the profile surface; rebuilt Android bundles.
  - JS core: the profile surface (`context.surface`, the device's safe area, `--tg-viewport-height`), CSS sanitizer, URL policy and shim fixes, rebuilt bundles.
- Kept on top of it: the nested QuickJS on klaipher/quickjs (now 2e9ba705, which merges Telegram's new pin fbc91d85: 49 engine fixes and interrupt polls in native loops), and `WidgetSurface`/`WidgetContext.surface` in `sdk_policy.h`, which 914a5012's desktop core leaves out and the iOS runtime uses (its comment now names `profile.json`'s `tables.surfaces`, ff1a0f3).
- Upstream now, so Telegram's code here: the Swift remote engine, agent control, wallet requests across it and the bubble safe area (ours equalled Telegram's own e4306c9), the bot's profile page data (Telegram merged fcb001d; identical files), `Json::asInt` (433bd37), `MAX_BRIDGE_CALL_BYTES`/`MAX_HOST_CALL_BYTES`.
- Checks of the merge on the host (macOS 27.2, Apple clang 21, Swift 6.4.2, Node 26, Nova from nova-safe a0d05eaa, the telegram-macos 13.3.0 pin, built with cargo): `packages/desktop` `twidget-tests` 253 tests, 21137 checks, 0 failures; `swift test` 434 tests on Nova and again with `WIDGET_SANDBOX_ENGINE=native WIDGET_SANDBOX_VALIDATOR_ENGINE=native`: all pass but `IntlBridgeTests.testPluralRulesMatchICU` (Spanish ordinals against this host's ICU; the same on 914a5012) and, in the native run on a loaded machine, two CPU-time tests of `EngineTaskLimitTests` that pass on a rerun; the core's unit tests (`tsx --test`): 969 of 977, the 8 that fail are the same on 914a5012 (the box and wasm built from QuickJS b526a81, the Android and desktop bundles stale against a fresh build, two validator expectations) apart from timing tests that pass alone.
- Nested QuickJS 5c5b5d89 (klaipher/quickjs `sync-13.5`, Telegram-iOS 13.5): change 13 (no constructor patch past the bytecode after an allocation failure) and `JS_SetStopped` as 13.5 ports it.
- The bot's profile page, data and policy headers only, as Telegram-iOS 13.5 vendors them from Telegram's `bot-profile` branch (`733594c`, before a tag has it): `packages/core/profile.json` (`tables.surfaces`, the device's safe-area layer, `--tg-viewport-height`), `sdk_policy.h` (`WidgetSurface`, `WidgetContext.surface`, `MAX_BRIDGE_CALL_BYTES`, `MAX_HOST_CALL_BYTES`), `json.h` (`Json::asInt` answers the end of `int` for a number past it) and the conformance set (`auto/46`–`48`, run on a page; `manifest.json`, `catalogue.{json,md}`, `channel.json`, `CLIENTS.md`).
- Nested QuickJS 1bc6f4dc (klaipher/quickjs `nanogram`): forward declaration of js_set_uncatchable_pending, which clang refused without.
- Merged Telegram's v0.6.5 (QuickJS security release v0.6.4: five memory-safety fixes and the `await using` refusal; v0.6.5: a 1024 nesting-depth cap in the validator, loop-based deep-DOM walks, rebuilt JS bundles). The nested QuickJS pin stays klaipher/quickjs `nanogram` 7613b6b7, which already contains Telegram's pin b526a817.
- The nested QuickJS submodule is shallow. It is klaipher/quickjs `nanogram` (7613b6b7, TelegramMessenger/quickjs plus the host API of the iOS widget runtime).
- Swift: wallet requests are kept across the remote widget engine.
- Swift: the remote engine's request gate follows the request's wallet flag.
- Swift: a remote engine's death reported before the delegate is set reaches the delegate when it is set.
- Swift: the engine can run in another process; the host re-decides every privileged call.
- Agent control for a local assistant: read widget state and run trusted code in the sandbox.
- Swift: bubble safe areas survive host recreation.
