---
title: HTTP server & protocol translation
parent: Under the hood
nav_order: 3
---

# HTTP server & protocol translation

The local API is a [Hummingbird 2](https://github.com/hummingbird-project/hummingbird) HTTP server, assembled in `APIServer` (`Sources/MLXServer/Server/APIServer.swift`). It listens on one port (default `11434`, matching Ollama so existing tooling works unchanged) and speaks three wire protocols side by side.

## The middleware stack

Every request flows through four middlewares before any controller sees it:

| Order | Middleware | Job |
|---|---|---|
| 1 | `CORSMiddleware` | Enforces the configured Origin allowlist |
| 2 | `SecurityMiddleware` | DNS-rebinding Host validation, authentication, role checks |
| 3 | `TelemetryMiddleware` | Writes the `request_telemetry` row (model, tokens, TTFT, TPS, peak memory, engine) |
| 4 | `TrafficInspectorMiddleware` | Opens a trace in the in-memory ring buffer |

`SecurityMiddleware` (`Sources/MLXServer/Server/Middlewares/SecurityMiddleware.swift`) is the most interesting:

- **DNS-rebinding protection** — the `Host`/`:authority` header must be loopback (`localhost`, `127.0.0.1`, `::1`) or in the configured `allowedHosts`; when network exposure is on, the machine's actual interface addresses (enumerated via `getifaddrs` + `getnameinfo`) and local Bonjour hostname are also accepted. A browser page at `evil.example` rebinding to your IP is rejected before routing.
- **Authentication** — `Bearer` tokens or `x-api-key` are resolved through a `tokenValidator` closure into `APIKeyRole` (`admin`, `inference`, `none`). Auth is optional on localhost but *mandatory* once `exposeToNetwork` is set.
- **Role enforcement** — admin endpoints (prefixes like `/api/delete`, `/api/storage`, `/api/kb`, `/api/lora`, `/api/inspector`, `/api/routing`, `/api/benchmarks`, `/api/ps`, `/api/stats`, `/api/hardware`, `/api/pull`) require the `admin` role; inference endpoints accept `inference` or `admin`.
- `/` and `/api/version` stay public so health checks and Ollama clients can probe liveness.

## Route table

```
GET  /                            → "Ollama is running" (health, public)
GET  /api/version                 → {"version":"0.1.30"} (public)

POST /v1/chat/completions         → OpenAI chat (SSE streaming)
POST /v1/completions              → OpenAI legacy completions
GET  /v1/models                   → OpenAI model list
POST /v1/embeddings               → OpenAI embeddings
POST /v1/rerank                   → rerank (Jina/Cohere-style)
POST /v1/audio/transcriptions      → audio → text
POST /v1/audio/speech              → text → audio

POST /v1/messages                 → Anthropic messages (SSE streaming)

GET  /api/tags                    → Ollama model list
POST /api/show                    → Ollama model info
POST /api/chat                    → Ollama chat (NDJSON streaming)
POST /api/generate                → Ollama generate (NDJSON streaming)
POST /api/pull                    → Ollama-compatible pull (proxies to HFDownloader)
POST /api/embed, /api/embeddings  → Ollama embeddings

GET/POST/DELETE /api/ps, /api/delete, /api/stats, /api/storage,
GET/POST /api/benchmarks…, /api/hardware/llmfit, /api/telemetry/hardware,
GET/POST/DELETE /api/kb/…, /api/lora/…, /api/inspector/traces,
GET/PUT/DELETE /api/routing/aliases               → management & CLI
```

## One pipeline, three protocols

The three chat controllers (`OpenAIChatController`, `AnthropicChatController`, `OllamaChatController` under `Sources/MLXServer/Controllers/`) are thin **adapters**. They each:

1. decode their protocol-specific DTO,
2. normalize messages/tools into the canonical model (`CanonicalChatMessage`, `CanonicalToolDefinition`),
3. run the same shared core: `ModelResolver` → lifecycle/load → `ToolBridgeCoordinator.prepare` → queue ticket → `engine.generate`,
4. re-serialize tokens into their protocol's streaming format.

Protocol differences are handled where they genuinely differ:

- **Streaming format**: OpenAI and Anthropic use SSE (`data: {json}\n\n`, terminated by `data: [DONE]` for OpenAI — see `SSEStreamWriter`); Ollama uses NDJSON, one JSON object per line, final object carrying `done: true` (`NDJSONStreamWriter`).
- **Anthropic prompt caching**: `cache_control` breakpoints in the request map to the engine's `cacheControlEnabled` mode, which drops the KV-cache block boundary from 256 tokens to 1 token so caches can form exactly at the marked breakpoints. The response then reports `cache_read_input_tokens` / `cache_creation_input_tokens` back in Anthropic's format.
- **Ollama `:latest` semantics**: model names normalize — the router strips `:latest` suffixes and aliases resolve first.
- **Sampling parameters**: each protocol's knobs (temperature, top_p, top_k, penalties, stop sequences, JSON response formats) map onto the shared `GenerationParameters` after sanitization.

## Model resolution and routing

Two actors sit in front of every request:

**`ModelRouter`** (`Sources/MLXServer/Routing/ModelRouter.swift`) holds alias routes persisted as JSON. An alias like `fast` → primary `mlx-community/Llama-3.2-3B-Instruct-4bit`, fallback `…-1B`, with optional sampling/context overrides and a `fallbackOnMemoryWarning` flag. Fallback is chosen automatically when the memory-pressure monitor reports warning/critical at resolution time — a *virtual* model that degrades to a lighter model when your Mac is squeezed. Self-referential aliases are rejected.

**`ModelResolver`** (`Sources/MLXServer/Routing/ModelResolver.swift`) then maps the (possibly aliased) name to a physical registered model: exact ID match, then case-insensitive exact/suffix/substring match against everything registered in storage pools (so `qwen2.5-coder` finds `mlx-community/Qwen2.5-Coder-14B-Instruct-4bit`). The resolution result carries the engine recommendation and any profile overrides into the controller.

## Streaming: SSE and NDJSON

`SSEStreamWriter`/`NDJSONStreamWriter` (`Sources/MLXServer/Streaming/`) are stateless helpers that format and push chunks. A streaming handler loops over the engine's `AsyncThrowingStream<GenerationToken>`:

- token text → protocol delta (OpenAI `choices[0].delta.content`, Anthropic `content_block_delta`, Ollama `message.content`),
- the final metrics-bearing token → usage/finish payload (and Anthropic `message_delta` with output tokens),
- aborts/errors → protocol-appropriate termination (SSE error event, NDJSON with `error`).

Because tokens are forwarded the moment the detokenizer yields text, TTFT measured at the engine equals TTFT measured at the client socket (minus local transport).

## Traffic Inspector

`TrafficInspectorStore` (`Sources/MLXServer/Inspector/TrafficInspectorStore.swift`) is an **in-memory ring buffer** (no unbounded growth, nothing hits disk). Each `TrafficTraceRecord` stores: method/endpoint, requested vs resolved model, matched alias and whether fallback was used, status code, client app, streaming flag, timing breakdown (`queueMs`, `prefillMs`, `decodeMs`, `ttftMs`, `totalMs`), cache-hit ratio, and a `ToolBridgeTrace` (detected dialect, whether the prompt bridge was used, reasoning block, detected tag kinds, and every JSON repair applied). When privacy mode is on, prompt/reasoning content is replaced with redaction markers before storage. `/api/inspector/traces` exposes the buffer with filters (`endpoint`, `errors_only`, `repaired_only`, `limit`).

## Discovery: Bonjour

`BonjourAdvertiser` (`Sources/MLXServer/Server/BonjourAdvertiser.swift`) advertises `_mlxstation._tcp` via a `NWListener` — but **only when network exposure and authentication are both enabled** (`shouldAdvertise`). The TXT record is deliberately minimal: API version, `openai,anthropic,ollama`, and the port. No tokens, no paths, no identifiers. Incoming connections to the advertisement listener are immediately cancelled — it exists purely for discovery; real traffic goes to the HTTP port.

Continue with [Model hub & downloads](hub).
