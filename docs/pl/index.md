---
title: Dokumentacja (PL)
description: MLX Station — dokumentacja techniczna po polsku
layout: home
nav_order: 30
---

<p align="center">
  <img src="../images/app-icon.png" alt="MLX Station Icon" width="128" height="128" />
</p>

# MLX Station — dokumentacja po polsku

**Natywna stacja robocza macOS i lokalny serwer LLM dla Apple Silicon**

MLX Station to natywna aplikacja macOS w SwiftUI, bezgłowy demon oraz CLI (`mlxctl`) do odkrywania, pobierania, uruchamiania, benchmarkingu i serwowania lokalnych modeli LLM, VLM, embeddingów i audio na Apple Silicon przy użyciu **MLX**.

[Jak to działa pod maską](#jak-to-działa-pod-maską){: .btn .btn-blue .fs-5 .mb-4 .mb-md-0 .mr-2 }
[English documentation](../under-the-hood/){: .btn .fs-5 .mb-4 .mb-md-0 }

---

## Jak to działa pod maską

Sekcja [pod maską](pod-maska/) to szczegółowy przewodnik techniczny po całym stacku:

1. [Przegląd architektury](pod-maska/architektura) — moduły, procesy i przepływ danych
2. [Silniki inferencji](pod-maska/inferencja) — mlx-swift, zarządzane środowisko Python, batching, sloty i cache KV
3. [Serwer HTTP i translacja protokołów](pod-maska/serwer) — Hummingbird, adaptery OpenAI/Anthropic/Ollama i streaming SSE
4. [Hub modeli i pobieranie](pod-maska/hub) — wyszukiwanie na Hugging Face, szacowanie pamięci LLMFit i pipeline pobierania
5. [Telemetria Apple Silicon](pod-maska/telemetria) — jak FluidTop odczytuje ciśnienie pamięci, GPU/CPU/ANE i pobór mocy
6. [Tool calling i MCP](pod-maska/tools-mcp) — detekcja dialektów, dekodowanie gramatyką JSON i pętla zatwierdzania
7. [Bazy wiedzy i RAG](pod-maska/rag) — chunking, embeddingi, przechowywanie wektorów i reranking
8. [Model bezpieczeństwa](pod-maska/bezpieczenstwo) — Keychain, uwierzytelnianie, CORS, SSRF i redakcja sekretów
9. [Aplikacja, demon i CLI](pod-maska/aplikacja) — aplikacja SwiftUI, tryb headless, LaunchAgent i komunikacja `mlxctl`

## Kluczowe funkcje

- **Natywne doświadczenie macOS** — pełna aplikacja SwiftUI, status w pasku menu, Quick Launcher, App Intents i opcjonalny tryb demona `--headless` z wykrywaniem Bonjour.
- **Podwójne silniki inferencji** — modele działają natywnie przez **mlx-swift** lub w zarządzanym środowisku **Python MLX** (`mlx-lm`, `mlx-vlm`, runtime'y audio).
- **Wieloprotokołowe lokalne API** — wbudowany serwer HTTP zgodny z formatami OpenAI, Anthropic i Ollama, wszędzie streaming SSE.
- **Uniwersalny tool calling i MCP** — automatyczna detekcja dialektu, dekodowanie/naprawa JSON gramatyką oraz klient MCP z zatwierdzaniem przez człowieka.
- **Explorer Hugging Face** — wyszukiwanie i filtrowanie modeli MLX ze szacowaniem pamięci **LLMFit** i pulami magazynowania na wielu wolumenach.
- **Rezydencja wielu modeli** — pula slotów LRU z przypiętymi modelami, ciągłe planowanie batchy i cache KV na dysku.
- **Lokalny RAG i fine-tuning LoRA** — wbudowane bazy wiedzy z rerankingiem oraz lokalne trenowanie adapterów LoRA, konwersja i kwantyzacja.
- **Telemetria Apple Silicon (FluidTop)** — ciśnienie pamięci unified w czasie rzeczywistym, historia TPS/TTFT, wykorzystanie CPU/GPU/ANE, pobór mocy SoC.
- **Bezpieczeństwo z założenia** — sekrety w Keychain, opcjonalna autoryzacja localhost, obowiązkowa autoryzacja przy ekspozycji w LAN, listy CORS, walidacja SSRF i automatyczna redakcja sekretów.

## Szybki start

```bash
mlxctl ls                # lista pobranych modeli
mlxctl run <model-id>    # interaktywna sesja czatu
mlxctl pull <hf-repo>    # pobierz model MLX z Hugging Face
mlxctl top               # monitor FluidTop na żywo
curl http://127.0.0.1:11434/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model": "mlx-community/Llama-3.2-3B-Instruct-4bit",
       "messages": [{"role": "user", "content": "Cześć z Apple Silicon!"}]}'
```

Każdy klient zgodny z OpenAI, Anthropic lub Ollama może wskazać na `http://127.0.0.1:11434` i po prostu zadziała.

## Dokumentacja w innych językach

- [English documentation](../under-the-hood/) — full technical documentation
