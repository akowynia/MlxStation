---
title: Inference engines
parent: Under the hood
nav_order: 2
---

# Inference engines

MLX Station can run a model through two interchangeable engines behind one protocol (`InferenceEngineProtocol`, `Sources/MLXInference/Protocols/InferenceEngineProtocol.swift`): a **native Swift engine** built on mlx-swift, and a **managed Python engine** that shells out to a `mlx-lm`/`mlx-vlm` process. A third component, `AdaptiveInferenceEngine`, decides which one to use per model and can fail over mid-load.

## Engine selection: `AdaptiveInferenceEngine`

`AdaptiveInferenceEngine` (`Sources/MLXInference/Adaptive/`) is what the server actually instantiates (`InferenceEngineFactory.createAdaptiveEngine()`). On `loadModel` it runs this decision tree:

1. If the model has a **LoRA adapter** or a **draft model** configured → Python engine (native Swift engine doesn't implement adapters/speculative decoding).
2. Else if the profile sets an explicit `preferredEngine` → use it.
3. Else ask `ModelCompatibilityDetector` (keyword heuristics over the model ID/config) for a recommendation.

If the Swift engine then fails to load with an "Unsupported model type" error, the adaptive engine transparently retries with the Python engine — the request never sees the failure. It also routes **strict grammar** structured decoding: `shouldPreferPythonForStructuredDecoding` returns true when a `json_schema` uses constructs the native Swift FSM can't handle (`$ref`, `anyOf`, `pattern`, bounds, …), so generation goes to Python where `outlines-core`/`xgrammar` can constrain sampling.

## The native Swift engine

`MLXSwiftEngine` (`Sources/MLXInference/NativeSwift/MLXSwiftEngine.swift`) is an actor wrapping mlx-swift-examples' `ModelContainer`/`ModelContext` (MLXLLM, MLXVLM, MLXEmbedders).

### Loading

`loadModel` reads the model config, applies the per-model profile (context length, KV quantization), creates a `ModelContainer`, and runs a warmup generation (`max_tokens = 1`) so the first real request doesn't pay Metal shader-compilation cost.

### Prompt preparation

`executeGeneration` picks one of four input paths, in order:

1. **Multimodal** — messages containing image attachments are converted to `MLXLMCommon.Chat.Message` with `UserInput.Image.ciImage(...)` and prepared via the VLM processor.
2. **Raw messages** — chat messages (with tool calls mapped into `tool_calls` dictionaries) go through the tokenizer's chat template.
3. **Control-marker passthrough** — if the prompt already contains chat control tokens (`<|im_start|>`, `[INST]`, `<start_of_turn>`, …), it's tokenized directly, no template applied. This keeps prompt-cached server workflows exact.
4. **Plain prompt** — `UserInput(prompt:)` with optional tools.

### The generation loop

A `TokenIterator` from MLXLMCommon drives prefill and decode. The loop:

- checks the **atomic abort flag** and `Task.isCancelled` every iteration,
- breaks on EOS, unknown token, or model-specific `extraEOSTokens`,
- feeds each token ID to `NaiveStreamingDetokenizer` — which exists because BPE tokens can straddle UTF-8 boundaries; it only emits text once a complete character is available,
- accumulates text for **stop-sequence** matching (checked on detokenized chunks, so `"end"` doesn't match inside `"ending"` only by accident — sequences must appear contiguously),
- throttles TPS status updates to 10 Hz so a 300 tok/s stream doesn't spam the actor,
- after the loop: `Stream.gpu.synchronize()` (forces Metal to finish so timings are real, not async illusions), then computes metrics.

### Metrics: TTFT, TPS, and the prefill/decode split

Metrics are gathered in a `SwiftMetricsBox` (a tiny locked class, since the generation closure is nonisolated):

- **TTFT** = time from prefill start to first emitted token.
- **prompt eval TPS** = prompt tokens / prefill seconds.
- **generation TPS** = (completion tokens − 1) / decode seconds — the first token is counted in prefill, matching llama.cpp conventions.
- **peak memory** = `MLX.GPU.peakMemory`, the Metal working-set high-water mark.

These flow back to the caller on the final `GenerationToken` and land in the request telemetry table, the inspector trace, benchmark rows, and the live UI.

## The disk-backed KV cache

The flagship trick of the Swift engine is **persistent prefix KV caching** (`Sources/MLXCore/Storage/DiskKVCacheManager.swift` + `prepareDiskKVCache`/`persistDiskKVCache` in the engine).

On every generation where prompt caching is enabled:

1. The prompt's token IDs are aligned down to a **256-token block boundary** (or a 1-token boundary when Anthropic-style `cache_control` markers are used, enabling breakpoint-level caching).
2. A **SHA-256 key** is computed over: a version tag, model ID, adapter ID, `kvBits`, `kvGroupSize`, `quantizedKVStart`, and the aligned prefix token IDs. Same system prompt + same quantization config = same key.
3. **Lookup**: if a cache entry exists *and* its layer count matches the live model, the `.safetensors` file is loaded and each layer's `KVCache.state` tensors are restored; evaluation then runs only on the remaining tokens. `readTokens` are reported as `cacheReadInputTokens` (this is what Anthropic clients see as cached-input billing, and OpenAI clients as `prompt_tokens_details.cached_tokens`).
4. **Persist**: if there was no hit, after generation the cache tensors are saved with `MLX.save(arrays:)` plus a JSON metadata sidecar (layer count, per-layer RoPE/meta state, token count, engine type), then committed via `prepareWriteTarget` which enforces free-space guards and the pool's 10 GB LRU budget (`DiskKVCacheManager.defaultMaxSizeBytes`), evicting least-recently-used entries.

Restores are all-or-nothing: if any layer fails to restore, the engine falls back to full prefill rather than producing a corrupt cache. Prompts shorter than 256 tokens skip the machinery entirely — the overhead would exceed the benefit.

KV memory can also be **quantized** per model profile: `kvBits` (4 or 8) with `kvGroupSize` (32/64/128) and a `quantizedKVStart` offset, passed straight into MLXLMCommon's `newCache(parameters:)`.

## The managed Python engine

`PythonMLXEngine` (`Sources/MLXInference/PythonManaged/`) delegates everything to `runner.py` (`Sources/PythonRuntime/runner.py`, ~1,270 lines) in a subprocess.

### Process lifecycle

- `SubprocessManager.start()` resolves the interpreter (managed venv `~/.mlx-station/venv/bin/python3`, or a user-configured custom Python), picks a fresh `$TMPDIR/mlx_station_<uuid>.sock`, spawns `python3 runner.py --socket <path>`, and polls for the socket up to 5 s.
- `ProcessWatchdog` monitors the child; `terminationHandler` flips the engine into an error state if it dies.
- `UnixSocketClient` (an actor) writes one JSON request per line and reads newline-delimited JSON responses, capping frames at 16 MB.

### The IPC protocol

`IPCRequest`/`IPCResponse` (`Sources/MLXInference/PythonManaged/IPCProtocol.swift`) support `ping`, `load`, `generate`, `abort`, `unload`, `clear_cache` (and batched/VLM/audio variants inside `runner.py`). Streaming responses are events: `token` (with per-chunk TPS, TTFT, prompt tokens, cache accounting, speculative-draft acceptance stats), then `done`, or `aborted`/`error`.

### What runner.py does that Swift can't

- **Speculative decoding**: loads a draft model, checks `vocab_size` compatibility, then generates with draft tokens and reports `accepted_draft_tokens`/`total_draft_tokens`.
- **LoRA adapters at load time** (`mlx_lm.load(..., adapter_path=...)`).
- **Cluster launches**: with ≥2 configured nodes, the subprocess is started through `mlx.launch` with a generated hostfile JSON, turning the same runner into a multi-node worker.
- **Structured decoding via real grammars**: if `outlines-core` or `xgrammar` is installed in the venv, they constrain logits directly; otherwise `JSONConstraintLogitsProcessor` (a lightweight deterministic prefix validator) takes over.
- **Audio**: transcription and TTS handlers using mlx-audio runtimes.
- **In-process prompt cache**: a module-level `cached_prompt_kv` keyed by a token-prefix signature, plus the same disk KV cache files as the Swift engine (same key scheme, so a prefix cached by one engine is readable by the other).

`wired_memory_limit` is honored in-process by limiting wired allocations where the MLX build supports it.

## Batching, queueing, and residency

### `InferenceRequestQueue`

The queue (`Sources/MLXInference/Queue/InferenceRequestQueue.swift`, an actor) admits requests with **tickets**. `acquire(modelId:allowBatching:)` decides concurrency:

- a different model is currently generating → wait;
- same model and the request allows batching → run concurrently up to `maxConcurrentRequests` (default 1; the server raises it for batch endpoints).

Per-ticket **abort handlers** let an admin stop a specific queued request. `cancelAll` clears the waitlist — used when a model is unloaded.

### `ContinuousBatchScheduler`

`runConcurrentBatch` (`Sources/MLXInference/Queue/ContinuousBatchScheduler.swift`) takes same-model requests, checks batchability, and runs them through a `ThrowingTaskGroup` with per-`requestId` token isolation: each request's tokens are collected and dispatched with their ID, so interleaved streams never mix. Requests involving images, or model IDs matching VLM keywords (`vlm`, `vision`, `llava`, `pixtral`, `paligemma`, `qwen2-vl`, `qwen2.5-vl`, `gemma-3`), are forced sequential.

### The slot pool and model residency

`ModelSlotPool` (`Sources/MLXCore/Daemon/ModelSlotPool.swift`, an actor) tracks loaded models as `ModelSlotEntry` records with allocated bytes, pin flags, active-request counts, and LRU timestamps (`touch`, `beginRequest`, `endRequest`). Limits come from two knobs: `maxConcurrentModels` (count) and `memoryBudgetBytes` (sum of estimated model footprints). `registerLoad` evicts the oldest inactive unpinned slots until the new model fits; pinned models are never evicted by LRU. Slot state feeds `/api/ps`, the "Downloaded Models" UI, and `mlxctl ps`.

### Keep-alive: `ModelLifecycleManager`

A single-model lifecycle actor with states `unloaded → loading → ready`. After the last inference finishes, an idle `DispatchSourceTimer` (default 300 s, user-configurable) unloads the model via a callback into the engine. Memory-pressure *warnings* dynamically shorten this window (see [Architecture overview](architecture#the-composition-root-mlxdaemon)).

## Parameter sanitization

All sampling parameters pass through `GenerationParameters.sanitized()` before reaching any engine — temperature clamped to 0–2, `max_tokens` to 1–32768, `kvBits` to {4, 8}, `kv_group_size` to {32, 64, 128}, stop sequences to ≤16 × 128 chars, `diskCacheDir` rejected if it contains `..` or NUL, and `structured_decoding_mode` restricted to `auto | strict_grammar | repair_only`. This is one place where a hostile client's parameters can't corrupt engine state.

Continue with [HTTP server & protocol translation](server).
