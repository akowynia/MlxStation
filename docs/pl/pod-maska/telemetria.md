---
title: Telemetria Apple Silicon
parent: Pod maską
nav_order: 5
---

# Telemetria Apple Silicon (FluidTop)

FluidTop — monitor sprzętowy w zakładce Telemetria i w `mlxctl top` — czyta SoC bezpośrednio z przestrzeni użytkownika, bez roota i bez uprzywilejowanych helperów. Źródłem prawdy jest `AppleSiliconTelemetryMonitor` (`Sources/MLXCore/Daemon/AppleSiliconTelemetryMonitor.swift`, ~1200 linii), który warstwi kilka źródeł danych i degraduje się elegancko między nimi.

## Źródła danych, wg metryki

### CPU: delty ticków Mach per rdzeń

`MachCPULoadCalculator.readProcessorTicks()` woła `host_processor_info(..., PROCESSOR_CPU_LOAD_INFO, ...)`, co zwraca surowe liczniki ticków (user/system/idle/nice) dla **każdego rdzenia**. Dwie próbki podzielone przez czas dają wykorzystanie per rdzeń; rdzenie są potem grupowane w klastry E i P według topologii `hw.perflevel0/1` (zczytanej przez `HardwareProfileDetector` z sysctl). Paski per rdzeń, procenty klastrów i liczba ogólna w UI pochodzą z tego jednego wywołania — tego samego, którego używa `top`.

### Pamięć: `host_statistics64` + swap + Metal

`MemoryTelemetry.read()`:

- `host_statistics64(HOST_VM_INFO64)` → strony total/used/active/wired/compressed/free,
- sumy swapa przez zapytania sysctl,
- **własna alokacja GPU aplikacji** pochodzi z Metalu: bieżący rozmiar alokacji MTLDevice i zalecany limit roboczego zbioru (na Apple Silicon `recommendedMaxWorkingSetSize` to efektywnie budżet unified memory na GPU),
- `isUnderPressure` odzwierciedla stan ciśnienia jądra (ten sam sygnał, na który hookuje monitor ciśnienia pamięci).

Wskaźnik Unified Memory w aplikacji renderuje ten snapshot; kolory „czy się zmieści” pochodzą z estymatora LLMFit, nie z surowej wolnej pamięci.

### Moc, wykorzystanie GPU, częstotliwość: rootless IOReport

Perełka. macOS dostarcza `libIOReport.dylib` — tę samą prywatną bibliotekę, której używa `powermetrics` — z kanałami *rootless* (bez roota) dla Energy Model, CPU Stats i GPU Stats. `RootlessIOReportSampler`:

1. `dlopen`uje bibliotekę i rozwiązuje symbole C (`IOReportCopyChannelsInGroup`, `IOReportCreateSubscription`, `IOReportCreateSamples`, `IOReportCreateSamplesDelta`, …) — bez linkowania, więc aplikacja działa wszędzie.
2. Subskrybuje grupy kanałów i pobiera **próbkę bazową**.
3. Przy każdym odpytaniu liczy **próbkę delty** i parsuje dane kanałów:
   - kanały **Energy Model** raportują dżule per domena; delta podzielona przez upływ sekund daje waty, które `IOReportMetricsClassifier.classifyEnergy` rozrzuca na CPU / GPU / ANE / DRAM / package.
   - kanały **CPU/GPU Stats** raportują **rezydencje stanów** — np. „P-core active 30%, idle 70%”, „GPU w stanie częstotliwości X przez 40% interwału”. Z rezydencji liczone są efektywne częstotliwości i procenty wykorzystania.

Dlatego FluidTop pokazuje na żywo procent GPU i wataż per domenę bez sudo — czyta te same kanały IOReport co `powermetrics`, tylko przez rootlessowy API subskrypcji zamiast CLI.

### Termika i bateria

`ThermalPowerMonitor` (startowany też przez `MLXDaemon`) śledzi poziom ciśnienia termicznego i źródło zasilania/procent baterii. Aplikacja używa tego do humanitarnego planowania: `pauseBackgroundOnThermal` i `pauseBackgroundOnLowBattery` (próg domyślnie 25%) wstrzymują pracę w tle (benchmarki, pobieranie), gdy maszyna się grzeje lub jest odłączona.

### Fallback `powermetrics`

Tam, gdzie rootless IOReport jest niedostępny, monitor może parsować wyjście `powermetrics` (jego `PowermetricsParsedSample` dekoduje próbki w stylu plist: mW/energia per domena, ciśnienie termiczne). Snapshot zapisuje, które źródło go wyprodukowało (`TelemetrySourceKind`: `iorootless`, `powermetrics` albo `limited` — czyli dostępne tylko metryki Mach/Metal).

## Snapshot

Wszystko zbiega się w `AppleSiliconTelemetrySnapshot`:

```swift
struct AppleSiliconTelemetrySnapshot {
    chipName, totalCores, estimatedMemoryBandwidthGBs
    cpu:    CPUTelemetry      // ogólnie, per klaster, per rdzeń, częstotliwości E/P
    gpu:    GPUTelemetry      // nazwa, % util, częstotliwość, alokacja / recommendedMax
    ane:    ANETelemetry      // wykorzystanie, moc
    power:  PowerTelemetry    // waty CPU/GPU/ANE/DRAM/package + okno uśredniania + źródło
    memory: MemoryTelemetry  // strony, swap, alokacja aplikacji, flaga ciśnienia
    thermalLevel, powerSource, batteryPercent, timestamp
}
```

`AppEnvironment` odpytuje to raz na sekundę (`telemetryRefreshIntervalSeconds`) i trzyma rolling history, które napędzają wykresy (historia TPS, TTFT, paski per rdzeń, moc). Ten sam snapshot jest serwowany `mlxctl top` przez `GET /api/telemetry/hardware`, gdzie `FluidTopRenderer` CLI przerysowuje to samo dashboard w terminalu (kolory ANSI, paski postępu, live overlay metryk pod streamującym czatem).

## Reakcje na ciśnienie pamięci

Telemetria to nie tylko wyświetlanie. `MemoryPressureMonitor` opakowuje źródło `DispatchSourceMemoryPressure` — jądro powiadamia o ostrzeżeniu/ciśnieniu krytycznym, a handlery zarejestrowane przez `MLXDaemon` działają:

| Poziom | Reakcja |
|---|---|
| ostrzeżenie | Skróć o połowę keep-alive modelu (klamra 15–60 s); eksmituj najstarszy nieaktywny nieprzypięty slot |
| krytyczne | Eksmituj wszystkie nieprzypięte sloty; wyładuj aktualny model |

To domyka pętlę między tym, co raportuje SoC, a tym, co robi z tym stack inferencji — ta sama filozofia co FluidTop: czytaj sprzęt, wierz sprzętowi.
