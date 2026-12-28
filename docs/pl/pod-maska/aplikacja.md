---
title: Aplikacja, demon i CLI
parent: Pod maską
nav_order: 9
---

# Aplikacja, demon i CLI

Jeden program wykonywalny (`MLXStation`) to trzy produkty: aplikacja GUI, bezgłowy demon i proces macierzysty dołączonego CLI `mlxctl`. Ta strona opisuje, jak są składane i jak `mlxctl` rozmawia z demonem.

## Aplikacja SwiftUI

`MLXStationApp` (`Sources/MLXStationApp/App/MLXStationApp.swift`) deklaruje trzy sceny:

- **`WindowGroup`** — główne okno (Explorer, Downloads, Chat, Benchmarks, Training, Knowledge, Telemetry, Inspector, Settings w sidebarze).
- **`MenuBarExtra`** (styl okna) — żywy status: stan serwera, załadowany model, TPS. Ikona to mini automat: `bolt.circle.fill` podczas generowania, `exclamationmark.triangle.fill` przy ostrzeżeniach, zwykłe `cpu` w spoczynku.
- **`Settings`** — standardowa scena ustawień.

Przy starcie `.task` buduje cały backend przez `AppEnvironment.createDefault(...)` — demon, bazę, serwer, downloader, wszystkie obiekty stanu. Gdy to zawiedzie (np. pełny dysk), aplikacja spada na **środowisko w pamięci**, więc dalej się otwiera i pokazuje błąd, zamiast umierać na splashu.

### `AppEnvironment`: observable korzeń kompozycji

`AppEnvironment` (`Sources/MLXStationApp/App/AppEnvironment.swift`, ~1400 linii) jest `@Observable` i trzyma każdą usługę plus cały stan UI: profile modeli, biegi benchmarków, kolejkę pobierania, serwery i narzędzia MCP, kolekcje wiedzy, snapshoty telemetrii i historię, aliasy routingu, pule magazynowania, konfigurację klastra, status venva. Widoki czytają go bezpośrednio. Preferencje użytkownika utrwalają się przez `UserDefaults` w hookach `didSet`.

Dwa zachowania warte odnotowania:

- **Planowanie świadome termiki/baterii** — praca w tle (benchmarki, pobieranie) wstrzymuje się, gdy `ThermalPowerMonitor` zgłasza podwyższone ciśnienie termiczne albo bateria spada poniżej progu (domyślnie 25%).
- **Polling telemetrii** — snapshoty sprzętu odświeżają się co 1 s do rolling history, które napędzają wykresy FluidTop i `/api/telemetry/hardware` dla `mlxctl top`.

### Quick Launcher

`QuickLauncherPanel` + `QuickLauncherController` rejestrują **globalny hotkey** (event tap), który wyskakuje z panelem nad wszystkim, co robisz — wybierz model i gadaj od razu. `NSApp.activate(ignoringOtherApps:)` załatwia focus; hotkey wyrejestrowuje się czysto przy zakończeniu.

### App Intents

`MLXStationIntentRuntime` rejestruje skróty/App Intents (start/stop serwera, załadowanie modelu, benchmark) względem żywego demona i silnika, więc akcje MLX Station komponują się z automatyzacją macOS.

## Tryb headless

`MLXStation --headless` uruchamia ten sam program bez UI:

- `AppDelegate` ustawia `NSApplication.setActivationPolicy(.accessory)` (bez ikony w Docku),
- wszystkie okna są chowane,
- ten sam `AppEnvironment` startuje i serwer HTTP wstaje dokładnie jak w GUI,
- `applicationShouldHandleReopen` odmawia pokazania okien (zwraca `false`), więc przypadkowe kliknięcie nie wskrzesza UI,
- zakończenie uruchamia graceful shutdown (serwer, monitory, pula slotów, baza) z ograniczonym oczekwaniem 3 sekund — launchd dostaje czyste wyjście, nie SIGKILL.

Binarna wersja headless parsuje też opcje startu serwera ze środowiska procesu (`ServerStartupOptions.fromProcessInfo()`: nadpisanie portu, ekspozycji, z ostrzeżeniami walidacji wypisanymi na stderr).

### LaunchAgent

`mlxctl service install` pisze `~/Library/LaunchAgents/com.mlxstation.daemon.plist` wskazujący binarium zainstalowanej aplikacji z `--headless`, wyładowuje ewentualny poprzedni agent i robi `launchctl load -w`. `mlxctl service status` sprawdza i plik plist, i żywy ping. Tak MLX Station przeżywa wylogowania i działa, zanim ktokolwiek zaloguje się do GUI — demon jest właścicielem serwera; aplikacja GUI, gdy ją otworzysz, podpina ten sam stack we własnym procesie.

## `mlxctl`

`mlxctl` (`Sources/mlxctl/MLXControlCommand.swift`) to drzewo Swift ArgumentParser:

```
mlxctl run <model>       interaktywny czat (streaming, live overlay TPS)
mlxctl pull <repo>       pobieranie (pasek postępu, wznawialne)
mlxctl ls / ps           modele na dysku / modele w pamięci
mlxctl rm <model>        usunięcie
mlxctl stats             podsumowania użycia z telemetrii żądań
mlxctl top               FluidTop w terminalu
mlxctl bench             benchmarki
mlxctl storage           zarządzanie pulami magazynowania
mlxctl kb                zarządzanie bazami wiedzy i zapytania
mlxctl integrate         symlink CLI z bundla do ~/.local/bin
mlxctl service           instalacja/usuwanie/status LaunchAgenta
```

Opcje globalne: `--host` (domyślnie `http://127.0.0.1:11434`, albo `$MLX_HOST`) i `--api-key` (albo `$MLX_STATION_API_KEY`) — CLI to *kolejny klient* publicznego API HTTP.

### Jak rozmawia

`DaemonAPIClient` (`Sources/mlxctl/Client/DaemonAPIClient.swift`) to klient URLSession: `ping()` sonduje `/api/version` (timeout 2 s) z fallbackiem `/`; czat używa `POST /v1/chat/completions` z `stream: true` i `StreamingDecoder`-a parsującego SSE przyrostowo; pull konsumuje progres NDJSON w stylu Ollama. Zero IPC, zero XPC, zero współdzielonej bazy — `mlxctl` nie linkuje wewnętrzności demona, i właśnie dlatego działa też ze zdalnym demonem przez tunel SSH (`MLX_HOST`).

### Terminal UI

Strona CLI ma własny zestaw renderujący (`Sources/mlxctl/TerminalUI/`): `ANSIColor`, `ProgressBar` (z licznikami bajtów i ETA), `TableRenderer`, `LiveMetricsOverlay` (dolny pasek TPS/TTFT/vram przerysowywany pod streamowanym wyjściem) i `FluidTopRenderer` — terminalowy FluidTop odpytujący `/api/telemetry/hardware` raz na sekundę i przemalowujący panele CPU/GPU/ANE/moc w miejscu.

### Bundling

`mlxctl` leży w bundlu aplikacji (`MLXStation.app/Contents/MacOS/mlxctl`). `mlxctl integrate` (albo przycisk w Settings → Integrations) robi symlink do `~/.local/bin`. Ponieważ CLI mówi wyłącznie HTTP, dołączona kopia działa z każdą działającą instancją, w tym z demonem LaunchAgenta.

## Lokalizacja

Aplikacja ma polską i angielską (`AppLanguage`/`AppLocale`), wybieralne w Ustawieniach; każdy widok dostaje locale środowiska, a `AppEnvironment.currentLanguage` napędza zarówno stringi UI, jak i lokalizowane formatowanie.

---

To koniec pełnej trasy. Wróć do [Pod maską](../pod-maska/) albo na [stronę główną](../).
