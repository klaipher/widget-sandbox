# How this widget-sandbox differs from Telegram's

Upstream: https://github.com/TelegramMessenger/widget-sandbox. Base: c498cef (the v0.6.3 line plus the QuickJS
`await using` fix). Ours: branch `nanogram`, used by Nanogram for iOS, macOS and Android. History:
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

### Not yet done
- The nested QuickJS submodule still points at TelegramMessenger/quickjs; it moves to our QuickJS fork when that exists.
- Upstream v0.6.4 and v0.6.5 are not taken: they wait for the release sync.
