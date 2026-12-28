---
title: Przegląd architektury
parent: Pod maską
nav_order: 1
---

# Przegląd architektury

MLX Station to jeden pakiet Swift z sześcioma bibliotekami/programami wykonywalnymi plus pomocniczy proces Pythona. Wszystko działa w jednym procesie systemowym (aplikacja lub bezgłowy demon); jedynym dodatkowym procesem jest zarządzany podproces inferencyjny Python, uruchamiany na żądanie.

## Mapa modułów

Graf zależności w `Package.swift` jest ściśle warstwowy — wyższe moduły mogą zależeć tylko od niższych:

```
┌────────────────────────────────────────────────────────────┐
│  MLXStationApp  (aplikacja SwiftUI, pasek menu, launcher)   │
│  mlxctl         (CLI, rozmawia z serwerem po HTTP)          │
├────────────────────────────────────────────────────────────┤
│  MLXServer      (serwer HTTP Hummingbird + kontrolery)     │
├───────────────────────┬────────────────────────────────────┤
│  MLXInference         │  MLXHub                            │
│  (silniki, kolejka,   │  (klient Hugging Face +            │
│   tools, MCP)         │   downloader)                      │
├───────────────────────┴────────────────────────────────────┤
│  MLXCore  (demon, storage, telemetria, security, RAG, DB)  │
└────────────────────────────────────────────────────────────┘
         PythonRuntime/runner.py  (pomocniczy podproces)
```

| Moduł | Co tam żyje |
|---|---|
| `MLXCore` | `MLXDaemon` (korzeń kompozycji), baza GRDB (`DatabaseManager`, migracje), `StoragePoolManager`, `DiskKVCacheManager`, `ModelSlotPool`, `ModelLifecycleManager`, wszystkie monitory Apple Silicon, `SecretStore`, `SecretRedactor`, `KnowledgeBaseService` (RAG), `LLMFitEstimator` |
| `MLXInference` | `MLXSwiftEngine`, `PythonMLXEngine`, `AdaptiveInferenceEngine`, `InferenceRequestQueue`, `ContinuousBatchScheduler`, cały mostek tool-callingu (`ToolDialectDetector`, `ToolPromptCompiler`, `ToolCallStreamParser`, `JSONRepairEngine`, `StructuredJSONLogitProcessor`), `MCPClientManager`, `MLXSwiftEmbeddingEngine`, `LoRATrainingService`, `BenchmarkRunner` |
| `MLXHub` | `HFHubClient` (wyszukiwanie, paginacja, karty modeli), `HFDownloader` (wznawialne pobieranie, sumy kontrolne), DTO HF |
| `MLXServer` | `APIServer` (router Hummingbird + stos middleware), kontrolery protokołów OpenAI/Anthropic/Ollama, `ModelRouter`/`ModelResolver`, `TrafficInspectorStore`, writery SSE/NDJSON, `BonjourAdvertiser`, `SecurityMiddleware`, `CORSMiddleware` |
| `MLXStationApp` | sceny SwiftUI, `AppEnvironment` (observable korzeń kompozycji UI), `AppDelegate` z obsługą `--headless`, pasek menu, Quick Launcher, App Intents, wszystkie widoki |
| `mlxctl` | `MLXControlCommand` (drzewo ArgumentParser), `DaemonAPIClient` (klient HTTP), terminal UI (kolory ANSI, `FluidTopRenderer`, paski postępu) |
| `PythonRuntime` | `runner.py` — jednoplilikowy, lekki serwer JSON-RPC przez gniazdo uniksowe, opakowujący `mlx_lm` / `mlx_vlm` / `mlx_audio` |

## Model procesów

Stack można uruchomić na trzy sposoby:

1. **Aplikacja GUI** (program wykonywalny `MLXStation`). Sceny `WindowGroup` + `MenuBarExtra` + `Settings` (zob. `Sources/MLXStationApp/App/MLXStationApp.swift`). Serwer HTTP, silnik inferencji i baza danych żyją wewnątrz procesu aplikacji.
2. **Bezgłowy demon** — ten sam program wykonywalny z argumentem `--headless`. `AppDelegate.applicationDidFinishLaunching` przełącza `NSApp.setActivationPolicy(.accessory)`, chowa wszystkie okna i uruchamia identyczny `AppEnvironment` bez UI. Właśnie to uruchamia LaunchAgent (`com.mlxstation.daemon`, instalowany przez `mlxctl service install`).
3. **`mlxctl`** — osobny proces. Nigdy nie linkuje stacku inferencji; to zwykły klient HTTP pod `http://127.0.0.1:11434` (lub `$MLX_HOST`), mówiący tym samym publicznym API co każdy inny klient.

Podproces Pythona jest uruchamiany per załadowany model w silniku Python: `SubprocessManager` spawnuje `venv/bin/python3 runner.py --socket /tmp/mlx_station_<uuid>.sock`, czeka maksymalnie 5 sekund na pojawienie się gniazda, a potem wymienia ramki JSON rozdzielane znakami nowej linii z `runner.py` przez gniazdo uniksowe (limit 16 MB na ramkę). Tryb klastrowy dodaje argument hostfile i uruchamia wszystko przez `mlx.launch`.

## Gdzie leży stan

Wszystko, co MLX Station utrwala, leży w `~/.mlx-station/` (`DatabaseManager.defaultDirectoryURL`):

```
~/.mlx-station/
├── mlx_telemetry.sqlite     # baza GRDB (tryb WAL)
├── knowledge.sqlite         # osobna baza kolekcji RAG
├── models/                  # domyślna pula magazynowania modeli
├── kv_cache/                # cache KV na dysku (safetensors + metadane JSON)
└── venv/                    # zarządzane środowisko wirtualne Python
```

`mlx_telemetry.sqlite` zawiera: `storage_pools`, `registered_models`, `request_telemetry` (TTFT/TPS/licznik tokenów per żądanie), `chat_sessions`/`chat_messages`, `model_profiles` (ustawienia inferencji per model — temperatura, kwantyzacja KV, model draft, przypięcie…), `benchmark_runs`/`benchmark_results` i `tool_call_audit` (zredagowana historia wywołań narzędzi). Ewolucja schemy przechodzi przez `DatabaseMigrator` GRDB (v1 → v8 w `Sources/MLXCore/Telemetry/Migrations/DatabaseMigrations.swift`).

Sekrety **nie** leżą na dysku w normalnym przypadku: `SecretStore` zapisuje klucz administratora, klucz inferencji i token Hugging Face do macOS Keychain (usługa `com.arturkowynia.mlxstation`), z fallbackiem do pliku o uprawnieniach `0600`, gdy Keychain jest niedostępny (lub do pamięci w testach).

## Korzeń kompozycji: `MLXDaemon`

`MLXDaemon` (`Sources/MLXCore/Daemon/MLXDaemon.swift`) składa cały backend:

- tworzy bazę danych i wszystkie repozytoria,
- buduje `StoragePoolManager` i `DiskKVCacheManager`,
- konstruuje `ModelSlotPool` (rezydencja LRU), `ModelLifecycleManager` (keep-alive aktualnie załadowanego modelu),
- startuje trzy monitory: `SystemResourceMonitor`, `MemoryPressureMonitor`, `ThermalPowerMonitor`, plus `AppleSiliconTelemetryMonitor`,
- i — co kluczowe — podpina **reakcje na ciśnienie pamięci**:
  - *ostrzeżenie* → skróć o połowę czas keep-alive modelu (klamra 15–60 s) i eksmituj najstarszy nieaktywny, nieprzypięty slot;
  - *krytyczne* → eksmituj wszystkie nieprzypięte sloty i wyładuj aktualny model.

To mechanizm, który nie pozwala 16-gigabajtowemu Macowi wejść w swap, gdy zażądano drugiego modelu: wyzwalaczem jest powiadomienie jądra o ciśnieniu pamięci, a aktuatorem pula slotów.

## Przepływ żądania od początku do końca

Oto życie jednego żądania `POST /v1/chat/completions`:

```
klient (curl / mlxctl / dowolne SDK OpenAI)
   │  HTTP :11434
   ▼
┌─ Serwer Hummingbird (MLXServer/APIServer) ─────────────────────────────┐
│ 1. CORSMiddleware            — sprawdzanie allowlisty Origin            │
│ 2. SecurityMiddleware        — walidacja nagłówka Host (DNS rebinding), │
│                                Bearer/x-api-key → APIKeyRole             │
│ 3. TelemetryMiddleware       — wiersz logu żądania (tokeny, TTFT, TPS,  │
│                                szczyt pamięci)                          │
│ 4. TrafficInspectorMiddleware — wpis śladu do bufora pierścieniowego    │
│ ▼                                                                       │
│ 5. OpenAIChatController                                                │
│    a. dekoduj DTO ChatCompletionRequest                                 │
│    b. ModelResolver.resolve(name)                                      │
│       → aliasy ModelRouter → reguły fallback → dopasowanie modelu       │
│    c. w razie potrzeby załaduj model: ModelLifecycleManager + pula     │
│       slotów + AdaptiveInferenceEngine (Swift ⇄ Python)                  │
│    d. ToolBridgeCoordinator.prepare(...)                                │
│       → ToolDialectDetector (węszenie szablonu czatu)                   │
│       → ToolPromptCompiler + ToolSchemaOptimizer (budżet SLM)            │
│    e. InferenceRequestQueue.acquire(ticket)                             │
│    f. engine.generate(...) → AsyncThrowingStream<GenerationToken>       │
│       → ToolCallStreamParser normalizuje dialekty narzędzi w strumieniu │
│       → response_format json_schema → dekodowanie z gramatyką           │
│    g. tokeny → SSEStreamWriter ("data: {...}\n\n" … "data: [DONE]")    │
│ 7. TrafficInspectorStore finalizuje ślad (czasy, trafienia cache,       │
│    naprawy mostka narzędzi, użyty alias, zredagowany błąd)              │
└─────────────────────────────────────────────────────────────────────────┘
```

Kluczowe punkty przepływu:

- **Jedna kolejka, współbieżność per model.** `InferenceRequestQueue` wydaje bilety; żądania dla *tego samego* modelu wsadowego mogą działać współbieżnie (domyślnie do 4), a żądania dla innego modelu czekają. Żądania VLM zawsze się szeregują (zob. [Silniki inferencji](inferencja)).
- **Translacja zdarza się raz, na krawędzi.** Wszystkie trzy protokoły (OpenAI, Anthropic, Ollama) normalizują się do tego samego kanonicznego modelu wewnętrznego (`CanonicalChatMessage`, `CanonicalToolDefinition`), zanim dotkną silnika.
- **Streaming jest natywny, nie buforowany.** Tokeny wypływają z silnika jako `AsyncThrowingStream` i są serializowane do gniazda na bieżąco.
- **Obserwowalność to efekt uboczny.** Wiersz telemetrii, ślad inspektora i audyt wywołań narzędzi zapisują middleware i kontrolery — zawsze po redakcji przez `SecretRedactor`.

## Model współbieżności

- Swift concurrency wszędzie; bez własnych pul wątków. Długożyjący stan leży w aktorach (`HFDownloader`, `ModelRouter`, `DiskKVCacheManager`, `MCPClientManager`, `PythonVenvManager`, `MemoryPressureMonitor`, `SecretStore`, `DatabaseManager` …).
- UI napędza jeden `@Observable AppEnvironment` (na main actor), odpytujący status silnika, telemetrię (domyślnie 1 s) i stan slotów przez `Task`i — widoki nigdy nie dotykają aktorów bezpośrednio.
- Generacja działa wewnątrz aktorów silników. Silnik Swift trzyma uchwyt `Task` każdej generacji, więc `abortGeneration()` ustawia atomowy znacznik przerwania *i* anuluje task — pętla tokenów zatrzymuje się w obrębie jednej iteracji.
- Silnik Python jest w pełni asynchroniczny z perspektywy aplikacji: klient gniazda to aktor, a odpowiedzi przybywają jako strumień zdarzeń `IPCResponse` (`token`, `done`, `aborted`, `error`).

## Czego tu świadomie nie ma

- Zero Dockerów, zero kontenerów — środowisko Python to zarządzany venv tworzony przez `uv` (lub `python3 -m venv`) w `~/.mlx-station/venv`, zakładany na żądanie z Ustawień.
- Zero osobnego serwera bazy — SQLite przez GRDB z WAL.
- Zero forku serwera modeli — jedna pętla zdarzeń Hummingbird obsługuje wszystkie protokoły; inferencja jest odsuwana od ścieżki żądania przez kolejkę.

Dalej: [Silniki inferencji](inferencja) — co dzieje się wewnątrz kroku 6.
