---
title: Tool calling i MCP
parent: Pod maską
nav_order: 6
---

# Tool calling i MCP

Małe modele lokalne (1B–20B) są fatalne w jednej rzeczy szczególnie: wysyłaniu wywołań narzędzi w formacie *Twojego* klienta, jako poprawnym JSON-ie, za pierwszym razem. Mostek narzędziowy MLX Station to pipeline dedykowany temu, by to było niezawodne. Leży w `Sources/MLXInference/Tools/` i uruchamia się dla każdego żądania czatu z narzędziami.

## Pipeline

```
żądanie klienta (narzędzia OpenAI / Anthropic / Ollama)
   ▼
ToolDialectDetector      — powąchaj szablon czatu modelu → profil dialektu
   ▼
ToolSchemaOptimizer      — budżet SLM: przytnij schematy do tego, co mały model udźwignie
   ▼
ToolPromptCompiler       — decyzja: natywny szablon czy mostek promptowy
   ▼
InferenceEngine          — (opcjonalnie) dekodowanie JSON ograniczone gramatyką
   ▼
ToolCallStreamParser     — normalizacja dialektów w strumieniu + izolacja rozumowania
   ▼
JSONRepairEngine         — deterministyczna naprawa uszkodzonych payloadów
   ▼
kanoniczne wywołania narzędzi → format protokołu Twojego klienta
```

`ToolBridgeCoordinator.prepare()` (`Sources/MLXServer/Controllers/Common/ToolBridgeCoordinator.swift`) uruchamia pierwsze trzy kroki i wręcza każdemu kontrolerowi identyczny `PreparedToolBridge` — kolejny powód, dla którego trzy adaptery protokołów są cienkie.

## Detekcja dialektu: przeczytaj szablon czatu

`ToolDialectDetector` ładuje `tokenizer_config.json` modelu (albo `chat_template.jinja`), z bezpiecznym limitem 2 MB, i przygląda się szablonowi Jinja:

- `<|channel|>` + `commentary` → **Harmony** (GPT-OSS)
- `<function=` / `<parameter=` → **Qwen3 XML**
- bloki JSON Hermes, `<|python_tag|>` Llamy, `[TOOL_CALLS]` Mistrala, natywne tagi Gemmy… każda rozpoznawana po znacznikach szablonu
- brak logiki narzędzi w szablonie → dialekt **prompt bridge** (model nigdy nie trenował narzędzi)

Bez szablonu decydują heurystyki po ID modelu. Wyjściowy `ModelToolProfile` niesie dialekt, czy szablon *natywnie* wspiera narzędzia i zalecany tryb optymalizacji SLM.

## Kompilacja: natywny szablon albo mostek promptowy

`ToolPromptCompiler` decyduje, jak narzędzia trafiają do modelu:

- **Natywnie** (szablon wspiera narzędzia): specyfikacje przechodzą do szablonu tokenizatora (z dyrektywą tool-choice wstrzykniętam tam, gdzie szablony potrzebują kopniaka).
- **Mostek promptowy** (modele nietrenowane): narzędzia są kompilowane w zwięzły tekstowy kontrakt dołączany do rozmowy — nazwa, opis i *odchudzony* schemat argumentów. Model proszony jest o odpowiedź w prostej składni kanonicznej, którą rozpoznaje parser strumienia.

Odchudzaniem zajmuje się `ToolSchemaOptimizer`: mały model wykoleja się przy złożonym 4 KB zagnieżdżonym JSON-schemacie, więc optymalizator działa w budżecie tokenów (`defaultMaxToolsBudget`), obcinając opisy, spłaszczając zagnieżdżenia i promując narzędzie wskazane przez `tool_choice`. Trim jest obserwowalny — ślad inspektora pokazuje, co model naprawdę widział.

## Dekodowanie ograniczone: gramatyka na logitach

Gdy klient prosi o ustrukturyzowane wyjście (`response_format: json_schema`), silnik nie ma *nadziei* na poprawny JSON:

- **Natywny silnik Swift**: `StructuredJSONLogitProcessor` (`Sources/MLXInference/Tools/StructuredJSONLogitProcessor.swift`) to automat stanów skompilowany z JSON Schema. Przy każdym kroku dekodowania **maskuje logity** do tokenów, które utrzymują wyjście poprawnym — model dosłownie nie może wygenerować niepoprawnego JSON-a dla wspieranych schematów. Komponuje się ze zwykłym samplerem przez `CompositeLogitProcessor`. Wspierane słowa kluczowe wylicza `JSONSchemaSupportChecker` (type/properties/required/items/enum/…; wszystko wymyślne jak `$ref`, `anyOf`, `pattern`, progi — poza).
- **Silnik Python**: jeśli w venv jest `outlines-core` albo `xgrammar`, prawdziwe silniki gramatyczne ograniczają generację; w przeciwnym razie siatką bezpieczeństwa jest `JSONConstraintLogitsProcessor` z `runner.py` (deterministyczny walidator prefiksu).
- **Routing**: `AdaptiveInferenceEngine.shouldPreferPythonForStructuredDecoding` wysyła żądania `strict_grammar` z schematami niewspieranymi w Swifcie do Pythona. Tryb `repair_only` wyłącza maskowanie i polega na naprawie po fakcie.

Szczegół warsztatowy: FSM Swifta normalizuje piece tokenizatora (znaczniki `▁`/`Ġ` → spacje) przy budowie tablicy tokenów, żeby maski zgadzały się z tym, co tokenizator faktycznie emituje.

## Parsowanie w strumieniu i naprawa

`ToolCallStreamParser` (`Sources/MLXInference/Tools/ToolCallStreamParser.swift`, ~900 linii) to automat stanów nad *żywym strumieniem tokenów*, bezpieczny na granicach tokenów (tag rozcięty na dwa tokeny też jest rozpoznawany). Wykrywa osiem formatów wywołań:

Hermes/Qwen XML, samodzielne `<function=…>`, `<|python_tag|>` Llamy, `[TOOL_CALLS]` Mistrala, natywny Gemmy, kanały Harmony, płotki ```json w markdownie i surowe obiekty JSON na granicach wiadomości.

Równolegle izoluje **rozumowanie** (tagi myślenia, kanały analizy Harmony) w osobne zdarzenia strumienia, ma ochronę DoS 256 KB na bufor narzędzi i zapisuje każde wykrycie do śladu inspektora (`detectedTagKinds`).

Gdy wykryty payload wywołania jest uszkodzony — klasyczna porażka modelu 3B — `JSONRepairEngine` stosuje deterministyczne, nawrotu-nie-robjące naprawy: obcięcie płotków markdown, usunięcie prozy przed pierwszą `{`, wyrównanie nawiasów i cudzysłowów, cytowanie kluczy gołych, domknięcie wiszących struktur, zamiana pojedynczych cudzysłowów, likwidacja przecinków końcowych. Każda zastosowana reguła ląduje w `ToolBridgeRepairTrace`, a `was_repaired` propaguje do tabeli audytu (`tool_call_audit` przechowuje **zredagowane** argumenty).

Efekt netto: klient wysyła narzędzia w formacie OpenAI; model Gemmy odpowiada JSON-em w płotku markdownu z pojedynczymi cudzysłowami i wiszącym nawiasem; klient i tak dostaje czystą tablicę `tool_calls` OpenAI — a Ty widzisz dokładnie, które naprawy tego dokonały.

## Klient MCP

`MCPClientManager` (`Sources/MLXInference/MCP/MCPClientManager.swift`, aktor) czyni zewnętrzne serwery narzędzi dostępne jako kanoniczne narzędzia:

- **Transporty**: stdio (spawn konfigurowanego polecenia przez `Process`, JSON-RPC po stdin/stdout linia po linii, z zredagowanym przechwytem stderr) i HTTP/SSE JSON-RPC.
- **Utwardzenie**: ścieżka polecenia jest walidowana/rozstrzygana (`resolveExecutableURL`); błędy konfiguracji wracają jako typowane `MCPClientError`.
- **Namespacing**: każde narzędzie serwera staje się `serverName__toolName` po sanityzacji; kolizje nazw między serwerami są niemożliwe z konstrukcji.
- **Odkrywanie**: po `connect` odpowiedź `tools/list` parsuje się na `MCPToolDescriptor`y i wystawia modelowi jako kanoniczne definicje — model nie wie i nie obchodzi go, że narzędzie jest zewnętrzne.
- **Human-in-the-loop**: w UI czatu wywołanie narzędzia MCP wydane przez model wstrzymuje generację i pokazuje arkusz zatwierdzenia z dokładnymi argumentami; zgoda wykonuje `tools/call` i podaje wynik z powrotem do rozmowy. Świadomie: lokalne wykonywanie zewnętrznych narzędzi powinno domyślnie wymagać człowieka.
- **Trwałość**: konfiguracje serwerów leżą w JSON i podpinają się ponownie przy starcie.

Dalej: [Bazy wiedzy i RAG](rag).
