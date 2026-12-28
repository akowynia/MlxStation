---
title: Model bezpieczeństwa
parent: Pod maską
nav_order: 8
---

# Model bezpieczeństwa

MLX Station uruchamia lokalny serwer HTTP, który potrafi wykonywać inferencję, pobierać modele, zarządzać wolumenami i wywoływać zewnętrzne narzędzia MCP. Ta kombinacja zasługuje na prawdziwą postawę bezpieczeństwa — i kod ją ma. Zasady projektowe: **localhost jest domyślnie bezpieczny, ekspozycja wymaga uwierzytelniania, sekrety nigdy nie dotykają dysku ani logów, a wszystko, co ciągnie zdalne treści, waliduje skąd je ciągnie.**

## Sekrety: najpierw Keychain

`SecretStore` (`Sources/MLXCore/Security/SecretStore.swift`) zarządza dokładnie trzema sekretami: kluczem administratora API, kluczem inferencji API i tokenem Hugging Face.

- Głównym magazynem jest **Keychain macOS** (usługa `com.arturkowynia.mlxstation`).
- Gdy Keychain jest niedostępny, sekrety spadają na plik o uprawnieniach `0600` w `~/.mlx-station/` — i znikają z fallbacku, gdy tylko zapis do Keychain znów zadziała.
- Klucze API generuje `SecRandomCopyBytes` (32 bajty, base64url, z prefiksami `mlxs_adm_`/`mlxs_inf_` wg roli).
- Walidacja tokenów używa **porównania timing-safe** (`timingSafeEquals`) — bez porównywania z wczesnym wyjściem, które mogłoby wyciec materiał klucza kanałem ubocznym czasu odpowiedzi.
- Testy używają magazynu w pamięci; nic prawdziwego nie potrzebuje Keychaina w CI.

## Uwierzytelnianie i role

`SecurityConfiguration` + `SecurityMiddleware` (zob. [Serwer HTTP](serwer#stos-middleware)):

- **Domyślnie**: brak authu na localhoście. Lokalny serwer, który sobie odpaliłeś, nie powinien żądać klucza.
- **Od momentu włączenia `exposeToNetwork` auth jest obowiązkowy** — `isAuthRequired` jest pochodne (`exposeToNetwork || requireAuthOnLocalhost`), nie konfigurowalne. Nie da się zbudować nieuwierzytelnionego serwera wystawionego na LAN.
- Dwie role: `inference` (chat/completions/embeddings/audio) i `admin` (storage, modele, KB, LoRA, inspector, routing, benchmarki, `/api/ps`, `/api/stats`). Middleware egzekwuje rolę względem tablicy prefiksów endpointów przed routingiem.
- **Ochrona przed DNS rebinding**: nagłówek Host musi być loopbackiem, jawnie dozwolony albo (przy ekspozycji) jednym z realnych adresów interfejsów/nazwy hosta maszyny. To zabija klasyczny rebinding, w którym publiczna strona, którą odwiedzasz, resolvuje się na `127.0.0.1:11434` i skryptowo pędzi po Twoim lokalnym serwerze.

## SSRF i higiena poświadczeń

Każdy komponent, który podąża za zdalnymi URL-ami, ma zabezpieczenie:

- **Pobieranie z HF**: delegate authu obcina nagłówek `Authorization` przy każdym przekierowaniu opuszczającym dozwolony host — tokeny nigdy nie są przekazywane do CDN ani hostów trzecich.
- **Paginacja HF**: URL-e następnych stron z nagłówka `Link` są akceptowane tylko, jeśli zostają na dozwolonym hoście bazowym.
- **MCP**: `resolveExecutableURL` waliduje skonfigurowane polecenia przed spawnem; serwery stdio mają limity zasobów, a ich stderr jest przechwytywany *zredagowany*.
- **Ingestia KB**: URL-e plików dokumentów muszą się rozstrzygać wewnątrz dozwolonych korzeni (bez `../`, bez ucieczek symlinkami), zanim zostaną przeczytane.
- **Ścieżki cache KV**: `DiskKVCacheManager` sprawdza path traversal i symlinki przy każdym zapisie, a katalogi cache z parametrów żądania (`diskCacheDir`) są odrzucane przy zawartości `..` czy NUL.
- **ID modeli**: `StoragePoolManager.validateSafeModelId` odrzuca ID, które mogłyby uciec z katalogu puli (to właśnie zatrzymuje `modelId = "../../Documents"` przed zapisem do systemu plików).
- **Łańcuch przekierowań**: pobieranie modeli, które przechodzi między hostami, robi to bez poświadczeń (wyżej), a wszystkie statusy błędów HTTP wracają jako typowane porażki, nie są ślepo zapisywane.

## Redakcja wszędzie

`SecretRedactor` (`Sources/MLXCore/Security/SecretRedactor.swift`) nakładany jest na logi, ślady, wiersze audytu i komunikaty błędów przed utrwaleniem lub pokazaniem. Rozpoznaje: nagłówki `Bearer …`, `sk-…`, `hf_…`, `ghp_…`/`github_pat_…`, tokeny `mlxs_adm_/inf_/sess_…`, klucze dostępowe AWS `AKIA…` oraz pary klucz–wartość (`"api_key": "…"`, `password=…` itd.) w kształcie JSON i query-stringu — z limitem ucięcia 4 KB. **Tryb prywatności** Traffic Inspectora idzie dalej: z śladów wypada cała treść promptów i rozumowania, zostaje tylko metadane strukturalne (czasy, modele, diagnostyka mostka narzędzi).

Wiersze audytu wywołań narzędzi przechowują **wyłącznie zredagowane argumenty** — widać, *które* narzędzie i jakim kształtem, nie sekrety, które mogły leżeć w środku.

## Reguły ekspozycji sieciowej

- **CORS**: originy muszą być na skonfigurowanej allowliście (`CORSMiddleware`); domyślnie zamknięte.
- **Discovery Bonjour**: ogłaszane tylko przy ekspozycji *i* authu; rekord TXT zawiera wyłącznie wersję/protokoły/port — zero identyfikatorów, ścieżek, tokenów.
- **Płaszczyzna admina**: nawet z ważnym kluczem inferencji endpointy zarządzania pozostają admin-only.
- **Hostfile klastrowy**: generowany JSON hostfile zapisywany jest `0600` w ścieżce tymczasowej.

## Co jest świadomie otwarte

`GET /` i `GET /api/version` odpowiadają bez authu (kompatybilność z klientami Ollama i sondy żywotności), ale nie wyciekają nic poza „running” i wersją. Powierzchnia inferencji na localhoście bez authu to wymianenny komfort: ten sam model zaufania co każdy inny lokalny serwer modeli (Ollama, llama.cpp server), z opcją wymagania authu lokalnie (`requireAuthOnLocalhost`), gdy go chcesz.

Dalej: [Aplikacja, demon i CLI](aplikacja).
