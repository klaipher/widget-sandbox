# widget-sandbox (Nanogram fork) changelog

Branch `nanogram`. Base: Telegram's c498cef (v0.6.3 line). Newest first.

## Unreleased

- The nested QuickJS submodule is shallow. It is klaipher/quickjs `nanogram` (7613b6b7, TelegramMessenger/quickjs plus the host API of the iOS widget runtime).
- Swift: wallet requests are kept across the remote widget engine.
- Swift: the remote engine's request gate follows the request's wallet flag.
- Swift: a remote engine's death reported before the delegate is set reaches the delegate when it is set.
- Swift: the engine can run in another process; the host re-decides every privileged call.
- Agent control for a local assistant: read widget state and run trusted code in the sandbox.
- Swift: bubble safe areas survive host recreation.
