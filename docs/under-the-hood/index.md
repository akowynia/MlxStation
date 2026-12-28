---
title: Under the hood
layout: home
nav_order: 10
has_children: true
permalink: /under-the-hood/
---

# Under the hood

This section is a deep technical walkthrough of how MLX Station actually works — not a feature list, but the mechanisms behind the features: which process does what, how a request travels from an HTTP socket to the GPU and back, where state lives on disk, and how the pieces talk to each other.

1. [Architecture overview](architecture) — the module map, process model, and end-to-end request flow
2. [Inference engines](inference) — the native Swift engine, the managed Python engine, batching, slots, and the KV cache
3. [HTTP server & protocol translation](server) — Hummingbird, the middleware stack, and OpenAI/Anthropic/Ollama adapters
4. [Model hub & downloads](hub) — Hugging Face search, LLMFit memory estimation, and the download pipeline
5. [Apple Silicon telemetry](telemetry) — Mach, Metal, and IOReport: how FluidTop reads your chip
6. [Tool calling & MCP](tools-mcp) — dialect detection, grammar decoding, JSON repair, and the MCP client
7. [Knowledge bases & RAG](rag) — chunking, embeddings, FTS5, and reciprocal rank fusion
8. [Security model](security) — Keychain, auth roles, DNS-rebinding protection, SSRF, and secret redaction
9. [App, daemon & CLI](app) — the SwiftUI app, headless mode, LaunchAgent, and how `mlxctl` talks to it all

Each page names the concrete types and file paths in the source tree, so you can jump from documentation straight into the code.
