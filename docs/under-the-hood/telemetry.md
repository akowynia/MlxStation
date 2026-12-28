---
title: Apple Silicon telemetry
parent: Under the hood
nav_order: 5
---

# Apple Silicon telemetry (FluidTop)

FluidTop — the hardware monitor in the app's Telemetry tab and `mlxctl top` — reads the SoC directly from user space, without root and without privileged helpers. The source of truth is `AppleSiliconTelemetryMonitor` (`Sources/MLXCore/Daemon/AppleSiliconTelemetryMonitor.swift`, ~1,200 lines), which layers several data sources and degrades gracefully between them.

## Data sources, by metric

### CPU: Mach per-core tick deltas

`MachCPULoadCalculator.readProcessorTicks()` calls `host_processor_info(..., PROCESSOR_CPU_LOAD_INFO, ...)`, which returns raw tick counters (user/system/idle/nice) for **every core**. Two samples divided by elapsed ticks give per-core utilization; cores are then split into E-cluster and P-cluster aggregates using `hw.perflevel0/1` topology (via `HardwareProfileDetector`'s sysctl reads). Per-core bars, cluster percentages, and the overall number in the UI all come from this one call — the same mechanism `top` uses.

### Memory: `host_statistics64` + swap + Metal

`MemoryTelemetry.read()`:

- `host_statistics64(HOST_VM_INFO64)` → total/used/active/wired/compressed/free pages,
- swap totals via `sysctl` swap queries,
- the **app's own GPU allocation** comes from Metal: the MTLDevice's current allocated size and recommended working-set limit (what `recommendedMaxWorkingSetSize` reports on Apple Silicon is effectively your unified-memory GPU budget),
- `isUnderPressure` reflects the kernel's pressure state (the same signal the memory-pressure monitor hooks, below).

The Unified Memory gauge in the app renders this snapshot; the "will it fit" colors come from the LLMFit estimator, not from raw free memory.

### Power, GPU utilization, frequency: rootless IOReport

The crown jewel. macOS ships `libIOReport.dylib`, the same private framework `powermetrics` uses — with *rootless* (non-root) channels for Energy Model, CPU Stats, and GPU Stats. `RootlessIOReportSampler`:

1. `dlopen`s the library and resolves the C symbols (`IOReportCopyChannelsInGroup`, `IOReportCreateSubscription`, `IOReportCreateSamples`, `IOReportCreateSamplesDelta`, …) — no linking, so the app runs even where the framework is unavailable.
2. Subscribes to channel groups and captures a **baseline sample**.
3. On each poll, computes a **delta sample** and parses channel data:
   - **Energy Model** channels report joules per domain; the delta divided by elapsed seconds gives watts, which `IOReportMetricsClassifier.classifyEnergy` buckets into CPU / GPU / ANE / DRAM / package power.
   - **CPU/GPU Stats** channels report **state residency** — e.g. "P-core active 30%, idle 70%", "GPU at frequency-state X for 40% of the interval". From residencies it computes effective frequency and utilization percentages.

This is why FluidTop can show live GPU % and per-domain wattage without sudo — it's reading the same IOReport channels `powermetrics` reads, just through the rootless subscription API instead of the CLI.

### Thermal and battery

`ThermalPowerMonitor` (also started by `MLXDaemon`) tracks thermal pressure level and power source/battery percentage. The app uses it for humane scheduling: `pauseBackgroundOnThermal` and `pauseBackgroundOnLowBattery` (threshold default 25%) stop background work (benchmarks, downloads) when the machine is cooking or unplugged.

### `powermetrics` fallback

On systems where rootless IOReport is unavailable, the monitor can fall back to parsing `powermetrics` output (its `PowermetricsParsedSample` decodes the tool's plist-style samples: mW/energy per domain, thermal pressure). The snapshot records which source produced it (`TelemetrySourceKind`: `iorootless`, `powermetrics`, or `limited` — the last meaning only Mach/Metal metrics are available).

## The snapshot

Everything converges in `AppleSiliconTelemetrySnapshot`:

```swift
struct AppleSiliconTelemetrySnapshot {
    chipName, totalCores, estimatedMemoryBandwidthGBs
    cpu:    CPUTelemetry      // overall, per-cluster, per-core, E/P freq
    gpu:    GPUTelemetry      // name, util %, freq, allocated / recommendedMax bytes
    ane:    ANETelemetry      // utilization, power
    power:  PowerTelemetry    // CPU/GPU/ANE/DRAM/package watts + averaging window + source
    memory: MemoryTelemetry  // pages, swap, app allocated, pressure flag
    thermalLevel, powerSource, batteryPercent, timestamp
}
```

`AppEnvironment` polls this once per second (`telemetryRefreshIntervalSeconds`) and keeps a rolling history array that drives the charts (TPS history, TTFT, per-core bars, power). The same snapshot is served to `mlxctl top` via `GET /api/telemetry/hardware`, where the CLI's `FluidTopRenderer` redraws the same dashboard in a terminal (ANSI colors, progress bars, a live metrics overlay on top of streaming chat).

## Memory-pressure reactions

Telemetry isn't just display. `MemoryPressureMonitor` wraps a `DispatchSourceMemoryPressure` source — the kernel notifies warning/critical pressure, and the handlers registered by `MLXDaemon` act:

| Level | Reaction |
|---|---|
| warning | Halve model keep-alive (clamped 15–60 s); evict oldest inactive unpinned slot |
| critical | Evict all unpinned slots; unload the currently loaded model |

This closes the loop between what the SoC reports and what the inference stack does about it — the same philosophy as FluidTop itself: read the hardware, believe the hardware.
