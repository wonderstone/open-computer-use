## 2026-12-13 09:56 | Distinguish macOS instances sharing an app identifier

Codex (GPT-6, macOS Swift), local 1.2.1 candidate. A foreground browser was
being confused with another running instance. AppDiscovery now resolves
explicit PID, WindowServer ownership, foreground and visible-window ties.
The dispatcher scopes the PID across batch steps, and the service rejects
cached state belonging to another instance. Query and OCR retain strict AX
window checks. CLI snapshot and all app tool schemas support the new selector.
Tests use controlled process descriptors and injected window ownership.
Real dual-browser acceptance and deployment belong to the release owner.

An isolated snapshot command had been forwarded to an older installed
agent. Snapshot now uses the same executable-identity check as call/MCP.

The JavaScript binding carries the same PID through initial observation and
follow-up actions. Explicit PID calls disable global pointer delivery,
including when global pointer fallbacks are enabled by the operator.

Focused review corrections: expose the selected pid in query and OCR for
subsequent actions, reject unsupported PID requests on non-macOS JS
clients and reject pinned shared-fixture paths before reading or posting.
