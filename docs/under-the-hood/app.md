---
title: App, daemon & CLI
parent: Under the hood
nav_order: 9
---

# App, daemon & CLI

One executable (`MLXStation`) is three products: a GUI app, a headless daemon, and the parent process of the bundled `mlxctl` CLI. This page covers how they're assembled and how `mlxctl` communicates with the daemon.

## The SwiftUI app

`MLXStationApp` (`Sources/MLXStationApp/App/MLXStationApp.swift`) declares three scenes:

- **`WindowGroup`** — the main window (Explorer, Downloads, Chat, Benchmarks, Training, Knowledge, Telemetry, Inspector, Settings sidebar).
- **`MenuBarExtra`** (window style) — live status: server state, loaded model, TPS. Its icon is a tiny state machine: `bolt.circle.fill` while generating, `exclamationmark.triangle.fill` on warnings, plain `cpu` at rest.
- **`Settings`** — the standard settings scene.

On launch, a `.task` builds the entire backend via `AppEnvironment.createDefault(...)` — daemon, database, server, downloader, all state objects. If that fails (e.g. disk full), it falls back to an **in-memory environment** so the app still opens and shows you the error, rather than dying at a splash screen.

### `AppEnvironment`: the observable composition root

`AppEnvironment` (`Sources/MLXStationApp/App/AppEnvironment.swift`, ~1,400 lines) is `@Observable` and holds every service plus all UI-facing state: model profiles, benchmark runs, download queue, MCP servers and tools, knowledge collections, telemetry snapshots and history, routing aliases, storage pools, cluster config, venv status. Views read it directly; nothing else needs to exist for the UI to work. Persistence of user preferences goes through `UserDefaults` via `didSet` hooks.

Two behaviors worth noting:

- **Thermal/battery-aware scheduling** — background work (benchmarks, downloads) pauses when `ThermalPowerMonitor` reports elevated thermal pressure or battery drops below a configurable threshold (25% default).
- **Telemetry polling** — hardware snapshots refresh at 1 s into a rolling history that feeds the FluidTop charts and `/api/telemetry/hardware` for `mlxctl top`.

### Quick Launcher

`QuickLauncherPanel` + `QuickLauncherController` register a **global hotkey** (via Carbon-style event tap) that pops a floating panel over whatever you're doing — pick a model, start chatting instantly. `NSApp.activate(ignoringOtherApps:)` handles focus; the hotkey unregisters cleanly on termination.

### App Intents

`MLXStationIntentRuntime` registers Shortcuts/App Intents (start/stop server, load model, run benchmark) against the live daemon and engine, so MLX Station actions compose with macOS automation.

## Headless mode

`MLXStation --headless` runs the same executable with zero UI:

- `AppDelegate` sets `NSApplication.setActivationPolicy(.accessory)` (no Dock icon),
- all windows are ordered out,
- the same `AppEnvironment` boots and the HTTP server starts exactly as in GUI mode,
- `applicationShouldHandleReopen` refuses to show windows (returning `false`), so a stray dock click doesn't resurrect the UI,
- termination runs a graceful shutdown (server, monitors, slot pool, DB) with a 3-second bounded wait — launchd gets a clean exit, not a SIGKILL.

The headless binary also parses server startup options from the process environment (`ServerStartupOptions.fromProcessInfo()`: port override, exposure override, with validation warnings printed to stderr).

### The LaunchAgent

`mlxctl service install` writes `~/Library/LaunchAgents/com.mlxstation.daemon.plist` pointing at the installed app binary with `--headless`, unloads any previous agent, then `launchctl load -w`s it. `mlxctl service status` checks both the plist and a live ping. This is how MLX Station survives logouts and runs before any user logs in to the GUI — the daemon owns the server; the GUI app, when you open it, attaches to the same stack in its own process.

## `mlxctl`

`mlxctl` (`Sources/mlxctl/MLXControlCommand.swift`) is a Swift ArgumentParser tree:

```
mlxctl run <model>       interactive chat (streaming, live TPS overlay)
mlxctl pull <repo>       download (progress bar, resumable)
mlxctl ls / ps           models on disk / models in memory
mlxctl rm <model>        delete
mlxctl stats             usage summaries from request telemetry
mlxctl top               FluidTop in the terminal
mlxctl bench             run benchmarks
mlxctl storage           manage storage pools
mlxctl kb                knowledge-base management and queries
mlxctl integrate         symlink the bundled CLI into ~/.local/bin
mlxctl service           LaunchAgent install/uninstall/status
```

Global options: `--host` (default `http://127.0.0.1:11434`, or `$MLX_HOST`) and `--api-key` (or `$MLX_STATION_API_KEY`) — the CLI is *just another client* of the public HTTP API.

### How it talks

`DaemonAPIClient` (`Sources/mlxctl/Client/DaemonAPIClient.swift`) is a URLSession client: `ping()` probes `/api/version` (2 s timeout) with a `/` fallback; chat uses `POST /v1/chat/completions` with `stream: true` and a `StreamingDecoder` that parses SSE incrementally; pull consumes Ollama-style NDJSON progress. There is no IPC, no XPC, no shared database — `mlxctl` never links MLXCore's daemon internals, which is exactly why it also works against a remote daemon over SSH tunnels (`MLX_HOST=user@host` port-forwarding).

### Terminal UI

The CLI side has its own rendering kit (`Sources/mlxctl/TerminalUI/`): `ANSIColor`, `ProgressBar` (with byte counters and ETA), `TableRenderer`, `LiveMetricsOverlay` (a bottom-docked TPS/TTFT/vram strip that redraws under streaming output), and `FluidTopRenderer` — a terminal FluidTop that polls `/api/telemetry/hardware` once per second and repaints CPU/GPU/ANE/power panels in place.

### Bundling

`mlxctl` ships inside the app bundle (`MLXStation.app/Contents/MacOS/mlxctl`). `mlxctl integrate` (or the Settings → Integrations button) symlinks it into `~/.local/bin`. Because the CLI speaks only HTTP, the bundled copy works against any running instance, including the LaunchAgent daemon.

## Localization

The app ships English and Polish (`AppLanguage`/`AppLocale`), selectable in Settings; every view receives the environment's locale, and `AppEnvironment.currentLanguage` drives both UI strings and localized formatting.

---

That's the full tour. Back to [Under the hood](../under-the-hood/) or the [home page](../).
