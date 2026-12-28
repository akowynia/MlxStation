---
title: Serwer HTTP i translacja protokołów
parent: Pod maską
nav_order: 3
---

# Serwer HTTP i translacja protokołów

Lokalne API to serwer HTTP [Hummingbird 2](https://github.com/hummingbird-project/hummingbird), składany w `APIServer` (`Sources/MLXServer/Server/APIServer.swift`). Słucha na jednym porcie (domyślnie `11434`, celowo zgodnym z Ollama, żeby istniejące narzędzia działały bez zmian) i mówi trzema protokołami naraz.

## Stos middleware

Każde żądanie przechodzi przez cztery middleware, nim zobaczy je kontroler:

| Kolejność | Middleware | Zadanie |
|---|---|---|
| 1 | `CORSMiddleware` | Egzekwuje skonfigurowaną allowlistę Origin |
| 2 | `SecurityMiddleware` | Walidacja Host (DNS rebinding), uwierzytelnianie, role |
| 3 | `TelemetryMiddleware` | Pisze wiersz `request_telemetry` (model, tokeny, TTFT, TPS, szczyt pamięci) |
| 4 | `TrafficInspectorMiddleware` | Otwiera ślad w buforze pierścieniowym w pamięci |

`SecurityMiddleware` (`Sources/MLXServer/Server/Middlewares/SecurityMiddleware.swift`) jest najciekawszy:

- **Ochrona przed DNS rebinding** — nagłówek `Host`/`:authority` musi być loopbackiem (`localhost`, `127.0.0.1`, `::1`) albo ze skonfigurowanych `allowedHosts`; przy włączonej ekspozycji akceptowane są też realne adresy interfejsów maszyny (enumerowane przez `getifaddrs` + `getnameinfo`) i lokalna nazwa Bonjour. Strona przeglądarki z `evil.example` reboundująca na Twoje IP zostaje odrzucona przed routingiem.
- **Uwierzytelnianie** — tokeny `Bearer` lub `x-api-key` są rozstrzygane przez `tokenValidator` do `APIKeyRole` (`admin`, `inference`, `none`). Na localhoście opcjonalne, ale *obowiązkowe* od momentu włączenia `exposeToNetwork`.
- **Egzekwowanie ról** — endpointy administracyjne (prefiksy: `/api/delete`, `/api/storage`, `/api/kb`, `/api/lora`, `/api/inspector`, `/api/routing`, `/api/benchmarks`, `/api/ps`, `/api/stats`, `/api/hardware`, `/api/pull`) wymagają roli `admin`; inferencyjne przyjmują `inference` lub `admin`.
- `/` i `/api/version` zostają publiczne, żeby health-checki i klienci Ollama mogły sondować żywotność.

## Tablica tras

```
GET  /                            → "Ollama is running" (health, publiczny)
GET  /api/version                 → {"version":"0.1.30"} (publiczny)

POST /v1/chat/completions         → czat OpenAI (streaming SSE)
POST /v1/completions              → legacy completions OpenAI
GET  /v1/models                   → lista modeli OpenAI
POST /v1/embeddings               → embeddingi OpenAI
POST /v1/rerank                   → rerank (styl Jina/Cohere)
POST /v1/audio/transcriptions      → audio → tekst
POST /v1/audio/speech              → tekst → audio

POST /v1/messages                 → wiadomości Anthropic (streaming SSE)

GET  /api/tags                    → lista modeli Ollama
POST /api/show                    → info o modelu (Ollama)
POST /api/chat                    → czat Ollama (streaming NDJSON)
POST /api/generate                → generate Ollama (streaming NDJSON)
POST /api/pull                    → pull zgodny z Ollama (proxuje do HFDownloader)
POST /api/embed, /api/embeddings  → embeddingi Ollama

GET/POST/DELETE /api/ps, /api/delete, /api/stats, /api/storage,
GET/POST /api/benchmarks…, /api/hardware/llmfit, /api/telemetry/hardware,
GET/POST/DELETE /api/kb/…, /api/lora/…, /api/inspector/traces,
GET/PUT/DELETE /api/routing/aliases               → zarządzanie i CLI
```

## Jeden pipeline, trzy protokoły

Trzy kontrolery czatu (`OpenAIChatController`, `AnthropicChatController`, `OllamaChatController` w `Sources/MLXServer/Controllers/`) są cienkimi **adapterami**. Każdy:

1. dekoduje DTO swojego protokołu,
2. normalizuje wiadomości/narzędzia do modelu kanonicznego (`CanonicalChatMessage`, `CanonicalToolDefinition`),
3. uruchamia to samo wspólne jądro: `ModelResolver` → lifecycle/ładowanie → `ToolBridgeCoordinator.prepare` → bilet kolejki → `engine.generate`,
4. re-serializuje tokeny do formatu streamingu swojego protokołu.

Różnice protokołów obsłużone tam, gdzie naprawdę są różne:

- **Format streamingu**: OpenAI i Anthropic używają SSE (`data: {json}\n\n`, zakończone `data: [DONE]` dla OpenAI — zob. `SSEStreamWriter`); Ollama używa NDJSON, jeden obiekt JSON na linię, ostatni obiekt z `done: true` (`NDJSONStreamWriter`).
- **Cache promptu Anthropic**: breakpointy `cache_control` w żądaniu mapują się na tryb `cacheControlEnabled` silnika, który obniża granicę bloku cache KV ze 256 tokenów do 1, żeby cache powstawał dokładnie na oznaczonych punktach. Odpowiedź raportuje wtedy `cache_read_input_tokens` / `cache_creation_input_tokens` w formacie Anthropic.
- **Semantyka `:latest` Ollama**: nazwy modeli się normalizuje — router obcina sufiksy `:latest`, a aliasy rozwiązują się najpierw.
- **Parametry próbkowania**: pokrętła każdego protokołu (temperature, top_p, top_k, kary, sekwencje stopu, formaty JSON) mapują się na wspólny `GenerationParameters` po sanityzacji.

## Rozwiązywanie modeli i routing

Przed każdym żądaniem stoją dwa aktory:

**`ModelRouter`** (`Sources/MLXServer/Routing/ModelRouter.swift`) trzyma trasy aliasów utrwalane jako JSON. Alias np. `szybki` → główny `mlx-community/Llama-3.2-3B-Instruct-4bit`, fallback `…-1B`, z opcjonalnymi nadpisaniami próbkowania/kontekstu i flagą `fallbackOnMemoryWarning`. Fallback wybierany jest automatycznie, gdy monitor ciśnienia pamięci zgłasza ostrzeżenie/krytyczne w chwili rozwiązywania — *wirtualny* model, który degraduje do lżejszego podciośniętego Maca. Aliasy samoreferencyjne są odrzucane.

**`ModelResolver`** (`Sources/MLXServer/Routing/ModelResolver.swift`) mapuje (przez alias) nazwę na fizyczny zarejestrowany model: dokładne ID, potem dopasowanie case-insensitive dokładne/sufiksowe/podłańcuchowe wobec wszystkiego zarejestrowanego w pulach (więc `qwen2.5-coder` znajdzie `mlx-community/Qwen2.5-Coder-14B-Instruct-4bit`). Wynik rozwiązywania niesie rekomendację silnika i nadpisania profilu do kontrolera.

## Streaming: SSE i NDJSON

`SSEStreamWriter`/`NDJSONStreamWriter` (`Sources/MLXServer/Streaming/`) to bezstanowi helperzy formatujący i wypychający chunki. Handler streamingowy iteruje `AsyncThrowingStream<GenerationToken>` silnika:

- tekst tokenu → delta protokołu (OpenAI `choices[0].delta.content`, Anthropic `content_block_delta`, Ollama `message.content`),
- końcowy token z metrykami → payload użycia/finish (i Anthropic `message_delta` z tokenami wyjściowymi),
- przerwania/błędy → zakończenie właściwe dla protokołu (zdarzenie błędu SSE, NDJSON z `error`).

Ponieważ tokeny są przekazywane w chwili, gdy detokenizator odda tekst, TTFT mierzony w silniku jest TTFT mierzonym na gnieździe klienta (minus lokalny transport).

## Traffic Inspector

`TrafficInspectorStore` (`Sources/MLXServer/Inspector/TrafficInspectorStore.swift`) to **bufor pierścieniowy w pamięci** (bez nieograniczonego wzrostu, nic nie ląduje na dysku). Każdy `TrafficTraceRecord` przechowuje: metodę/endpoint, żądany vs rozwiąazny model, dopasowany alias i użycie fallbacku, kod statusu, aplikację kliencką, flagę streamingu, rozbicie czasów (`queueMs`, `prefillMs`, `decodeMs`, `ttftMs`, `totalMs`), współczynnik trafień cache i `ToolBridgeTrace` (wykryty dialekt, użycie mostka promptowego, blok rozumowania, wykryte rodzaje tagów, każda naprawa JSON). W trybie prywatności treść promptów/rozumowania jest zastępowana znacznikami redakcji przed zapisem. `/api/inspector/traces` wystawia bufor z filtrami (`endpoint`, `errors_only`, `repaired_only`, `limit`).

## Discovery: Bonjour

`BonjourAdvertiser` (`Sources/MLXServer/Server/BonjourAdvertiser.swift`) ogłasza `_mlxstation._tcp` przez `NWListener` — ale **tylko gdy ekspozycja sieciowa i uwierzytelnianie są włączone razem** (`shouldAdvertise`). Rekord TXT jest celowo minimalistyczny: wersja API, `openai,anthropic,ollama` i port. Zero tokenów, ścieżek, identyfikatorów. Połączenia przychodzące do listenera są natychmiast anulowane — służy wyłącznie discovery, prawdziwy ruch idzie na port HTTP.

Dalej: [Hub modeli i pobieranie](hub).
