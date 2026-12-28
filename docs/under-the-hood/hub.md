---
title: Model hub & downloads
parent: Under the hood
nav_order: 4
---

# Model hub & downloads

The Hugging Face integration spans `Sources/MLXHub/` (client, downloader, DTOs) and `LLMFitEstimator` in `MLXCore`. It covers search, hardware-fit estimation, and resumable downloads into storage pools.

## Searching the Hub

`HFHubClient` (`Sources/MLXHub/Client/HFHubClient.swift`) talks to the Hugging Face model API:

- `searchModelsPage` issues a query with `HFQueryParameters` (search text, quantization, family, parameter-count buckets, sort) and returns one page of `HFModelCard` plus the next-page URL.
- **Pagination is validated, not trusted**: `parseNextPageURL` parses the `Link` response header, and `isAllowedPaginationURL` only accepts URLs on the same allowed base host. A malicious or compromised response cannot redirect the client to arbitrary hosts via pagination.
- `fetchModelDetails` pulls a single card; `resolveDownloadURL` builds the `resolve/main/...` download URL for a given repo file.
- **Gated models**: when a HF token is stored (Keychain via `SecretStore`), requests are authorized. The `RedirectStrippingAuthDelegate` strips the `Authorization` header the moment a redirect leaves `huggingface.co` — so your token is never leaked to a CDN or third-party host during the (normal) redirect chain to `cdn-lfs.huggingface.co`.

## LLMFit: will it run on my Mac?

`LLMFitEstimator` (`Sources/MLXCore/Hardware/LLMFitEstimator.swift`) answers the Explorer's "fits in RAM" question *before* you download anything. It mirrors the approach of the open-source [llmfit](https://github.com/AlexsJones/llmfit) project (catalog-based, bandwidth-roofline TPS estimation), with a bundled catalog and an optional refresh from llmfit's published `hf_models.json` (capped at 10 MB).

### Step 1: figure out the parameter count

Three sources, in priority order:

1. **Catalog match** — fuzzy match of the model ID against the catalog (which knows parameter counts, MoE active params, default context, quality scores).
2. **Parse from the ID** — e.g. `Qwen2.5-Coder-14B-Instruct-4bit` → 14B total, MoE-aware if the name encodes active params.
3. **Derive from disk size** — if only `sizeBytes` is known, `params ≈ sizeGB / bytesPerParam(quant)`.

### Step 2: estimate memory

```
weightBytes      = disk size if known, else params × bytesPerParam(quant)
activeWeightGB   = weightGB × min(1, activeRatio + 0.05)   (MoE: only routed experts scale)
kvGBPer1KTokens  = max(0.025, 0.014 × √totalParamsB) × kvBitScale(4-bit: 0.28, 8-bit: 0.52, fp16: 1.0)
kvMemory         = (context / 1024) × kvGBPer1KTokens
runtimeOverhead  = 0.55 GB
total            = weightBytes + kvMemory + runtimeOverhead
```

Fit tiers against usable unified memory (from `HardwareProfile`): **perfect** < 55% used, **good** < 78%, **marginal** < 96%, **too tight** otherwise.

### Step 3: estimate speed (bandwidth roofline)

Decode on Apple Silicon is memory-bandwidth-bound, so:

```
effectiveBandwidth = chipBandwidth × 0.58 (Apple Silicon efficiency) × calibration
trafficPerToken    = activeWeightGB + 0.25 × (context/1024 × kvGBPer1KTokens)
rawTps             = effectiveBandwidth / trafficPerToken
```

with a ×0.65 penalty above 88% memory utilization and ×0.15 above 98% (swap thrashing). The estimate is exposed per model in the Explorer UI and via `GET /api/hardware/llmfit`, and benchmark results later calibrate it (`llmFitCalibrationFactor`).

## The download pipeline

`HFDownloader` (`Sources/MLXHub/Downloader/HFDownloader.swift`, an actor) downloads a model repo into a chosen storage pool:

1. **Validate** the model ID (`StoragePoolManager.validateSafeModelId` — rejects path traversal and invalid characters before any filesystem path is built).
2. **Fetch the file list** from the repo, resolve each file's download URL.
3. **Download files** with a `URLSessionDownloadTask` bridge, at most 3 concurrently (`maxConcurrentDownloads`), each retried up to 5 times. Interrupted downloads resume from partial data when URLSession provides it.
4. **Progress**: the delegate throttles callbacks to 10 Hz (enough for smooth UI, cheap for the actor).
5. **Verify**: `ModelChecksumValidator` checks file checksums where the repo publishes them (ETag/SHA256).
6. **Register**: on success the model is registered in `registered_models` against its storage pool, and appears in `/v1/models`, `/api/tags`, `mlxctl ls`.

Because downloads stream to the destination pool volume, a pool on an external SSD means big models never touch your boot disk. `StoragePoolManager` tracks free space per volume (`DiskSpaceTracker`), and the pool chooser can refuse a download that would fill the volume.

## Storage pools

A *storage pool* is a directory (any mounted volume) registered in the `storage_pools` table, one flagged default. Registered models reference their pool, so the same model list spans volumes. Pool admin lives at `/api/storage` and in `mlxctl storage`. The disk KV cache also allocates inside the active pool (with its own 10 GB LRU budget), keeping cache near the models that produced it.

Continue with [Apple Silicon telemetry](telemetry).
