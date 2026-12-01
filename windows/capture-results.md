# Selection capture: per-app results

Machine: Snapdragon X Zenbook A14, Windows 11 ARM64. Hotkey Ctrl+Alt+R pressed as real key events
(scan codes, held ~120 ms unless noted). "Capture" = time from hotkey to text; "TTFA" = time to
first audio. Text must match the selection exactly (whitespace-normalised).

| App | Result | Method | Capture ms | TTFA s | Details |
|---|---|---|---|---|---|
| Notepad | ok | UiAutomation | 58 | 0.599 | Notepad/Notepad; uia=focus:117(48ms) |
| Edge | ok | Clipboard | 405 | 0.581 | msedge/Chrome_WidgetWin_1; ctrl+c=117(122ms) |
| Chrome | ok | Clipboard | 392 | 0.625 | chrome/Chrome_WidgetWin_1; ctrl+c=117(122ms) |
| Chrome-LongHold | ok | Clipboard | 1784 | 0.466 | chrome/Chrome_WidgetWin_1; ctrl+c=117(134ms) |
| EdgePdf | ok | Clipboard | 424 | 0.482 | msedge/Chrome_WidgetWin_1; ctrl+c=118(131ms) |
| VSCode | ok | Clipboard | 417 | 0.574 | Code/Chrome_WidgetWin_1; ctrl+c=117(139ms) |
| Explorer | ok | UiAutomation | 14 | 0.369 | explorer/CabinetWClass; uia=focus:24(12ms) |
| Terminal | ok | UiAutomation | 4 | 0.583 | WindowsTerminal/CASCADIA_HOSTING_WINDOW_CLASS; uia=focus:120(3ms) |
| Console | ok | UiAutomation | 1 | 0.593 | cmd/ConsoleWindowClass; uia=focus:45(1ms) |
| Word | not testable here | | | | Desktop Word on this PC is Microsoft 365 Basic (view-only): a licence dialog covers every document, even read-only, so keys go to the dialog. Word is in the clipboard-first group with the other Office apps. |
| Claude desktop | see note | Clipboard (HP's own attempt) | 310 | 1.29 | Not driven by the test script: Claude's own window is off-limits to automated control. HP's earlier real attempt in the log captured 275 chars via Ctrl+C (claude/Chrome_WidgetWin_1). It uses the same Electron clipboard path that passes for VS Code, Chrome and Edge above. Please re-check by hand after the update. |

## Notes

- **ok** means the captured text matched the selection exactly and speech started.
- **Chrome-LongHold**: Ctrl+Alt+R held for 1.5 s. ReadAloud waits until the keys are released, then copies.
- **Terminal / Console**: read through UI Automation. Terminals never get Ctrl+C, because that would interrupt the shell. Ctrl+Insert is the fallback.
- Run with `scripts\app-capture-test.ps1` (add `-Fresh` to start a new table).
