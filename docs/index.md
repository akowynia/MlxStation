---
title: MLX Station
description: Native macOS workstation & local LLM server for Apple Silicon
layout: home
nav_order: 1
---

<p align="center">
  <img src="images/app-icon.png" alt="MLX Station Icon" width="128" height="128" />
</p>

# MLX Station

**Native macOS Workstation & Local LLM Server for Apple Silicon**

MLX Station is a native SwiftUI macOS application, headless daemon, and CLI (`mlxctl`) for discovering, downloading, running, benchmarking, and serving local LLMs, VLMs, embeddings, and audio models on Apple Silicon using **MLX**.

It provides drop-in compatibility for **OpenAI** (`/v1/*`), **Anthropic** (`/v1/messages`), and **Ollama** (`/api/*`) clients, alongside real-time Apple Silicon hardware telemetry, universal tool-calling translation, MCP integration, local RAG knowledge bases, and security-first defaults.

[Get started](#get-started){: .btn .btn-blue .fs-5 .mb-4 .mb-md-0 .mr-2 }
[Under the hood](under-the-hood/){: .btn .btn-green .fs-5 .mb-4 .mb-md-0 .mr-2 }
[Dokumentacja po polsku](pl/){: .btn .btn-purple .fs-5 .mb-4 .mb-md-0 }

---

## What's inside

- **Native macOS experience** — full SwiftUI desktop app, Menu Bar status extra, Quick Launcher hotkey panel, App Intents, and optional `--headless` daemon mode with Bonjour discovery.
- **Dual inference engines** — run models natively through **mlx-swift** or via a managed **Python MLX** virtual environment (`mlx-lm`, `mlx-vlm`, and audio/speech runtimes).
- **Multi-protocol local API** — a built-in Hummingbird HTTP server speaking OpenAI, Anthropic, and Ollama wire formats, with SSE streaming everywhere.
- **Universal tool calling & MCP** — automatic dialect detection, structured JSON grammar decoding/repair, and a Model Context Protocol client with human-in-the-loop approval.
- **Hugging Face MLX explorer** — search, filter, and sort MLX models with **LLMFit** hardware memory estimation and multi-volume storage pools.
- **Multi-model residency** — LRU slot pool with pinned models, continuous batch scheduling, and disk-backed KV cache.
- **Local RAG & LoRA fine-tuning** — built-in knowledge base collections with reranking, plus local LoRA training, conversion, and quantization.
- **Apple Silicon telemetry (`FluidTop`)** — real-time unified memory pressure, TPS/TTFT history, CPU/GPU/ANE utilization, per-core bars, and SoC power.
- **Security by design** — Keychain-backed secrets, optional localhost auth, mandatory auth on LAN exposure, CORS allowlists, SSRF host validation, and automatic secret redaction.

## Under the hood

The [Under the hood](under-the-hood/){: .text-center } section is a deep technical walkthrough of the entire stack:

1. [Architecture overview](under-the-hood/architecture) — modules, processes, and data flow
2. [Inference engines](under-the-hood/inference) — mlx-swift, the managed Python runtime, batching, slots, and the KV cache
3. [HTTP server & protocol translation](under-the-hood/server) — Hummingbird, OpenAI/Anthropic/Ollama adapters, and SSE streaming
4. [Model hub & downloads](under-the-hood/hub) — Hugging Face search, LLMFit memory estimation, and the download pipeline
5. [Apple Silicon telemetry](under-the-hood/telemetry) — how FluidTop reads memory pressure, GPU/CPU/ANE, and power
6. [Tool calling & MCP](under-the-hood/tools-mcp) — dialect detection, grammar decoding, and the approval loop
7. [Knowledge bases & RAG](under-the-hood/rag) — chunking, embeddings, vector storage, and reranking
8. [Security model](under-the-hood/security) — Keychain, auth, CORS, SSRF, and secret redaction
9. [App, daemon & CLI](under-the-hood/app) — SwiftUI app, headless daemon, LaunchAgent, and how `mlxctl` talks to it all

## Get started

### Download

Grab `MLXStation-<version>-arm64.dmg` (and its `.sha256`) from the [Releases](https://github.com/akowynia/MlxStation/releases) page, verify, and drag into **Applications**:

```bash
shasum -a 256 -c MLXStation-<version>-arm64.dmg.sha256
xattr -cr /Applications/MLXStation.app   # if Gatekeeper warns about the ad-hoc signature
```

### The `mlxctl` CLI

```bash
mlxctl ls                # list downloaded models
mlxctl run <model-id>    # start an interactive chat session
mlxctl pull <hf-repo>    # download an MLX model from Hugging Face
mlxctl top               # live FluidTop Apple Silicon monitor
mlxctl bench             # run throughput benchmarks
mlxctl service status    # background LaunchAgent status
```

### Local APIs

```bash
curl http://127.0.0.1:11434/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{
    "model": "mlx-community/Llama-3.2-3B-Instruct-4bit",
    "messages": [{"role": "user", "content": "Hello from Apple Silicon!"}]
  }'
```

Point any OpenAI-, Anthropic-, or Ollama-compatible client at `http://127.0.0.1:11434` and it just works.

### Build from source

Requirements: Apple Silicon Mac, macOS 14+, Swift 6+.

```bash
swift build
swift test
./build_dmg.sh --release --no-open
```

---

## Documentation languages

- [English documentation](under-the-hood/) (this site)
- [Dokumentacja po polsku](pl/) — pełna polska wersja z dokładnym opisem działania pod maską
