---
title: Architecture overview
parent: Under the hood
nav_order: 1
---

# Architecture overview

MLX Station is one Swift package with six libraries/executables, plus a Python sidecar. Everything runs in a single OS process (the app or the headless daemon); the only extra process is the managed Python inference subprocess, spawned on demand.

## Module map

The dependency graph in `Package.swift` is strictly layered — upper modules may only depend on lower ones:

```
┌────────────────────────────────────────────────────────────┐
│  MLXStationApp  (SwiftUI app, menu bar, quick launcher)    │
│  mlxctl         (CLI, talks to the server over HTTP)        │
├────────────────────────────────────────────────────────────┤
│  MLXServer      (Hummingbird HTTP server + controllers)     │
├───────────────────────┬────────────────────────────────────┤
│  MLXInference         │  MLXHub                            │
│  (engines, queue,     │  (Hugging Face client +            │
│   tools, MCP)         │   downloader)                      │
├───────────────────────┴────────────────────────────────────┤
│  MLXCore  (daemon, storage, telemetry, security, RAG, DB)  │
└────────────────────────────────────────────────────────────┘
         PythonRuntime/runner.py  (sidecar subprocess)
```

| Module | What lives there |
|---|---|
| `MLXCore` | `MLXDaemon` (the composition root), GRDB database (`DatabaseManager`, migrations), `StoragePoolManager`, `DiskKVCacheManager`, `ModelSlotPool`, `ModelLifecycleManager`, all Apple Silicon monitors, `SecretStore`, `SecretRedactor`, `KnowledgeBaseService` (RAG), `LLMFitEstimator` |
| `MLXInference` | `MLXSwiftEngine`, `PythonMLXEngine`, `AdaptiveInferenceEngine`, `InferenceRequestQueue`, `ContinuousBatchScheduler`, the entire tool-calling bridge (`ToolDialectDetector`, `ToolPromptCompiler`, `ToolCallStreamParser`, `JSONRepairEngine`, `StructuredJSONLogitProcessor`), `MCPClientManager`, `MLXSwiftEmbeddingEngine`, `LoRATrainingService`, `BenchmarkRunner` |
| `MLXHub` | `HFHubClient` (search, pagination, model cards), `HFDownloader` (resumable downloads, checksums), HF DTOs |
| `MLXServer` | `APIServer` (Hummingbird router + middleware stack), protocol controllers for OpenAI/Anthropic/Ollama, `ModelRouter`/`ModelResolver`, `TrafficInspectorStore`, SSE/NDJSON stream writers, `BonjourAdvertiser`, `SecurityMiddleware`, `CORSMiddleware` |
| `MLXStationApp` | SwiftUI scenes, `AppEnvironment` (the observable composition root for the UI), `AppDelegate` with `--headless` support, Menu Bar extra, Quick Launcher, App Intents, all views |
| `mlxctl` | `MLXControlCommand` (ArgumentParser tree), `DaemonAPIClient` (HTTP client), terminal UI (ANSI colors, `FluidTopRenderer`, progress bars) |
| `PythonRuntime` | `runner.py` — a single-file, dependency-light JSON-RPC server over a Unix domain socket that wraps `mlx_lm` / `mlx_vlm` / `mlx_audio` |

## Process model

There are three ways the stack can run:

1. **GUI app** (`MLXStation` executable). SwiftUI `WindowGroup` + `MenuBarExtra` + `Settings` scenes (see `Sources/MLXStationApp/App/MLXStationApp.swift`). The HTTP server, the inference engine, and the database all live inside the app process.
2. **Headless daemon** — same executable launched with `--headless`. `AppDelegate.applicationDidFinishLaunching` switches `NSApp.setActivationPolicy(.accessory)`, orders out every window, and boots the identical `AppEnvironment` without any UI. This is what the LaunchAgent (`com.mlxstation.daemon`, installed by `mlxctl service install`) runs.
3. **`mlxctl`** — a separate process. It never links the inference stack; it is a plain HTTP client against `http://127.0.0.1:11434` (or `$MLX_HOST`), speaking the same public API as any other client.

The Python sidecar is launched per loaded Python-engine model: `SubprocessManager` spawns `venv/bin/python3 runner.py --socket /tmp/mlx_station_<uuid>.sock`, waits up to 5 seconds for the socket file to appear, and then exchanges newline-delimited JSON frames with `runner.py` over the Unix domain socket (16 MB per-frame cap). Cluster mode adds a hostfile argument and launches through `mlx.launch` instead.

## Where state lives

Everything MLX Station persists is under `~/.mlx-station/` (`DatabaseManager.defaultDirectoryURL`):

```
~/.mlx-station/
├── mlx_telemetry.sqlite     # GRDB database (WAL mode)
├── knowledge.sqlite         # separate DB for RAG collections
├── models/                  # default storage pool for downloaded models
├── kv_cache/               # disk-backed KV cache (safetensors + JSON metadata)
└── venv/                    # managed Python virtual environment
```

`mlx_telemetry.sqlite` holds: `storage_pools`, `registered_models`, `request_telemetry` (per-request TTFT/TPS/token counts), `chat_sessions`/`chat_messages`, `model_profiles` (per-model inference settings — temperature, KV quantization, draft model, pinning, …), `benchmark_runs`/`benchmark_results`, and `tool_call_audit` (redacted tool-call history). Schema evolution goes through GRDB's `DatabaseMigrator` (v1 → v8 in `Sources/MLXCore/Telemetry/Migrations/DatabaseMigrations.swift`).

Secrets do **not** live on disk in the normal case: `SecretStore` writes the admin key, inference key, and Hugging Face token into the macOS Keychain (service `com.arturkowynia.mlxstation`), with a `0600`-permission file fallback if the Keychain is unavailable (or in-memory storage for tests).

## The composition root: `MLXDaemon`

`MLXDaemon` (`Sources/MLXCore/Daemon/MLXDaemon.swift`) wires the whole backend:

- creates the database and all repositories,
- builds the `StoragePoolManager` and `DiskKVCacheManager`,
- constructs `ModelSlotPool` (LRU residency), `ModelLifecycleManager` (keep-alive for the currently loaded model),
- starts three monitors: `SystemResourceMonitor`, `MemoryPressureMonitor`, `ThermalPowerMonitor`, plus `AppleSiliconTelemetryMonitor`,
- and — critically — wires **memory-pressure reactions**:
  - *warning* → halve the model keep-alive duration (clamped to 15–60 s) and evict the oldest inactive unpinned slot;
  - *critical* → evict every unpinned slot and unload the currently loaded model.

This is the mechanism that keeps a 16 GB Mac from swapping when a second model is requested: the OS kernel's memory-pressure notification is the trigger, and the slot pool is the actuator.

## End-to-end request flow

Here is the life of one `POST /v1/chat/completions` request:

```
client (curl / mlxctl / any OpenAI SDK)
   │  HTTP :11434
   ▼
┌─ Hummingbird server (MLXServer/APIServer) ────────────────────────────┐
│ 1. CORSMiddleware            — allowlist check on Origin               │
│ 2. SecurityMiddleware        — Host header check (DNS rebinding),      │
│                                Bearer/x-api-key → APIKeyRole           │
│ 3. TelemetryMiddleware       — request log row (prompt/completion      │
│                                tokens, TTFT, TPS, peak memory)         │
│ 4. TrafficInspectorMiddleware — ring-buffer trace entry                │
│ ▼                                                                      │
│ 5. OpenAIChatController                                               │
│    a. decode ChatCompletionRequest DTO                                 │
│    b. ModelResolver.resolve(name)                                      │
│       → ModelRouter aliases → fallback rules → registered model match  │
│    c. load model if needed: ModelLifecycleManager + slot pool +        │
│       AdaptiveInferenceEngine (Swift engine ⇄ Python engine)           │
│    d. ToolBridgeCoordinator.prepare(...)                               │
│       → ToolDialectDetector (chat-template sniffing)                   │
│       → ToolPromptCompiler + ToolSchemaOptimizer (SLM budget)           │
│    e. InferenceRequestQueue.acquire(ticket)                            │
│    f. engine.generate(...) → AsyncThrowingStream<GenerationToken>     │
│       → ToolCallStreamParser normalizes tool dialects mid-stream      │
│       → response_format json_schema → grammar-constrained decoding    │
│    g. tokens → SSEStreamWriter ("data: {...}\n\n" … "data: [DONE]")   │
│ 7. TrafficInspectorStore finalizes the trace (timings, cache hits,     │
│    tool-bridge repairs, alias used, redacted error)                   │
└────────────────────────────────────────────────────────────────────────┘
```

Key points about the flow:

- **One queue, per-model concurrency.** `InferenceRequestQueue` hands out tickets; requests for the *same* batchable model may run concurrently (up to 4 by default), while requests for a different model wait. VLM requests always serialize (see [Inference engines](inference)).
- **Translation happens once, at the edge.** All three wire protocols (OpenAI, Anthropic, Ollama) normalize into the same canonical internal representation (`CanonicalChatMessage`, `CanonicalToolDefinition`) before they ever touch an engine. An Anthropic `system` block, an Ollama `system` field, and an OpenAI `system` message all become the same thing.
- **Streaming is native, not buffered.** Tokens are yielded from the engine as an `AsyncThrowingStream` and serialized to the socket as they arrive; nothing waits for generation to finish except non-streaming requests.
- **Observability is a side effect.** The telemetry row, the inspector trace, and the tool-call audit are all written by middleware/controllers, redacted through `SecretRedactor` before storage.

## Concurrency model

- Swift concurrency throughout; no hand-rolled thread pools. Long-lived state is in actors (`HFDownloader`, `ModelRouter`, `DiskKVCacheManager`, `MCPClientManager`, `PythonVenvManager`, `MemoryPressureMonitor`, `SecretStore`, `DatabaseManager` …).
- The UI is driven by a single `@Observable AppEnvironment` (on the main actor) that polls engine status, telemetry (1 s default), and slot state via `Task`s — the views never touch actors directly.
- Generation runs inside the engine actors. The Swift engine wraps each generation in a `Task` it keeps a handle to, so `abortGeneration()` can set an atomic abort flag *and* cancel the task, breaking the token loop within one iteration.
- The Python engine is fully asynchronous from the app's perspective: the socket client is an actor, and responses arrive as a stream of `IPCResponse` events (`token`, `done`, `aborted`, `error`).

## What deliberately is *not* here

- No Docker, no containers — the Python environment is a managed venv created with `uv` (or `python3 -m venv`) inside `~/.mlx-station/venv`, created on demand from Settings.
- No separate database server — SQLite via GRDB with WAL.
- No model server fork — a single Hummingbird event loop handles all protocols; inference is scheduled off the request path through the queue.

Continue with [Inference engines](inference) for what happens inside step 6.
