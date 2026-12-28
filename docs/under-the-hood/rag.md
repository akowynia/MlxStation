---
title: Knowledge bases & RAG
parent: Under the hood
nav_order: 7
---

# Knowledge bases & RAG

Local RAG lives entirely in `KnowledgeBaseService` (`Sources/MLXCore/Knowledge/KnowledgeBaseService.swift`, ~1,200 lines) backed by its own SQLite database (`~/.mlx-station/knowledge.sqlite`), deliberately separate from the telemetry DB. No vector database server, no embeddings API — everything is local and inspectable.

## Schema

```sql
kb_collections (id, name, description, created_at)
kb_documents  (id, collection_id, filename, source_kind, size_bytes, created_at)
kb_chunks     (id, document_id, collection_id, heading, content,
               embedding BLOB, embedding_dim, token_estimate, chunk_index)
kb_chunks_fts -- FTS5 virtual table over chunk content
```

Embeddings are stored as raw little-endian float32 blobs — `VectorMath.encodeFloat32`/`decodeFloat32` — one BLOB per chunk, dimension recorded alongside. A few thousand chunks of 768-dim float32 is a few MB; SQLite handles this comfortably.

## Ingestion

`ingestFile`/`ingestRawContent`:

1. **Extract** (`DocumentTextExtractor`) — detects kind by extension and pulls text (PDF, plain text, code, Markdown, …). Files are validated to be inside allowed roots (`validateDocumentFileURL` — path-traversal guard) before reading.
2. **Chunk** (`DocumentChunker`) — structure-aware: Markdown headings start new sections; code-fence boundaries are respected so a chunk doesn't straddle a code block; long sections are split with **character overlap** (sliding window) so sentences spanning a boundary survive in at least one chunk; each chunk carries its heading path for citation. Token counts are estimated (≈4 chars/token heuristic) and stored.
3. **Embed** — chunks go through `embedBatched` in batches of 64. The service accepts a pluggable embedding provider (`setEmbeddingProvider`, intended to be `MLXSwiftEmbeddingEngine`); when no provider is wired (the current state of the production app — the hook has no caller yet), or the provider fails mid-batch, the service falls back to `VectorMath.localHashedEmbedding` — a 256-dimension **hashed bag-of-features** embedding (word + bigram hashing with L2 normalization) so a KB is queryable the moment it's created, with zero model downloads. Mixed dimensions are handled at query time (below). In practice, retrieval today is primarily BM25-driven with hashed-vector fusion; semantic embeddings are one wire-up away.
4. **Index** — content rows into `kb_chunks` and the FTS5 table in one transaction; documents are content-addressed (SHA-256 of file content) to avoid duplicate ingestion.

## The embedding engine

`MLXSwiftEmbeddingEngine` (`Sources/MLXInference/Embeddings/EmbeddingEngine.swift`) keeps an embedding model loaded **independently** of the chat model slot — you don't unload your LLM to embed a document. It wraps MLXEmbedders: batches (up to 256 texts) are tokenized, padded with EOS, attention-masked, run through the model, then pooled — using the model's pooler if configured, else masked mean-pooling with L2 normalization. This is the engine behind `/v1/embeddings` (and `/v1/rerank`); note that, as of this writing, the knowledge base's provider hook is not yet wired to it in the app, which is why collections currently build on hashed fallback vectors (see ingestion above).

## Query: hybrid FTS5 + vector, fused

`query(collectionId:query:topK:)` runs a three-stage retrieval:

1. **BM25** — FTS5 `MATCH` with a sanitized query (FTS5 syntax characters escaped so user input can't error the parser), ranked by `bm25()` score, top `max(topK × 4, 20)` candidates.
2. **Vector similarity** — the query is embedded once; **every** chunk's BLOB is scored via `VectorMath.dotProduct` (Accelerate `vDSP_dotpr` on the raw bytes — zero allocation per chunk). If some chunks are fallback-dimension (256) and the query is 768-dim, a separate hashed embedding is computed for those, so mixed-generation collections still work.
3. **Reciprocal Rank Fusion** — `score = 1/(60 + rank_FTS) + 1/(60 + rank_vector)` with the classic k=60 constant; ties broken by raw vector score. RRF (rather than raw score blending) means BM25's unbounded scores and cosine's bounded scores never need calibration against each other.

Each hit returns content, a generated snippet (best window around query terms, 240 chars), heading, filename, and both rank/score trails.

## Where it's used

- **Chat**: attach a collection to a conversation and retrieved chunks are injected as context (the inspector trace shows the injection).
- **`/api/kb/collections/:id/query`** and `mlxctl kb query` — direct retrieval.
- **`/v1/rerank`** — the same engine scores query–document pairs for clients that want reranking as a service.

Continue with [Security model](security).
