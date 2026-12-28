<p align="center">
  <img src="docs/images/app-icon.png" alt="MLX Station Icon" width="128" height="128" />
</p>

<h1 align="center">MLX Station</h1>

<p align="center">
  <strong>Native macOS Workstation & Local LLM Server for Apple Silicon</strong>
</p>

<p align="center">
  <img alt="Platform" src="https://img.shields.io/badge/platform-macOS%2014%2B%20(Apple%20Silicon)-black?style=flat-square&logo=apple" />
  <img alt="Swift" src="https://img.shields.io/badge/Swift-6.0%2B-F05138?style=flat-square&logo=swift&logoColor=white" />
  <img alt="License" src="https://img.shields.io/badge/license-MIT-blue?style=flat-square" />
  <a href="https://akowynia.github.io/MlxStation/"><img alt="Documentation" src="https://img.shields.io/badge/docs-GitHub%20Pages-12100E?style=flat-square" /></a>
</p>

---

**MLX Station** is a native SwiftUI macOS application, headless daemon, and CLI (`mlxctl`) for discovering, downloading, running, benchmarking, and serving local LLMs, VLMs, embeddings, and audio models on Apple Silicon using **MLX**.

It provides drop-in compatibility for **OpenAI** (`/v1/*`), **Anthropic** (`/v1/messages`), and **Ollama** (`/api/*`) clients, alongside real-time Apple Silicon hardware telemetry, universal tool-calling translation, MCP integration, local RAG knowledge bases, and security-first defaults.

## Documentation

Full technical documentation is hosted on GitHub Pages at **[akowynia.github.io/MlxStation](https://akowynia.github.io/MlxStation/)** — available in [English](https://akowynia.github.io/MlxStation/) and [Polish](https://akowynia.github.io/MlxStation/pl/).

The [Under the hood](https://akowynia.github.io/MlxStation/under-the-hood/) section is a deep dive into how everything actually works:

- [Architecture overview](https://akowynia.github.io/MlxStation/under-the-hood/architecture) — modules, processes, and the end-to-end request flow
- [Inference engines](https://akowynia.github.io/MlxStation/under-the-hood/inference) — mlx-swift, the managed Python runtime, batching, model slots, and the disk-backed KV cache
- [HTTP server & protocol translation](https://akowynia.github.io/MlxStation/under-the-hood/server) — middleware stack and the OpenAI/Anthropic/Ollama adapters
- [Model hub & downloads](https://akowynia.github.io/MlxStation/under-the-hood/hub) — Hugging Face search, **LLMFit** memory estimation, and the download pipeline
- [Apple Silicon telemetry](https://akowynia.github.io/MlxStation/under-the-hood/telemetry) — Mach, Metal, and rootless IOReport behind **FluidTop**
- [Tool calling & MCP](https://akowynia.github.io/MlxStation/under-the-hood/tools-mcp) — dialect detection, JSON grammar decoding, and the approval loop
- [Knowledge bases & RAG](https://akowynia.github.io/MlxStation/under-the-hood/rag) — chunking, embeddings, FTS5, and reciprocal rank fusion
- [Security model](https://akowynia.github.io/MlxStation/under-the-hood/security) — Keychain, auth roles, DNS-rebinding protection, and secret redaction
- [App, daemon & CLI](https://akowynia.github.io/MlxStation/under-the-hood/app) — SwiftUI app, headless mode, LaunchAgent, and `mlxctl`

Polish version: [Pod maską](https://akowynia.github.io/MlxStation/pl/pod-maska/) — pełny przewodnik techniczny po polsku.

The documentation sources live in [`docs/`](docs/) and are rebuilt automatically on every push to `main` (`.github/workflows/pages.yml`).

## Key Features

- **Native macOS Experience**: Full SwiftUI desktop app, Menu Bar status extra, Quick Launcher hotkey panel, App Intents, and optional `--headless` daemon mode with Bonjour discovery.
- **Dual Inference Engines**: Run models natively through **mlx-swift** or via a managed **Python MLX** virtual environment (`mlx-lm`, `mlx-vlm`, and audio/speech runtimes).
- **Multi-Protocol Local API**: Built-in Hummingbird HTTP server compatible with:
  - OpenAI API (`/v1/chat/completions`, `/v1/embeddings`, `/v1/audio/*`, `/v1/models`)
  - Anthropic API (`/v1/messages` with prompt caching control)
  - Ollama API (`/api/chat`, `/api/generate`, `/api/tags`, `/api/pull`)
- **Universal Tool Calling & MCP**: Automatic dialect detection, structured JSON grammar decoding / repair, and a built-in Model Context Protocol (MCP) client with interactive human-in-the-loop approval.
- **Hugging Face MLX Explorer**: Search, filter, and sort MLX models by quantization, family, parameter count, and category with automatic **LLMFit** hardware memory estimation and multi-volume storage pools.
- **Multi-Model Residency & Scaling**: LRU model slot pool with pinned models, continuous batch scheduling, disk-backed KV cache, and distributed cluster node configuration.
- **Local RAG & LoRA Fine-Tuning**: Built-in knowledge base collections with reranking, plus local LoRA adapter training and model conversion/quantization workflows.
- **Apple Silicon Telemetry (`FluidTop`)**: Real-time Unified Memory pressure gauge, TPS/TTFT history charts, CPU/GPU/ANE utilization, per-core bars, and SoC power monitoring.
- **Traffic Inspector & Routing**: In-memory ring buffer tracing API requests, cache hit ratios, timings, and tool-bridge diagnostics, paired with alias routing and fallback rules.
- **Powerful CLI (`mlxctl`)**: Manage models, run interactive chats, stream telemetry (`mlxctl top`), run benchmarks, manage storage pools, query knowledge bases, and control the background service.
- **Security by Design**: Keychain-backed secret storage, optional localhost authentication, mandatory auth on LAN exposure, configurable CORS allowlists, SSRF host validation, privacy mode, and automatic secret redaction in logs and traces.
- **Localized UI**: Built-in English and Polish localization.

## Screenshots

### Hugging Face MLX Explorer
Search and filter MLX models with hardware RAM fit indicators, quantization filters, and multi-volume download targets.

![Hugging Face MLX Explorer](docs/screenshots/explorer.png)

### Interactive Chat
Chat directly with local models with formatted Markdown, code blocks, live TPS/TTFT metrics, thinking traces, and MCP tool approval.

![Interactive Chat](docs/screenshots/chat.png)

### System Telemetry & Apple Silicon Hardware Monitor (`FluidTop`)
Track Unified Memory allocation, token generation throughput, CPU/GPU/ANE utilization, SoC power draw, and per-model usage.

![System Telemetry and FluidTop Hardware Monitor](docs/screenshots/telemetry.png)

### Downloaded Models & Slot Management
Inspect installed models, configure per-model inference profiles, manage active memory slots, scan Ollama libraries, and convert/quantize checkpoints.

![Downloaded Models and Slot Management](docs/screenshots/models.png)

### Traffic Inspector & Routing
Monitor live API requests across OpenAI, Anthropic, and Ollama endpoints with timing breakdowns, prompt/reasoning inspection, and secret redaction.

![Traffic Inspector and Routing](docs/screenshots/inspector.png)

### Settings & Integrations
Configure the server port, security policies, Hugging Face gated-model tokens, Python MLX environment, cluster nodes, and CLI installation.

![Settings and Integrations](docs/screenshots/settings.png)

## Installation

### Download from GitHub Releases (Recommended)

1. Download `MLXStation-<version>-arm64.dmg` and its checksum file `MLXStation-<version>-arm64.dmg.sha256` from the [Releases](https://github.com/akowynia/MlxStation/releases) page.
2. Verify file integrity before opening:
   ```bash
   shasum -a 256 -c MLXStation-<version>-arm64.dmg.sha256
   ```
3. Open the `.dmg` file and drag **MLX Station** into **Applications**.
4. **Gatekeeper Note**: Community builds are ad-hoc signed. If macOS prevents opening on first launch, remove the quarantine attribute or allow it in **System Settings → Privacy & Security → Open Anyway**:
   ```bash
   xattr -cr /Applications/MLXStation.app
   ```

### Installing the `mlxctl` CLI

You can install `mlxctl` into `~/.local/bin` directly from **Settings → Integrations** inside the app, or copy it from the app bundle:

```bash
mkdir -p ~/.local/bin
ln -sf /Applications/MLXStation.app/Contents/MacOS/mlxctl ~/.local/bin/mlxctl
```

## Quick Start

### Using `mlxctl`

```bash
mlxctl ls                        # List downloaded models
mlxctl ps                        # Show currently loaded models in memory
mlxctl run <model-id>            # Start an interactive chat session
mlxctl pull <hf-repo-id>         # Download an MLX model from Hugging Face
mlxctl top                       # Launch live FluidTop Apple Silicon monitor
mlxctl bench                     # Run throughput benchmarks
mlxctl service status            # Inspect background LaunchAgent status
```

### OpenAI-Compatible API

```bash
curl http://127.0.0.1:11434/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{
    "model": "mlx-community/Qwen2.5-Coder-14B-Instruct-4bit",
    "messages": [{"role": "user", "content": "Hello from Apple Silicon!"}],
    "stream": false
  }'
```

### Anthropic-Compatible API

```bash
curl http://127.0.0.1:11434/v1/messages \
  -H "Content-Type: application/json" \
  -d '{
    "model": "mlx-community/Qwen2.5-Coder-14B-Instruct-4bit",
    "max_tokens": 256,
    "messages": [{"role": "user", "content": "Explain unified memory in two sentences."}]
  }'
```

### Ollama-Compatible API

```bash
curl http://127.0.0.1:11434/api/chat \
  -H "Content-Type: application/json" \
  -d '{
    "model": "mlx-community/Llama-3.2-3B-Instruct-8bit",
    "messages": [{"role": "user", "content": "Write a haiku about Metal shaders."}],
    "stream": false
  }'
```

## Building from Source

Requirements: macOS 14.0+ on Apple Silicon and Swift 6.0+ (Xcode 16+ or Command Line Tools).

```bash
# Build all libraries, MLXStation app, and mlxctl CLI
swift build

# Run the test suite
swift test

# Build and package a release DMG without opening Finder
./build_dmg.sh --release --no-open
```

The packaged DMG and its SHA-256 checksum are written to `dist/`.

## Publishing a DMG Release

MLX Station supports both automated GitHub Actions releases and local publishing through the GitHub CLI (`gh`).

### Option 1: GitHub Actions (Automated)

Push a SemVer tag matching `v*.*.*`:

```bash
git tag -a v1.0.0 -m "Release v1.0.0"
git push origin v1.0.0
```

The `.github/workflows/release.yml` workflow builds the macOS arm64 release on `macos-15`, runs `swift test`, packages `MLXStation-<version>-arm64.dmg` with its `.sha256` checksum, and publishes the GitHub Release. You can also trigger it manually via **Actions → Release DMG → Run workflow**.

### Option 2: Local GitHub CLI (`gh`) Script

Authenticate once with `gh auth login`, then run:

```bash
# Preview build, checksum verification, and release command without publishing
./scripts/release_dmg.sh v1.0.0 --dry-run

# Build, verify, tag, and publish the DMG release to GitHub
./scripts/release_dmg.sh v1.0.0

# Optional flags: --draft, --prerelease, --skip-tests, --notes-file <file>, --repo <owner/repo>
```

To sign with a Developer ID certificate instead of ad-hoc signing, export `CODESIGN_IDENTITY` before running the build or release script:

```bash
CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./scripts/release_dmg.sh v1.0.0
```

## Requirements

- **Hardware**: Apple Silicon Mac (M1 / M2 / M3 / M4 series or newer)
- **OS**: macOS 14.0 (Sonoma) or later
- **Optional**: Python 3.10+ for the managed Python MLX backend (VLM, audio, LoRA training, and model conversion)

## License

This project is licensed under the [MIT License](LICENSE). Copyright © 2026 Artur Kowynia.
