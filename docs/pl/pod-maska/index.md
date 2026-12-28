---
title: Pod maską
layout: home
nav_order: 40
has_children: true
permalink: /pl/pod-maska/
---

# Pod maską

Ta sekcja to szczegółowy przewodnik techniczny po tym, jak MLX Station naprawdę działa — nie lista funkcji, lecz mechanizmy za nimi: który proces co robi, jak żądanie wędruje od gniazda HTTP do GPU i z powrotem, gdzie na dysku leży stan i jak te elementy się komunikują.

1. [Przegląd architektury](architektura) — mapa modułów, model procesów i przepływ żądania od początku do końca
2. [Silniki inferencji](inferencja) — natywny silnik Swift, zarządzany silnik Python, batching, sloty i cache KV
3. [Serwer HTTP i translacja protokołów](serwer) — Hummingbird, stos middleware i adaptery OpenAI/Anthropic/Ollama
4. [Hub modeli i pobieranie](hub) — wyszukiwanie na Hugging Face, szacowanie pamięci LLMFit i pipeline pobierania
5. [Telemetria Apple Silicon](telemetria) — Mach, Metal i IOReport: jak FluidTop czyta Twój chip
6. [Tool calling i MCP](tools-mcp) — detekcja dialektów, dekodowanie gramatyką, naprawa JSON i klient MCP
7. [Bazy wiedzy i RAG](rag) — chunking, embeddingi, FTS5 i reciprocal rank fusion
8. [Model bezpieczeństwa](bezpieczenstwo) — Keychain, role uwierzytelniania, ochrona przed DNS rebinding, SSRF i redakcja sekretów
9. [Aplikacja, demon i CLI](aplikacja) — aplikacja SwiftUI, tryb headless, LaunchAgent i komunikacja z `mlxctl`

Każda strona wymienia konkretne typy i ścieżki plików w drzewie źródłowym, żeby można było przejść z dokumentacji prosto do kodu.

[Wróć na stronę główną](../../)
