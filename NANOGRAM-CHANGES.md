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
  branch `nanogram` (5c5b5d89, Telegram-iOS 13.5's engine) instead of TelegramMessenger/quickjs (`b526a817` at v0.6.5). That branch is TelegramMessenger/quickjs
  b526a817 plus the host API of the Nanogram iOS widget runtime (see its NANOGRAM-CHANGES.md); the API is inert unless the host
  uses it, so the sandbox's own behaviour does not change.
- Where: `.gitmodules` (also `shallow = true`, so recursive clones fetch only the pinned QuickJS commit), the gitlink.
- Upstream: no.

### Bot profile page data, ahead of a tag (Telegram-iOS 13.5)
- What: the files Telegram-iOS 13.5 vendors from Telegram's untagged `bot-profile` branch (`733594c`, feature commit
  `fcb001d`), byte for byte: `packages/core/profile.json`, `packages/desktop/sandbox/include/twidget/{sdk_policy,json}.h`
  and `packages/conformance/` (`auto/46`–`48`, `manifest.json`, `catalogue.json`, `catalogue.md`, `channel.json`,
  `CLIENTS.md`). With them every file Telegram-iOS 13.5 vendors under `third-party/widget-sandbox` equals this branch's.
- Why: the iOS runtime's profile tables, `VersionTests`, `PaintPolicyTests` and the conformance runs read these files
  from this submodule, and Telegram-iOS 13.5's runtime is written against them.
- Not taken from that branch: the JS core, the desktop and iOS glue, the rebuilt bundles and its QuickJS pin
  (`fbc91d8`), as in Telegram-iOS 13.5. The branch regenerated `packages/core/src/shared/profile-tables.ts` and
  `docs/profile-v1.md` from this `profile.json`, so `profile-build.ts --check` (the core's `profile.test.ts`) will call
  ours stale until the release tag that carries the page is merged (not run for this commit: the clone has no installed dependencies).
- Upstream: yes, on the `bot-profile` branch; re-merge at the tag.

### Not yet done
- The rest of Telegram's `bot-profile` branch (above). Other untagged commits after v0.6.5 are not taken (releases only).
