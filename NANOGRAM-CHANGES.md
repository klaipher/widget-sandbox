# How this widget-sandbox differs from Telegram's

Upstream: https://github.com/TelegramMessenger/widget-sandbox. Base: Telegram's v0.6.5 tag (merged 2026-11-14). Ours: branch `nanogram`, used by Nanogram for iOS, macOS and Android. History:
[CHANGELOG.md](CHANGELOG.md).

### Swift remote engine and agent control (from the macOS app's branch)
- What: the widget engine can run in another process (`SandboxRemoteChannel`, `SandboxRemoteServer`,
  `SandboxEngine.remoteChannelFactory`); the host re-decides every privileged call on its own inputs. Wallet requests are
  kept across it. Agent control reads widget state and runs trusted code in the sandbox for a local assistant.
- Where: `packages/ios/Sources/WidgetSandbox/` (`RemoteEngine.swift`, `SandboxEngine.swift`, `Pools.swift`,
  `WidgetHost.swift`), `packages/ios/Tests/WidgetSandboxTests/`.
- Upstream: no (Apple-only host code).

- Proof wording: the macOS branch (015392fd) changed 9 files against the merge base 3acba1b: 8 are blob-identical to
  the ones here, and the 9th, `docs/changes.md`, is merged as a union with the Android entries.

### Bubble safe area (from the macOS app's branch)
- What: `WidgetBubble.setContentSafeArea(_:)` keeps its value for a recreated host.
- Where: `packages/ios/Sources/WidgetSandbox/WidgetBubble.swift`.
- Upstream: no.

### Nested QuickJS is our fork
- What: the nested QuickJS submodule (`packages/ios/Sources/CQuickJS/quickjs`) points at https://github.com/klaipher/quickjs.git
  branch `nanogram` (7613b6b7) instead of TelegramMessenger/quickjs (`b526a817` at v0.6.5). That branch is TelegramMessenger/quickjs
  b526a817 plus the host API of the Nanogram iOS widget runtime (see its NANOGRAM-CHANGES.md); the API is inert unless the host
  uses it, so the sandbox's own behaviour does not change.
- Where: `.gitmodules` (also `shallow = true`, so recursive clones fetch only the pinned QuickJS commit), the gitlink.
- Upstream: no.

### Not yet done
- Nothing pending against Telegram's v0.6.5. Telegram's untagged commits after it are not taken (releases only).
