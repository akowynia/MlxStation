---
title: Security model
parent: Under the hood
nav_order: 8
---

# Security model

MLX Station runs a local HTTP server that can execute inference, download models, manage storage volumes, and invoke external MCP tools. That combination deserves a real security posture, and the code has one. The design principles: **localhost is safe by default, exposure requires auth, secrets never touch disk or logs, and everything that fetches remote content validates where it's fetching from.**

## Secrets: Keychain first

`SecretStore` (`Sources/MLXCore/Security/SecretStore.swift`) manages exactly three secrets: the admin API key, the inference API key, and the Hugging Face token.

- Primary storage is the macOS **Keychain** (service `com.arturkowynia.mlxstation`).
- If the Keychain is unavailable, secrets fall back to a `0600`-permission file under `~/.mlx-station/` — and are removed from the fallback as soon as Keychain writes succeed again.
- API keys are generated with `SecRandomCopyBytes` (32 bytes, base64url, prefixed `mlxs_adm_`/`mlxs_inf_` by role).
- Token validation uses **timing-safe comparison** (`timingSafeEquals`) — no early-exit string compare that could leak key material via response-time side channels.
- Tests use in-memory storage; nothing real ever needs a Keychain in CI.

## Authentication and roles

`SecurityConfiguration` + `SecurityMiddleware` (see [HTTP server](server#the-middleware-stack)):

- **Default**: no auth on localhost. A local server you started for yourself shouldn't demand a key.
- **The moment `exposeToNetwork` is on, auth is mandatory** — `isAuthRequired` is derived (`exposeToNetwork || requireAuthOnLocalhost`), not configured. You cannot build an unauthenticated LAN-exposed server.
- Two roles: `inference` (chat/completions/embeddings/audio) and `admin` (storage, models, KB, LoRA, inspector, routing, benchmarks, `/api/ps`, `/api/stats`). The middleware enforces the role against the endpoint prefix table before routing.
- **DNS-rebinding protection**: the Host header must be loopback, explicitly allowed, or (when exposed) one of the machine's real interface addresses/hostname. This kills the classic rebinding attack where a public page you visit resolves to `127.0.0.1:11434` and script-drives your unauthenticated local server.

## SSRF and credential hygiene

Every component that follows remote URLs has a guard:

- **HF downloads**: the auth delegate strips the `Authorization` header on any redirect that leaves the allowed host — tokens are never forwarded to CDN or third-party hosts.
- **HF pagination**: next-page URLs from `Link` headers are accepted only if they stay on the allowed base host.
- **MCP**: `resolveExecutableURL` validates configured commands before spawning; stdio servers get resource limits and their stderr is captured *redacted*.
- **KB ingestion**: document file URLs must resolve inside allowed roots (no `../`, no symlink escapes) before being read.
- **KV cache paths**: `DiskKVCacheManager` runs path-traversal and symlink checks on every cache write, and cache dirs from request parameters (`diskCacheDir`) are rejected if they contain `..` or NUL bytes.
- **Model IDs**: `StoragePoolManager.validateSafeModelId` rejects IDs that could escape the pool directory (this is what stops `modelId = "../../Documents"` from becoming a filesystem write).
- **Redirect chain**: model downloads that cross hosts do so without credentials (see above), and all HTTP error statuses surface as typed failures rather than being written blindly.

## Redaction everywhere

`SecretRedactor` (`Sources/MLXCore/Security/SecretRedactor.swift`) is applied to logs, traces, audit rows, and error messages before persistence or display. It recognizes: `Bearer …` headers, `sk-…`, `hf_…`, `ghp_…`/`github_pat_…`, `mlxs_adm_/inf_/sess_…` tokens, AWS `AKIA…` access keys, and key/value pairs (`"api_key": "…"`, `password=…` etc.) in both JSON and query-string shapes — with a 4 KB truncation cap. The Traffic Inspector's **privacy mode** goes further, dropping prompt and reasoning content from traces entirely, leaving only the structural metadata (timings, models, tool-bridge diagnostics).

Tool-call audit rows store **redacted arguments only** — you can see *which* tool was called with what shape, not the secrets that may have been inside the arguments.

## Network exposure rules

- **CORS**: origins must be on the configured allowlist (`CORSMiddleware`); default is closed.
- **Bonjour discovery**: advertised only when exposure *and* auth are enabled; the TXT record contains only version/protocols/port — no identifiers, no paths, no tokens (see [server](server#discovery-bonjour)).
- **Admin plane**: even with a valid inference key, the management endpoints stay admin-only.
- **Cluster hostfiles**: generated hostfile JSON is written `0600` to a temp path.

## What is deliberately left open

`GET /` and `GET /api/version` respond without auth (Ollama client compatibility and liveness probes), but leak nothing beyond "running" and a version string. The inference surface on localhost without auth is a UX trade-off: it's the same trust model as every other local model server (Ollama, llama.cpp server), with the option to require auth locally (`requireAuthOnLocalhost`) when you want it.

Continue with [App, daemon & CLI](app).
