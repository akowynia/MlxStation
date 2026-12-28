---
title: Bazy wiedzy i RAG
parent: Pod maską
nav_order: 7
---

# Bazy wiedzy i RAG

Lokalny RAG żyje w całości w `KnowledgeBaseService` (`Sources/MLXCore/Knowledge/KnowledgeBaseService.swift`, ~1200 linii) na własnej bazie SQLite (`~/.mlx-station/knowledge.sqlite`), celowo oddzielnej od bazy telemetrii. Zero serwera baz wektorowych, zero API embeddingów — wszystko lokalne i podglądalne.

## Schemat

```sql
kb_collections (id, name, description, created_at)
kb_documents  (id, collection_id, filename, source_kind, size_bytes, created_at)
kb_chunks     (id, document_id, collection_id, heading, content,
               embedding BLOB, embedding_dim, token_estimate, chunk_index)
kb_chunks_fts -- wirtualna tabela FTS5 nad treścią chunków
```

Embeddingi są zapisywane jako surowe bloby float32 little-endian — `VectorMath.encodeFloat32`/`decodeFloat32` — jeden BLOB na chunk, z wymiarem obok. Kilka tysięcy chunków po 768 wymiarów float32 to kilka MB; SQLite obsługuje to bez mrugnięcia.

## Ingestia

`ingestFile`/`ingestRawContent`:

1. **Ekstrakcja** (`DocumentTextExtractor`) — wykrywa typ po rozszerzeniu i wyciąga tekst (PDF, zwykły tekst, kod, Markdown…). Pliki są walidowane względem dozwolonych korzeni (`validateDocumentFileURL` — ochrona przed path traversal) przed odczytem.
2. **Chunking** (`DocumentChunker`) — świadomy struktury: nagłówki Markdown zaczynają nowe sekcje; granice bloków kodu są respektowane, żeby chunk nie rozdzielał kodu; długie sekcje są cięte z **nakładką znaków** (okno przesuwne), więc zdania na granicy przetrwają w co najmniej jednym chunku; każdy chunk niesie ścieżkę nagłówka do cytowania. Liczby tokenów są szacowane (heurystyka ≈4 znaki/token) i zapisywane.
3. **Embedding** — chunki idą przez `embedBatched` w batchach po 64. Serwis przyjmuje podłączanego providera embeddingów (`setEmbeddingProvider`, przeznaczonego dla `MLXSwiftEmbeddingEngine`); gdy provider nie jest podpięty (obecny stan aplikacji produkcyjnej — hook nie ma jeszcze wywołującego) albo zawiedzie w trakcie batcha, serwis spada na `VectorMath.localHashedEmbedding` — embedding **hashowany worek cech** o 256 wymiarach (hashowanie słów i bigramów z normalizacją L2), więc baza jest odpytywalna od razu po utworzeniu, bez pobierania jakichkolwiek modeli. Wymiar jest zapisywany obok, a query obsługuje kolekcje mieszanych generacji.
4. **Indeksowanie** — wiersze do `kb_chunks` i tabela FTS5 w jednej transakcji; dokumenty są adresowane treścią (SHA-256 pliku), co chroni przed podwójną ingestią.

W praktyce dzisiejsze wyszukiwanie napędzane jest głównie BM25 z fuzją hashowanych wektorów; podłączenie embeddingów semantycznych to jedna linijka w kodzie, od której zależy krok 3.

## Silnik embeddingów

`MLXSwiftEmbeddingEngine` (`Sources/MLXInference/Embeddings/EmbeddingEngine.swift`) trzyma model embeddingów **niezależnie** od slotu modelu czatu — nie musisz wyładowywać LLM-a, żeby osadzić dokument. Opakowuje MLXEmbedders: batche (do 256 tekstów) są tokenizowane, dopadowane EOS, maskowane attentionem, przepuszczane przez model i poolowane — poolerem modelu, jeśli skonfigurowany, inaczej średnią z maską i normalizacją L2. To ten sam silnik, który stoi za `/v1/embeddings` i `/v1/rerank`; hook providera bazy wiedzy nie jest jeszcze do niego podpięty w aplikacji.

## Zapytanie: hybryda FTS5 + wektory, sfuzjonowane

`query(collectionId:query:topK:)` biegnie w trzech etapach:

1. **BM25** — `MATCH` z FTS5 na zapytaniu po sanityzacji (znaki składni FTS5 są escapowane, żeby input użytkownika nie wywalił parsera), rankowane wynikiem `bm25()`, top `max(topK × 4, 20)` kandydatów.
2. **Podobieństwo wektorowe** — zapytanie jest osadzane raz; **każdy** BLOB chunka jest punktowany przez `VectorMath.dotProduct` (Accelerate `vDSP_dotpr` na surowych bajtach — zero alokacji na chunk). Jeśli część chunków jest wymiaru fallback (256), a zapytanie ma 768 wymiarów, liczony jest osobny hashowany embedding — kolekcje mieszanych generacji dalej działają.
3. **Reciprocal Rank Fusion** — `score = 1/(60 + rank_FTS) + 1/(60 + rank_vector)`, ze stałą k=60; remisy rozstrzyga surowy wynik wektorowy. RRF (zamiast miksu surowych wyników) powoduje, że nieograniczone wyniki BM25 i ograniczone kosinusy nigdy nie wymagają kalibracji względem siebie.

Każdy trafiony wynik zwraca treść, wygenerowany snippet (najlepsze okno wokół termów zapytania, 240 znaków), nagłówek, nazwę pliku i oba ślady rangu/wyniku.

## Gdzie się używa

- **Czat**: podepnij kolekcję do rozmowy, a pobrane chunki są wstrzykiwane jako kontekst (ślad inspektora pokazuje wstrzyknięcie).
- **`/api/kb/collections/:id/query`** i `mlxctl kb query` — bezpośrednie wyszukiwanie.
- **`/v1/rerank`** — ten sam silnik punktujący pary zapytanie–dokument dla klientów, którzy chcą rerankingu jako usługi.

Dalej: [Model bezpieczeństwa](bezpieczenstwo).
