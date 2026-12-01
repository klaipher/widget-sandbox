# widget-sandbox (Nanogram fork) changelog

Branch `nanogram`. Base: Telegram's v0.6.5 (merged 2026-11-14; before it the v0.6.3 line). Newest first.

## Unreleased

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
