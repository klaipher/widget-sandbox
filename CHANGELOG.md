# widget-sandbox (Nanogram fork) changelog

Branch `nanogram`. Base: Telegram's 914a5012 (telegram-macos 13.3.0's pin, merged 2026-12-04; before it v0.6.5, merged 2026-11-14, and the v0.6.3 line). Newest first.

## Unreleased

- Merged Telegram's macOS line `d010eb0c` (`macos/safexpc3`, telegram-macos 13.4.0): typed `NSSecureCoding` start options and
  typed safe area, data and outcomes across the engine process (`SandboxConfigWire`, `SandboxRemoteCoding.values(safeArea:)`,
  `.safeArea(_:)`, `.wire(outcome:)`, `.outcome(answered:result:failure:)`; `encode(config:)`, `decodeConfig`, `encode/decodeSafeArea`,
  `encode/decode(data:)`, `encode/decodeOutcome` are gone), prepared widget callbacks through host policy
  (`SandboxRemoteClient.remotePreparedBridge/Wallet/Storage`), the DEBUG-only parse probe.
- Merged Telegram's Android line `8cc07581` (`android/shim-review-fixes`, Telegram-Android 13.4.4): the id-lookup cache, unchanged-write and
  depth-walk fixes of the sandbox shim and validator; `JSThread::reserve`; `TrustedValidator::prepare`. Conflicts (all in
  `packages/desktop` and the generated bundles) were resolved in favour of the macOS line's Nova-only core, with the Android line's
  two features ported onto it; the engine switch (`QuickJSBackend`) was not taken (see NANOGRAM-CHANGES.md). Bundles rebuilt.
  Checks: core unit tests as on 204de74 (the failures left are the same environment ones: Chromium, the wasm dist and the quickjs-box
  pin), freshness of the shipped bundles now passing; `clang++ -fsyntax-only` on the changed C++ files. No C++ or Swift build.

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
