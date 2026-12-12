# macOS native MCP A/B

Build the unmodified fork (a1eeda9) and candidate separately with `swift build -c release`. Keep both OpenComputerUse executables. Run on a quiet GUI desktop with ordinary AX and screen capture permissions, System Settings open, and a standalone Electron binary (tested with Electron 39). The test briefly focuses its own isolated windows. It reads System Settings without clicking it. Use direct mode to keep the builds separate.

```sh
python3 scripts/ocu78/benchmark.py --baseline ../baseline --candidate ../candidate --electron /path/to/Electron.app/Contents/MacOS/Electron --samples 10 --output ../benchmark.json
```

The harness alternates order and reports nearest-rank p50/p95 on successful samples only. Check all counts before interpreting latency. Wall time includes state, target queries, focus changes within the twin test, actions and read-back. It excludes window creation and the final event observation delay. Ping is the MCP control. Per-call stages come from native stderr and may overlap (capture inside window capture, sky_click inside delivery). The stock build lacks separate encoding and click.delivery spans. Timing excludes model inference.

Only matching trusted renderer events in order count as success. The dynamic list reorders between clicks. The twin scenario switches to the intended window before observing it. The two painted Canvas targets use explicit sky_click in both builds. Earlier automatic AX clicks landed at the origin. The candidate's AX-only action read-back requires an extra screenshot before the second standalone pixel click. The batch is restricted to a stable canvas. Exit status is nonzero on setup errors, missed, wrong, duplicate or out-of-order events. The report contains measurements and fixture labels, not screenshot bytes or AX text.
