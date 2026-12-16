# Browser WebContent observability/restart review (14)

## Changes made

- `src/ios/Diagnostics/BrowserResourceMonitor.swift`: corrected the evidence contract in comments: `webViewWebContentProcessDidTerminate` confirms WebKit reported termination, but does **not** disclose the cause; public APIs expose neither the WebContent PID nor its memory. Added a structured, privacy-safe sheet liveness probe log (`recordSheetLivenessProbe`).
- `src/ios/Agent/BrowserSheetView.swift`: while the browser sheet is visible, probe the currently selected live `WKWebView` every 10 seconds; the task follows selected-tab changes and stops with the view. Logs only URL/title presence, explicitly labeled a weak public-API signal. It does not infer process death from an initially blank/new tab.
- `src/ios/Agent/BrowserUse/BrowserTabPool.swift`: the liveness closure previously returned the first match for a tab ID. IDs are pool-local, so concurrent sessions could reuse an ID and the wrong tab could be reported alive/dead. It now returns a result only for exactly one match and logs ambiguous IDs instead of misattributing them.
- Added `tools/test-browser-observability14.py`.

## Findings / required follow-up in protected manager file

- The persistent termination log path is coherent: the writer targets `Library/Logs/BrowserDiagnostics/webcontent-terminations.log`; `CrashDiagnosticsView` reads that same path, lists it as a browser record, sanitizes its text and includes it in the diagnostics export. `CrashBreadcrumbs.record(...)` writes to the separate breadcrumbs store; it does not redirect or duplicate the file write into an incompatible directory. It intentionally creates a second, compact breadcrumb, which may duplicate the event conceptually but not the persisted termination-log record.
- Current recovery rotates the manager to a new `WKProcessPool`, creates a replacement `WKWebView`, and preserves the same `WKWebsiteDataStore` (therefore cookie/session storage). It uses `autoLoad: false`, avoiding replay of a page or user operation; retry uses the saved failed/recovery URL against the replacement view. Do not change this to private SPI or sandbox relaxation.
- **Unresolved defect:** `terminationRecoveryAttempts` increments on each callback but does not guard/restrict recovery at any threshold. It resets on successful `didFinish`, so it is a consecutive-failure counter, but it presently has no behavioral consequence. A repeatedly terminating replacement can therefore be rebuilt indefinitely on successive callbacks. I did not edit `BrowserUseManager.swift` per instruction. Main thread should add a documented consecutive-attempt threshold/backoff and, when exceeded, keep the tab usable for a user retry while surfacing a terminal diagnostic (without auto-replaying work).
- With the shared pool, one WebContent process termination can affect more than one tab. Each manager callback is identity-guarded and, if delivered, records its own tab and isolates that manager onto a fresh pool. WebKit does not expose process membership/identity publicly, so the app cannot establish which sibling tabs shared the dead process or prove that every affected tab got a callback. Avoid claiming a single callback is system-wide or that separate callbacks necessarily mean separate root causes.
- A blank URL/title is only an indirect hint, particularly for empty/new tabs, and previous action-only probes were delayed until an action became stuck. New sheet probes improve visibility while the browser is open; they still cannot positively establish liveness/death. Callback confirmation and inferred blank-state observations remain distinct.

## Verification

- `python3 tools/test-browser-process-restart.py`: **5 tests passed**.
- `python3 tools/test-browser-observability14.py`: **5 tests passed**.
- Tree-sitter Swift: `BrowserTabPool.swift` and `BrowserSheetView.swift` parse without errors. `BrowserResourceMonitor.swift` reports nested parse errors in an existing region around interpolation/closure syntax (the parser flags lines around the pre-existing termination log’s URL/host interpolation and surrounding `do/catch`); its root-level-error contract passes, matching the existing restart test’s weaker parse check. This is not a compiler/build verification.

No packaging, version, or manifest changes.
