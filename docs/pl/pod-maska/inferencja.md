---
title: Silniki inferencji
parent: Pod maską
nav_order: 2
---

# Silniki inferencji

MLX Station może uruchomić model przez dwa wymienne silniki za jednym protokołem (`InferenceEngineProtocol`, `Sources/MLXInference/Protocols/InferenceEngineProtocol.swift`): **natywny silnik Swift** zbudowany na mlx-swift oraz **zarządzany silnik Python**, który deleguje do procesu `mlx-lm`/`mlx-vlm`. Trzeci komponent, `AdaptiveInferenceEngine`, decyduje, którego użyć, i potrafi przełączyć się w trakcie ładowania.

## Wybór silnika: `AdaptiveInferenceEngine`

`AdaptiveInferenceEngine` (`Sources/MLXInference/Adaptive/`) to to, co serwer faktycznie tworzy (`InferenceEngineFactory.createAdaptiveEngine()`). W `loadModel` wykonuje drzewo decyzyjne:

1. Jeśli model ma **adapter LoRA** lub skonfigurowany **model draft** → silnik Python (natywny silnik Swift nie implementuje adapterów/dekodowania spekulatywnego).
2. Jeśli profil ustawia jawnie `preferredEngine` → użyj go.
3. W przeciwnym razie zapytaj `ModelCompatibilityDetector` (heurystyki słów kluczowych po ID modelu/konfiguracji) o rekomendację.

Jeśli silnik Swift zawiedzie przy ładowaniu błędem „Unsupported model type”, silnik adaptacyjny przezroczyście ponawia próbę przez Pythona — żądanie nigdy nie widzi tej porażki. Obsługuje też **strukturalne dekodowanie w trybie strict_grammar**: `shouldPreferPythonForStructuredDecoding` zwraca true, gdy `json_schema` zawiera konstrukcje, których natywny FSM Swifta nie obsłuży (`$ref`, `anyOf`, `pattern`, progi liczbowe…), więc generacja idzie do Pythona, gdzie `outlines-core`/`xgrammar` potrafią ograniczyć próbkowanie.

## Natywny silnik Swift

`MLXSwiftEngine` (`Sources/MLXInference/NativeSwift/MLXSwiftEngine.swift`) to aktor opakowujący `ModelContainer`/`ModelContext` z mlx-swift-examples (MLXLLM, MLXVLM, MLXEmbedders).

### Ładowanie

`loadModel` czyta konfigurację modelu, stosuje profil per model (długość kontekstu, kwantyzacja KV), tworzy `ModelContainer` i wykonuje generację rozgrzewkową (`max_tokens = 1`), żeby pierwsze prawdziwe żądanie nie płaciło za kompilację shaderów Metal.

### Przygotowanie promptu

`executeGeneration` wybiera jedną z czterech ścieżek wejścia, w kolejności:

1. **Multimodalna** — wiadomości z załącznikami obrazów są zamieniane na `MLXLMCommon.Chat.Message` z `UserInput.Image.ciImage(...)` i przygotowane przez procesor VLM.
2. **Surowe wiadomości** — wiadomości czatu (z wywołaniami narzędzi zmapowanymi na słowniki `tool_calls`) przechodzą przez szablon czatu tokenizatora.
3. **Przejście znaczników kontrolnych** — jeśli prompt zawiera już tokeny kontrolne (`<|im_start|>`, `[INST]`, `<start_of_turn>`, …), jest tokenizowany bezpośrednio, bez szablonu. Dzięki temu workflow z cache promptów działa dokładnie.
4. **Zwykły prompt** — `UserInput(prompt:)` z opcjonalnymi narzędziami.

### Pętla generacji

Tokenami steruje `TokenIterator` z MLXLMCommon (prefill i decode). Pętla:

- sprawdza **atomowy znacznik przerwania** i `Task.isCancelled` co iterację,
- przerywa na EOS, tokenie unknown lub modelowych `extraEOSTokens`,
- podaje każdy ID tokenu do `NaiveStreamingDetokenizer` — istnieje, bo tokeny BPE mogą rozdzielać granice UTF-8; tekst wypływa dopiero, gdy dostępny jest kompletny znak,
- akumuluje tekst pod **sekwencje stopu** (sprawdzane na chunkach po detokenizacji),
- ogranicza aktualizacje statusu TPS do 10 Hz, żeby strumień 300 tok/s nie zasypywał aktora,
- po pętli: `Stream.gpu.synchronize()` (wymusza zakończenie pracy Metalu, żeby czasy były prawdziwe, nie asynchroniczne złudzenia), potem liczy metryki.

### Metryki: TTFT, TPS i podział prefill/decode

Metryki zbiera `SwiftMetricsBox` (mała klasa z blokadą, bo domknięcie generacji jest nonisolated):

- **TTFT** = czas od startu prefill do pierwszego wyemitowanego tokenu.
- **TPS prefill** = tokeny promptu / sekundy prefill.
- **TPS generacji** = (tokeny completion − 1) / sekundy decode — pierwszy token liczy się do prefillu, zgodnie z konwencją llama.cpp.
- **Szczyt pamięci** = `MLX.GPU.peakMemory`, znacznik górny roboczego zbioru Metal.

Wracają one do wywołującego na końcowym `GenerationToken` i trafiają do tabeli telemetrii żądań, śladu inspektora, benchmarków i podglądu na żywo.

## Cache KV na dysku

Ewenement silnika Swift to **trwały cache prefiksów KV** (`Sources/MLXCore/Storage/DiskKVCacheManager.swift` + `prepareDiskKVCache`/`persistDiskKVCache` w silniku).

Przy każdej generacji z włączonym cache promptu:

1. ID tokenów promptu są wyrównane w dół do **granicy bloku 256 tokenów** (albo 1 tokenu, gdy użyte są znaczniki `cache_control` w stylu Anthropic — cache może powstać dokładnie na oznaczonym punkcie).
2. **Klucz SHA-256** liczony jest z: znacznika wersji, ID modelu, ID adaptera, `kvBits`, `kvGroupSize`, `quantizedKVStart` i wyrównanych tokenów prefiksu. Ten sam system prompt + ta sama konfiguracja kwantyzacji = ten sam klucz.
3. **Lookup**: jeśli wpis istnieje *i* liczba warstw się zgadza, plik `.safetensors` jest wczytywany i tensory `KVCache.state` każdej warstwy są odtwarzane; ewaluacja biegnie tylko na pozostałych tokenach. `readTokens` wracają jako `cacheReadInputTokens` (klient Anthropic widzi je jako rozliczeniowe tokeny z cache, klient OpenAI jako `prompt_tokens_details.cached_tokens`).
4. **Zapis**: przy chybicie, po generacji, tensory cache zapisuje `MLX.save(arrays:)` plus metadane JSON obok (liczba warstw, stan meta per warstwa, liczba tokenów, typ silnika); `prepareWriteTarget` pilnuje wolnego miejsca i budżetu LRU puli (domyślnie 10 GB, `DiskKVCacheManager.defaultMaxSizeBytes`), eksmitując najdawniej używane wpisy.

Odtworzenie jest all-or-nothing: jeśli którakolwiek warstwa nie wróci, silnik robi pełny prefill zamiast produkować uszkodzony cache. Prompty krótsze niż 256 tokenów w ogóle omijają ten mechanizm — narzut przerósłby zysk.

Pamięć KV można też **kwantyzować** per profil modelu: `kvBits` (4 lub 8) z `kvGroupSize` (32/64/128) i offsetem `quantizedKVStart`, podawane wprost do `newCache(parameters:)` MLXLMCommon.

## Zarządzany silnik Python

`PythonMLXEngine` (`Sources/MLXInference/PythonManaged/`) deleguje wszystko do `runner.py` (`Sources/PythonRuntime/runner.py`, ~1270 linii) w podprocesie.

### Cykl życia procesu

- `SubprocessManager.start()` rozwiązuje interpreter (zarządzany venv `~/.mlx-station/venv/bin/python3` albo własny Python użytkownika), wybiera świeże `$TMPDIR/mlx_station_<uuid>.sock`, spawnuje `python3 runner.py --socket <path>` i odpytuje o gniazdo maks. 5 s.
- `ProcessWatchdog` monitoruje dziecko; `terminationHandler` przestawia silnik w stan błędu, gdy umrze.
- `UnixSocketClient` (aktor) pisze jedno żądanie JSON na linię i czyta odpowiedzi rozdzielane znakami nowej linii, z limitem ramki 16 MB.

### Protokół IPC

`IPCRequest`/`IPCResponse` (`Sources/MLXInference/PythonManaged/IPCProtocol.swift`) obsługują `ping`, `load`, `generate`, `abort`, `unload`, `clear_cache` (plus warianty batch/VLM/audio w `runner.py`). Odpowiedzi streamingowe to zdarzenia: `token` (z TPS, TTFT, tokenami promptu, księgowaniem cache, statystykami akceptacji draftu), potem `done`, albo `aborted`/`error`.

### Co runner.py robi, a Swift nie

- **Dekodowanie spekulatywne**: ładuje model draft, sprawdza zgodność `vocab_size`, generuje z tokenami draftu i raportuje `accepted_draft_tokens`/`total_draft_tokens`.
- **Adaptery LoRA przy ładowaniu** (`mlx_lm.load(..., adapter_path=...)`).
- **Start klastrowy**: przy ≥2 skonfigurowanych węzłach podproces startuje przez `mlx.launch` z wygenerowanym plikiem hostfile JSON.
- **Strukturalne dekodowanie prawdziwymi gramatykami**: jeśli w venv jest `outlines-core` lub `xgrammar`, ograniczają logity wprost; w przeciwnym razie `JSONConstraintLogitsProcessor` (lekki deterministyczny walidator prefiksu) jest siatką bezpieczeństwa.
- **Audio**: transkrypcja i TTS na runtime'ach mlx-audio.
- **Cache promptu w procesie**: modułowy `cached_prompt_kv` kluczowany sygnaturą prefiksu tokenów, plus te same pliki cache dyskowego co silnik Swift (ten sam schemat kluczy — prefiks zcache'owany przez jeden silnik jest czytelny przez drugi).

`wired_memory_limit` jest honorowany w procesie przez limitowanie alokacji wired tam, gdzie wersja MLX to wspiera.

## Batching, kolejka i rezydencja

### `InferenceRequestQueue`

Kolejka (`Sources/MLXInference/Queue/InferenceRequestQueue.swift`, aktor) wpuszcza żądania na **biletach**. `acquire(modelId:allowBatching:)` decyduje o współbieżności:

- inny model generuje → czekaj;
- ten sam model i żądanie pozwala na batching → działaj współbieżnie do `maxConcurrentRequests`.

**Handlery przerwania per bilet** pozwalają administratorowi zatrzymać konkretne żądanie z kolejki. `cancelAll` czyści listę oczekujących — używane przy wyładunku modelu.

### `ContinuousBatchScheduler`

`runConcurrentBatch` (`Sources/MLXInference/Queue/ContinuousBatchScheduler.swift`) bierze żądania dla tego samego modelu, sprawdza batchowalność i przepuszcza je przez `ThrowingTaskGroup` z izolacją tokenów per `requestId`: tokeny każdego żądania są zbierane i wysyłane z jego ID, więc przeplecione strumienie nigdy się nie mieszają. Żądania z obrazami albo z ID zawierającym słowa kluczowe VLM (`vlm`, `vision`, `llava`, `pixtral`, `paligemma`, `qwen2-vl`, `qwen2.5-vl`, `gemma-3`) są wymuszane sekwencyjnie.

### Pula slotów i rezydencja modeli

`ModelSlotPool` (`Sources/MLXCore/Daemon/ModelSlotPool.swift`, aktor) prowadzi załadowane modele jako wpisy `ModelSlotEntry` z alokowanymi bajtami, flagami przypięcia, licznikami aktywnych żądań i znacznikami LRU (`touch`, `beginRequest`, `endRequest`). Granice wyznaczają dwa pokrętła: `maxConcurrentModels` (liczba) i `memoryBudgetBytes` (suma szacowanych śladów). `registerLoad` eksmituje najstarsze nieaktywne, nieprzypięte sloty, aż nowy model się zmieści; przypiętych modeli LRU nigdy nie eksmituje. Stan slotów zasila `/api/ps`, widok „Downloaded Models” i `mlxctl ps`.

### Keep-alive: `ModelLifecycleManager`

Aktor cyklu życia jednego modelu ze stanami `unloaded → loading → ready`. Po ostatniej inferencji licznik `DispatchSourceTimer` (domyślnie 300 s, konfigurowalne) wyładowuje model przez callback do silnika. Ostrzeżenia o ciśnieniu pamięci dynamicznie skracają to okno (zob. [Przegląd architektury](architektura#korzeń-kompozycji-mlxdaemon)).

## Sanityzacja parametrów

Wszystkie parametry próbkowania przechodzą `GenerationParameters.sanitized()` przed dotknięciem silnika — temperatura klamrowana do 0–2, `max_tokens` do 1–32768, `kvBits` do {4, 8}, `kv_group_size` do {32, 64, 128}, sekwencje stopu do ≤16 × 128 znaków, `diskCacheDir` odrzucane przy zawartości `..` czy NUL, `structured_decoding_mode` ograniczone do `auto | strict_grammar | repair_only`. To miejsce, gdzie wrogliwy klient nie skorumpuje stanu silnika swoimi parametrami.

Dalej: [Serwer HTTP i translacja protokołów](serwer).
