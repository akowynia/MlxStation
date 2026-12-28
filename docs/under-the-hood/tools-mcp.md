---
title: Tool calling & MCP
parent: Under the hood
nav_order: 6
---

# Tool calling & MCP

Small local models (1B–20B) are terrible at one thing in particular: emitting tool calls in *your* client's expected format, as valid JSON, first try. MLX Station's tool bridge is a pipeline dedicated to making that reliable. It lives in `Sources/MLXInference/Tools/` and runs for every chat request that carries tools.

## The pipeline

```
client request (OpenAI / Anthropic / Ollama tools)
   ▼
ToolDialectDetector      — sniff the model's chat template → dialect profile
   ▼
ToolSchemaOptimizer      — SLM budget: trim schemas to what a small model can follow
   ▼
ToolPromptCompiler       — native template vs prompt-bridge decision
   ▼
InferenceEngine          — (optional) grammar-constrained JSON decoding
   ▼
ToolCallStreamParser     — mid-stream dialect normalization + reasoning isolation
   ▼
JSONRepairEngine         — deterministic repair of malformed payloads
   ▼
canonical tool calls → your client's protocol format
```

`ToolBridgeCoordinator.prepare()` (`Sources/MLXServer/Controllers/Common/ToolBridgeCoordinator.swift`) runs the first three steps and hands every controller an identical `PreparedToolBridge` — one more reason the three protocol adapters stay thin.

## Dialect detection: read the chat template

`ToolDialectDetector` loads the model's `tokenizer_config.json` (or `chat_template.jinja`), with a 2 MB safety cap, and inspects the Jinja template:

- `<|channel|>` + `commentary` → **Harmony** (GPT-OSS)
- `<function=` / `<parameter=` → **Qwen3 XML**
- Hermes-style `tool_call` JSON blocks, Llama `<|python_tag|>`, Mistral `[TOOL_CALLS]`, Gemma native tool tags … each recognized by template markers
- no tool logic in the template → **prompt bridge** dialect (the model was never trained for tools)

If no template exists, identifier heuristics on the model ID decide. The output `ModelToolProfile` carries the dialect, whether the template *natively* supports tools, and a recommended SLM optimization mode.

## Compiling: native template or prompt bridge

`ToolPromptCompiler` decides how tools reach the model:

- **Native** (template supports tools): tool specs are passed through to the tokenizer's template (with a tool-choice directive injected where templates need a nudge).
- **Prompt bridge** (untrained models): tools are compiled into a compact textual contract appended to the conversation — name, description, and a *slimmed* argument schema. The model is asked to answer with tool calls in a simple canonical syntax, which the stream parser recognizes.

The slimming is `ToolSchemaOptimizer`'s job: small models derail when handed a 4 KB nested JSON schema, so the optimizer works under a token budget (`defaultMaxToolsBudget`), dropping descriptions, collapsing nested objects, and prioritizing the tool named by `tool_choice`. Trimming is observable — the inspector trace shows what the model actually saw.

## Constrained decoding: grammar on the logits

When the client asks for structured output (`response_format: json_schema`), the engine doesn't just *hope* for valid JSON:

- **Native Swift engine**: `StructuredJSONLogitProcessor` (`Sources/MLXInference/Tools/StructuredJSONLogitProcessor.swift`) is a finite-state machine compiled from the JSON Schema. At every decode step it **masks logits** to only the tokens that keep the output valid — the model literally cannot emit malformed JSON for supported schemas. It's composed with the normal sampler via `CompositeLogitProcessor`. Supported schema keywords are enumerated by `JSONSchemaSupportChecker` (type/properties/required/items/enum/…; anything fancy like `$ref`, `anyOf`, `pattern`, bounds is out).
- **Python engine**: if `outlines-core` or `xgrammar` is installed, real grammar engines constrain generation; otherwise `JSONConstraintLogitsProcessor` in `runner.py` (a deterministic prefix validator) is the safety net.
- **Routing**: `AdaptiveInferenceEngine.shouldPreferPythonForStructuredDecoding` sends `strict_grammar` requests with unsupported-in-Swift schemas to Python. `repair_only` mode disables masking and relies on post-hoc repair.

Vocabulary plumbing detail: the Swift FSM normalizes tokenizer pieces (`▁`/`Ġ` markers → spaces) when building the token table so masks align with what the tokenizer actually emits.

## Mid-stream parsing and repair

`ToolCallStreamParser` (`Sources/MLXInference/Tools/ToolCallStreamParser.swift`, ~900 lines) is a state machine over the *live token stream*, safe at token boundaries (a tag split across two tokens is still recognized). It detects eight call formats:

Hermes/Qwen XML, standalone `<function=…>` XML, Llama `<|python_tag|>`, Mistral `[TOOL_CALLS]`, Gemma native, Harmony channels, markdown ```json fences, and raw JSON objects at message boundaries.

It simultaneously isolates **reasoning** (thinking tags, Harmony analysis channels) into separate stream events, applies a 256 KB tool-buffer DoS guard, and records every detection for the inspector trace (`detectedTagKinds`).

When a detected call payload is malformed — the classic 3B-model failure — `JSONRepairEngine` applies deterministic, non-backtracking repairs: strip markdown fences, trim leading prose before the first `{`, balance braces and quotes, quote bare keys, close dangling structures, coerce single-quoted strings, fix trailing commas. Every applied rule is logged into a `ToolBridgeRepairTrace`, and `was_repaired` propagates to the tool-call audit table (`tool_call_audit` stores **redacted** arguments only).

The net effect: a client sends OpenAI-format tools; a Gemma model answers with markdown-fenced, single-quoted, brace-dangling JSON; the client still receives a clean OpenAI `tool_calls` array — and you can see exactly which repairs made it happen.

## MCP client

`MCPClientManager` (`Sources/MLXInference/MCP/MCPClientManager.swift`, an actor) makes external tool servers available as canonical tools:

- **Transports**: stdio (spawns the configured command via `Process`, newline-delimited JSON-RPC over stdin/stdout, with redacted stderr capture) and HTTP/SSE JSON-RPC.
- **Hardening**: the command path is validated/resolved (`resolveExecutableURL`); config errors are surfaced as typed `MCPClientError`s.
- **Namespacing**: every tool from a server becomes `serverName__toolName`, sanitized; name collisions across servers are impossible by construction.
- **Discovery**: after `connect`, the `tools/list` response is parsed into `MCPToolDescriptor`s and exposed to the model as canonical tool definitions — the model doesn't know or care that a tool is external.
- **Human-in-the-loop**: in the chat UI, a model-issued MCP tool call pauses generation and shows an approval sheet with the exact arguments; approval executes `tools/call` and feeds the result back into the conversation. This is deliberate: local execution of external tools should require a human, by default.
- **Persistence**: server configs are stored as JSON and reconnected on launch.

Continue with [Knowledge bases & RAG](rag).
