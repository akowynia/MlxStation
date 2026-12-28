---
title: Hub modeli i pobieranie
parent: Pod maską
nav_order: 4
---

# Hub modeli i pobieranie

Integracja Hugging Face obejmuje `Sources/MLXHub/` (klient, downloader, DTO) i `LLMFitEstimator` w MLXCore. Pokrywa wyszukiwanie, szacowanie dopasowania do sprzętu i wznawialne pobieranie do pul magazynowania.

## Wyszukiwanie na Hubie

`HFHubClient` (`Sources/MLXHub/Client/HFHubClient.swift`) rozmawia z API modeli Hugging Face:

- `searchModelsPage` wysyła zapytanie z `HFQueryParameters` (tekst, kwantyzacja, rodzina, przedziały liczby parametrów, sortowanie) i zwraca stronę `HFModelCard` plus URL następnej strony.
- **Paginacja jest walidowana, nie ufana**: `parseNextPageURL` parsuje nagłówek `Link`, a `isAllowedPaginationURL` akceptuje tylko URL-e na tym samym dozwolonym hoście bazowym. Złośliwa lub przejęta odpowiedź nie przekieruje klienta na dowolne hosty przez paginację.
- `fetchModelDetails` pobiera pojedynczą kartę; `resolveDownloadURL` buduje URL pobierania `resolve/main/...` dla pliku repo.
- **Modele gated**: gdy token HF jest zapisany (Keychain przez `SecretStore`), żądania są autoryzowane. `RedirectStrippingAuthDelegate` obcina nagłówek `Authorization` w chwili, gdy przekierowanie opuszcza `huggingface.co` — token nigdy nie wycieka do CDN ani hostów trzecich podczas (normalnego) łańcucha przekierowań na `cdn-lfs.huggingface.co`.

## LLMFit: czy to się zmieści w moim Macu?

`LLMFitEstimator` (`Sources/MLXCore/Hardware/LLMFitEstimator.swift`) odpowiada na pytanie Explorera „zmieści się w RAM?” *zanim* cokolwiek pobierzesz. Odwzorowuje podejście open-source'owego projektu [llmfit](https://github.com/AlexsJones/llmfit) (katalog + roofline przepustowości dla TPS), z katalogiem w bundlu i opcjonalnym odświeżaniem z publikowanego `hf_models.json` (limit 10 MB).

### Krok 1: liczba parametrów

Trzy źródła, wg priorytetu:

1. **Dopasowanie katalogowe** — fuzzy match ID modelu do katalogu (zna liczby parametrów, aktywne parametry MoE, domyślny kontekst, oceny jakości).
2. **Parsowanie z ID** — np. `Qwen2.5-Coder-14B-Instruct-4bit` → 14B, ze świadomością MoE gdy nazwa koduje aktywne parametry.
3. **Policzenie z rozmiaru na dysku** — `params ≈ rozmiarGB / bytesPerParam(kwant)`.

### Krok 2: szacowanie pamięci

```
weightBytes      = rozmiar na dysku jeśli znany, inaczej params × bytesPerParam(kwant)
activeWeightGB   = weightGB × min(1, activeRatio + 0.05)   (MoE: tylko aktywne eksperty skalują)
kvGBPer1KTokens  = max(0.025, 0.014 × √totalParamsB) × kvBitScale(4-bit: 0.28, 8-bit: 0.52, fp16: 1.0)
kvMemory         = (kontekst / 1024) × kvGBPer1KTokens
runtimeOverhead  = 0.55 GB
total            = weightBytes + kvMemory + runtimeOverhead
```

Poziomy dopasowania względem użytecznej pamięci unified (z `HardwareProfile`): **perfect** < 55% zajęte, **good** < 78%, **marginal** < 96%, inaczej **too tight**.

### Krok 3: szacowanie prędkości (roofline przepustowości)

Dekodowanie na Apple Silicon jest ograniczone przepustowością pamięci, więc:

```
effectiveBandwidth = przepustowośćChipu × 0.58 (sprawność Apple Silicon) × kalibracja
trafficPerToken    = activeWeightGB + 0.25 × (kontekst/1024 × kvGBPer1KTokens)
rawTps             = effectiveBandwidth / trafficPerToken
```

z karą ×0.65 powyżej 88% wykorzystania pamięci i ×0.15 powyżej 98% (thrashing swapu). Szacunek jest widoczny per model w Explorerze i przez `GET /api/hardware/llmfit`, a wyniki benchmarków go później kalibrują (`llmFitCalibrationFactor`).

## Pipeline pobierania

`HFDownloader` (`Sources/MLXHub/Downloader/HFDownloader.swift`, aktor) pobiera repo modelu do wybranej puli:

1. **Walidacja** ID modelu (`StoragePoolManager.validateSafeModelId` — odrzuca path traversal i niepoprawne znaki, zanim zbuduje się jakakolwiek ścieżka).
2. **Pobranie listy plików** z repo i rozstrzygnięcie URL-i.
3. **Pobieranie plików** przez `URLSessionDownloadTask`, maks. 3 równolegle (`maxConcurrentDownloads`), każdy do 5 prób. Przerwane pobierania wznawiają się z danych częściowych, gdy URLSession je dostarczy.
4. **Postęp**: delegate ogranicza callbacki do 10 Hz (płynne UI, tanio dla aktora).
5. **Weryfikacja**: `ModelChecksumValidator` sprawdza sumy kontrolne tam, gdzie repo je publikuje (ETag/SHA256).
6. **Rejestracja**: po sukcesie model ląduje w `registered_models` z przypisaniem do puli i pojawia się w `/v1/models`, `/api/tags`, `mlxctl ls`.

Ponieważ pobieranie strumieniuje na wolumen docelowej puli, model na zewnętrznym SSD nigdy nie dotyka dysku systemowego. `StoragePoolManager` śledzi wolne miejsce per wolumen (`DiskSpaceTracker`) i może odmówić pobrania, które zapełniłoby dysk.

## Pule magazynowania

*Pula magazynowania* to katalog (dowolny zamontowany wolumen) zarejestrowany w tabeli `storage_pools`, jeden oznaczony jako domyślny. Zarejestrowane modele odwołują się do swojej puli, więc jedna lista modeli rozciąga się na wolumeny. Administracja pulami żyje pod `/api/storage` i w `mlxctl storage`. Dyskowy cache KV też alokuje wewnątrz aktywnej puli (z własnym budżetem LRU 10 GB), trzymając cache blisko modeli, które go wyprodukowały.

Dalej: [Telemetria Apple Silicon](telemetria).
