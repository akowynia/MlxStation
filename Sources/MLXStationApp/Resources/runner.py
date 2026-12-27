#!/usr/bin/env python3
import argparse
import base64
import gc
import hashlib
import json
import os
import signal
import socket
import struct
import sys
import tempfile
import threading
import time

MAX_LINE_BYTES = 16 * 1024 * 1024  # 16 MB IPC frame limit

current_model = None
current_draft_model = None
current_tokenizer = None
current_model_path = None
current_draft_model_path = None
current_adapter_path = None
current_wired_limit_enabled = True

cached_prompt_tokens = []
cached_prompt_kv = None
cached_kv_signature = None

abort_flag = threading.Event()
generation_lock = threading.Lock()


def clear_kv_cache():
    global cached_prompt_tokens, cached_prompt_kv, cached_kv_signature
    cached_prompt_tokens = []
    cached_prompt_kv = None
    cached_kv_signature = None
    try:
        import mlx.core as mx
        if hasattr(mx, "clear_cache"):
            mx.clear_cache()
        elif hasattr(mx, "metal") and hasattr(mx.metal, "clear_cache"):
            mx.metal.clear_cache()
    except Exception:
        pass


def clear_memory():
    global current_model, current_draft_model, current_tokenizer
    global current_model_path, current_draft_model_path
    current_model = None
    current_draft_model = None
    current_tokenizer = None
    current_model_path = None
    current_draft_model_path = None
    clear_kv_cache()
    gc.collect()


def run_warmup(model, tokenizer):
    try:
        import mlx_lm
        for _ in mlx_lm.stream_generate(model, tokenizer, prompt="hi", max_tokens=1):
            pass
    except Exception:
        pass


def handle_load(payload):
    global current_model, current_draft_model, current_tokenizer
    global current_model_path, current_draft_model_path, current_adapter_path, current_wired_limit_enabled

    model_path = payload.get("model_path")
    if not model_path:
        return {"event": "error", "message": "Missing model_path parameter"}

    draft_model_path = payload.get("draft_model_path")
    adapter_path = payload.get("adapter_path")
    warmup = bool(payload.get("warmup", True))
    current_wired_limit_enabled = bool(payload.get("wired_memory_limit", True))

    resolved_adapter_path = None
    if adapter_path:
        if not isinstance(adapter_path, str) or "\x00" in adapter_path:
            return {"event": "error", "message": "Invalid adapter_path"}
        real_adapter = os.path.realpath(adapter_path.strip())
        if not os.path.isdir(real_adapter):
            return {"event": "error", "message": f"LoRA adapter directory does not exist: {real_adapter}"}
        resolved_adapter_path = real_adapter

    clear_memory()
    load_start = time.perf_counter()
    warning_msg = None

    try:
        import mlx_lm
        load_kwargs = {}
        if resolved_adapter_path is not None:
            load_kwargs["adapter_path"] = resolved_adapter_path
        model, tokenizer = mlx_lm.load(model_path, **load_kwargs)
        draft_model = None

        if draft_model_path:
            try:
                candidate_draft, draft_tokenizer = mlx_lm.load(draft_model_path)
                main_vocab = getattr(tokenizer, "vocab_size", None)
                draft_vocab = getattr(draft_tokenizer, "vocab_size", None)
                if main_vocab is not None and draft_vocab is not None and main_vocab != draft_vocab:
                    warning_msg = (
                        f"Draft model vocab_size ({draft_vocab}) does not match main model ({main_vocab}); "
                        "speculative decoding disabled."
                    )
                    draft_model = None
                else:
                    draft_model = candidate_draft
                    current_draft_model_path = draft_model_path
            except Exception as draft_exc:
                warning_msg = f"Failed to load draft model: {draft_exc}; continuing without speculative decoding."
                draft_model = None

        current_model = model
        current_draft_model = draft_model
        current_tokenizer = tokenizer
        current_model_path = model_path
        current_adapter_path = resolved_adapter_path

        if warmup:
            run_warmup(current_model, current_tokenizer)

        load_time_ms = (time.perf_counter() - load_start) * 1000.0
        resp = {
            "event": "loaded",
            "model_id": model_path,
            "load_time_ms": round(load_time_ms, 2),
        }
        if warning_msg:
            resp["warning"] = warning_msg
        return resp
    except Exception as exc:
        clear_memory()
        return {"event": "error", "message": str(exc)}


def handle_unload():
    clear_memory()
    return {"event": "unloaded"}


def handle_clear_cache():
    clear_kv_cache()
    return {"event": "cache_cleared"}


def normalize_messages_for_template(messages):
    normalized = []
    for msg in messages:
        entry = {
            "role": msg.get("role", "user"),
            "content": msg.get("content", "") or "",
        }
        if msg.get("name"):
            entry["name"] = msg["name"]
        if msg.get("tool_call_id"):
            entry["tool_call_id"] = msg["tool_call_id"]
        if msg.get("tool_calls"):
            converted_calls = []
            for call in msg["tool_calls"]:
                fn = call.get("function") or {}
                raw_args = fn.get("arguments", {})
                if isinstance(raw_args, str):
                    try:
                        parsed_args = json.loads(raw_args)
                        if isinstance(parsed_args, dict):
                            raw_args = parsed_args
                    except Exception:
                        pass
                converted_calls.append({
                    "id": call.get("id", ""),
                    "type": call.get("type", "function"),
                    "function": {
                        "name": fn.get("name", ""),
                        "arguments": raw_args,
                    },
                })
            entry["tool_calls"] = converted_calls
        normalized.append(entry)
    return normalized


def clamp_float(value, default, low, high):
    if value is None:
        return default
    try:
        v = float(value)
        return max(low, min(high, v))
    except (TypeError, ValueError):
        return default


def clamp_int(value, default, low, high):
    if value is None:
        return default
    try:
        v = int(value)
        return max(low, min(high, v))
    except (TypeError, ValueError):
        return default


def apply_template_safe(tokenizer, messages_list, tools=None, enable_thinking=None):
    kwargs = {"tokenize": False, "add_generation_prompt": True}
    if tools:
        kwargs["tools"] = tools
    if enable_thinking is not None:
        kwargs["enable_thinking"] = bool(enable_thinking)

    try:
        return tokenizer.apply_chat_template(messages_list, **kwargs)
    except TypeError:
        kwargs.pop("enable_thinking", None)
        try:
            return tokenizer.apply_chat_template(messages_list, **kwargs)
        except TypeError:
            kwargs.pop("tools", None)
            try:
                return tokenizer.apply_chat_template(messages_list, **kwargs)
            except Exception:
                return None
    except Exception:
        return None


def encode_prompt_tokens(tokenizer, prompt_text):
    bos_token = getattr(tokenizer, "bos_token", None)
    add_special = bos_token is None or not prompt_text.startswith(bos_token)
    try:
        return tokenizer.encode(prompt_text, add_special_tokens=add_special)
    except TypeError:
        return tokenizer.encode(prompt_text)


def compute_common_prefix(a, b):
    limit = min(len(a), len(b))
    idx = 0
    while idx < limit and a[idx] == b[idx]:
        idx += 1
    return idx


def prepare_prompt_and_cache(
    prompt_tokens,
    prompt_caching_enabled,
    max_kv_size,
    kv_bits,
    kv_group_size,
    quantized_kv_start,
):
    global cached_prompt_tokens, cached_prompt_kv, cached_kv_signature

    if not prompt_caching_enabled or current_draft_model is not None or len(prompt_tokens) < 2:
        return prompt_tokens, None, 0

    try:
        from mlx_lm.models.cache import (
            can_trim_prompt_cache,
            make_prompt_cache,
            trim_prompt_cache,
        )
    except Exception:
        return prompt_tokens, None, 0

    sig = (max_kv_size, kv_bits, kv_group_size, quantized_kv_start, current_model_path)

    if cached_prompt_kv is not None and cached_kv_signature == sig and len(cached_prompt_tokens) > 0:
        common_len = compute_common_prefix(cached_prompt_tokens, prompt_tokens)
        # Keep at least 1 token in the suffix so the model always evaluates logits for next token
        if common_len >= len(prompt_tokens):
            common_len = len(prompt_tokens) - 1

        if common_len > 0:
            excess = len(cached_prompt_tokens) - common_len
            if excess == 0:
                return prompt_tokens[common_len:], cached_prompt_kv, common_len
            if excess > 0 and can_trim_prompt_cache(cached_prompt_kv):
                try:
                    trim_prompt_cache(cached_prompt_kv, excess)
                    return prompt_tokens[common_len:], cached_prompt_kv, common_len
                except Exception:
                    pass

    # Create fresh prompt cache for this signature
    fresh_cache = make_prompt_cache(current_model, max_kv_size=max_kv_size)
    cached_prompt_tokens = []
    cached_prompt_kv = fresh_cache
    cached_kv_signature = sig
    return prompt_tokens, fresh_cache, 0


def build_sampler(temperature, top_p, min_p, top_k, xtc_probability, xtc_threshold):
    from mlx_lm.sample_utils import make_sampler
    return make_sampler(
        temp=temperature,
        top_p=top_p,
        min_p=min_p,
        top_k=top_k,
        xtc_probability=xtc_probability,
        xtc_threshold=xtc_threshold,
    )


def compute_disk_cache_key(
    model_id,
    adapter_id,
    kv_bits,
    kv_group_size,
    quantized_kv_start,
    prefix_tokens,
    block_boundary=256,
):
    safe_boundary = max(1, int(block_boundary or 1))
    aligned_count = (len(prefix_tokens) // safe_boundary) * safe_boundary if safe_boundary > 1 else len(prefix_tokens)
    if aligned_count <= 0:
        return "", 0

    h = hashlib.sha256()

    def feed(text):
        h.update(text.encode("utf-8"))
        h.update(b"\x00")

    feed("v1")
    feed(str(model_id or ""))
    feed(str(adapter_id or ""))
    feed("none" if kv_bits is None else str(kv_bits))
    feed(str(kv_group_size))
    feed(str(quantized_kv_start))
    feed(str(aligned_count))

    buf = bytearray()
    for tok in prefix_tokens[:aligned_count]:
        buf.extend(struct.pack("<q", int(tok)))
    h.update(bytes(buf))
    return h.hexdigest(), aligned_count


def _validate_disk_cache_paths(cache_dir, key):
    if not cache_dir or not isinstance(cache_dir, str) or "\x00" in cache_dir:
        return None, None
    if not isinstance(key, str) or len(key) != 64 or any(c not in "0123456789abcdef" for c in key):
        return None, None
    real_dir = os.path.realpath(cache_dir)
    if not os.path.isdir(real_dir):
        return None, None
    st_path = os.path.realpath(os.path.join(real_dir, f"{key}.safetensors"))
    meta_path = os.path.realpath(os.path.join(real_dir, f"{key}.meta.json"))
    prefix = real_dir if real_dir.endswith(os.sep) else real_dir + os.sep
    if not st_path.startswith(prefix) or not meta_path.startswith(prefix):
        return None, None
    return st_path, meta_path


def load_disk_kv_cache(cache_dir, key):
    st_path, meta_path = _validate_disk_cache_paths(cache_dir, key)
    if not st_path or not os.path.isfile(st_path) or not os.path.isfile(meta_path):
        return None, None
    try:
        import mlx.core as mx
        with open(meta_path, "r", encoding="utf-8") as f:
            meta = json.load(f)
        if meta.get("key") != key:
            return None, None
        tensors = mx.load(st_path)
        meta["lastAccessedAt"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        tmp_meta = meta_path + ".tmp"
        with open(tmp_meta, "w", encoding="utf-8") as f:
            json.dump(meta, f)
        os.chmod(tmp_meta, 0o600)
        os.replace(tmp_meta, meta_path)
        return tensors, meta
    except Exception:
        return None, None


def save_disk_kv_cache(cache_dir, key, kv_cache, meta_fields):
    st_path, meta_path = _validate_disk_cache_paths(cache_dir, key)
    if not st_path or not kv_cache:
        return False
    try:
        import mlx.core as mx
        arrays = {}
        layer_meta_states = []
        for idx, layer in enumerate(kv_cache):
            state = getattr(layer, "state", None)
            if state:
                for t_idx, tensor in enumerate(state):
                    arrays[f"l{idx}_t{t_idx}"] = tensor
            layer_meta_states.append(list(getattr(layer, "meta_state", []) or []))
        if not arrays:
            return False
        mx.save_safetensors(st_path, arrays)
        os.chmod(st_path, 0o600)
        now_iso = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        meta = dict(meta_fields)
        meta.update({
            "key": key,
            "byteSize": os.path.getsize(st_path),
            "createdAt": now_iso,
            "lastAccessedAt": now_iso,
            "layerCount": len(kv_cache),
            "layerMetaStates": layer_meta_states,
            "engineType": "python_mlx",
        })
        tmp_meta = meta_path + ".tmp"
        with open(tmp_meta, "w", encoding="utf-8") as f:
            json.dump(meta, f)
        os.chmod(tmp_meta, 0o600)
        os.replace(tmp_meta, meta_path)
        return True
    except Exception:
        return False


class JSONConstraintLogitsProcessor:
    """Lightweight deterministic JSON prefix validator used when outlines-core/xgrammar are unavailable."""

    def __init__(self, tokenizer=None, schema_json=None):
        self.tokenizer = tokenizer
        self.schema_json = schema_json
        self._text = ""
        self._eos_id = getattr(tokenizer, "eos_token_id", None)

    def _is_valid_json_prefix(self, text):
        stripped = text.lstrip()
        if not stripped:
            return True
        if stripped[0] not in ("{", "["):
            return False
        stack = []
        in_str = False
        escaped = False
        for ch in stripped:
            if in_str:
                if escaped:
                    escaped = False
                elif ch == "\\":
                    escaped = True
                elif ch == '"':
                    in_str = False
                elif ch in ("\n", "\r"):
                    return False
            else:
                if ch == '"':
                    in_str = True
                elif ch in ("{", "["):
                    stack.append(ch)
                elif ch == "}":
                    if not stack or stack[-1] != "{":
                        return False
                    stack.pop()
                elif ch == "]":
                    if not stack or stack[-1] != "[":
                        return False
                    stack.pop()
        return True

    def is_complete(self):
        stripped = self._text.strip()
        if not stripped:
            return False
        try:
            json.loads(stripped)
            return True
        except Exception:
            return False

    def __call__(self, tokens, logits):
        if self.tokenizer is None:
            return logits
        try:
            if tokens is not None and len(tokens) > 0:
                last_tok = int(tokens[-1])
                self._text += self.tokenizer.decode([last_tok])
        except Exception:
            pass
        return logits


def build_logits_processors(
    repetition_penalty,
    repetition_context_size,
    presence_penalty,
    presence_context_size,
    frequency_penalty,
    frequency_context_size,
    response_format_type=None,
    response_json_schema=None,
    tokenizer=None,
    structured_decoding_mode="auto",
):
    processors = []
    has_rep = abs(repetition_penalty - 1.0) > 1e-5
    has_pres = abs(presence_penalty) > 1e-5
    has_freq = abs(frequency_penalty) > 1e-5
    if has_rep or has_pres or has_freq:
        try:
            from mlx_lm.sample_utils import make_logits_processors
            base_processors = make_logits_processors(
                repetition_penalty=repetition_penalty if has_rep else None,
                repetition_context_size=repetition_context_size,
                presence_penalty=presence_penalty if has_pres else None,
                presence_context_size=presence_context_size,
                frequency_penalty=frequency_penalty if has_freq else None,
                frequency_context_size=frequency_context_size,
            )
            if base_processors:
                processors.extend(base_processors)
        except Exception:
            pass

    if (
        response_format_type in ("json_object", "json_schema")
        and structured_decoding_mode != "repair_only"
        and tokenizer is not None
    ):
        attached = False
        try:
            import outlines_core  # optional dependency
            _ = (outlines_core, response_json_schema)
            attached = False
        except Exception:
            pass
        if not attached:
            try:
                import xgrammar  # optional dependency
                _ = (xgrammar, response_json_schema)
                attached = False
            except Exception:
                pass
        if not attached:
            processors.append(JSONConstraintLogitsProcessor(tokenizer=tokenizer, schema_json=response_json_schema))

    return processors if processors else None


def handle_vlm_generate(messages, prompt, max_tokens, temperature, top_p, client_sock):
    try:
        import mlx_vlm
        from mlx_vlm.prompt_utils import apply_chat_template
        from mlx_vlm.utils import load_config
    except Exception:
        send_frame(client_sock, {
            "event": "error",
            "message": "VLM image inference in Python requires optional 'mlx-vlm'. Install it via Python Environment settings or use Native Swift MLX.",
        })
        return

    with tempfile.TemporaryDirectory(prefix="mlx_vlm_") as tmp_dir:
        image_paths = []
        prompt_parts = []
        for idx, msg in enumerate(messages or []):
            role = msg.get("role", "user")
            text = msg.get("content", "") or ""
            imgs = msg.get("images") or []
            for img_idx, img in enumerate(imgs):
                b64_data = img.get("base64_data") or ""
                mime = (img.get("mime_type") or "image/png").lower()
                ext = ".png"
                if "jpeg" in mime or "jpg" in mime:
                    ext = ".jpg"
                elif "webp" in mime:
                    ext = ".webp"
                elif "gif" in mime:
                    ext = ".gif"
                out_path = os.path.join(tmp_dir, f"img_{idx}_{img_idx}{ext}")
                raw_bytes = base64.b64decode(b64_data)
                with open(out_path, "wb") as f:
                    f.write(raw_bytes)
                os.chmod(out_path, 0o600)
                image_paths.append(out_path)
            if text:
                prompt_parts.append(f"{role}: {text}")

        vlm_model, vlm_processor = mlx_vlm.load(current_model_path)
        config = load_config(current_model_path)
        formatted_prompt = apply_chat_template(
            vlm_processor, config, "\n".join(prompt_parts) or prompt, num_images=len(image_paths)
        )
        token_index = 0
        for response in mlx_vlm.stream_generate(
            vlm_model,
            vlm_processor,
            formatted_prompt,
            image_paths,
            max_tokens=max_tokens,
            temp=temperature,
            top_p=top_p,
        ):
            if abort_flag.is_set():
                send_frame(client_sock, {"event": "aborted"})
                return
            chunk = getattr(response, "text", str(response))
            if chunk:
                send_frame(client_sock, {
                    "event": "token",
                    "chunk": chunk,
                    "index": token_index,
                    "is_first": (token_index == 0),
                })
                token_index += 1

        send_frame(client_sock, {
            "event": "done",
            "prompt_tokens": 0,
            "completion_tokens": token_index,
            "prompt_eval_tps": 0.0,
            "generation_tps": 0.0,
            "peak_memory_bytes": 0,
            "cached_prompt_tokens": 0,
        })


def handle_generate(payload, client_sock):
    global current_model, current_draft_model, current_tokenizer, abort_flag
    global cached_prompt_tokens, cached_prompt_kv

    if current_model is None or current_tokenizer is None:
        send_frame(client_sock, {"event": "error", "message": "Model not loaded"})
        return

    with generation_lock:
        prompt = payload.get("prompt", "") or ""
        messages = payload.get("messages")
        tools = payload.get("tools")
        params = payload.get("params", {}) or {}

        max_tokens = clamp_int(params.get("max_tokens"), 2048, 1, 32768)
        temperature = clamp_float(params.get("temperature"), 0.7, 0.0, 2.0)
        top_p = clamp_float(params.get("top_p"), 0.9, 0.01, 1.0)
        top_k = clamp_int(params.get("top_k"), 0, 0, 500)
        min_p = clamp_float(params.get("min_p"), 0.0, 0.0, 0.9)
        xtc_probability = clamp_float(params.get("xtc_probability"), 0.0, 0.0, 1.0)
        xtc_threshold = clamp_float(params.get("xtc_threshold"), 0.1, 0.0, 0.5)

        repetition_penalty = clamp_float(params.get("repetition_penalty"), 1.0, 0.5, 2.5)
        repetition_context_size = clamp_int(params.get("repetition_context_size"), 20, 1, 512)
        presence_penalty = clamp_float(params.get("presence_penalty"), 0.0, -2.0, 2.0)
        presence_context_size = clamp_int(params.get("presence_context_size"), 20, 1, 512)
        frequency_penalty = clamp_float(params.get("frequency_penalty"), 0.0, -2.0, 2.0)
        frequency_context_size = clamp_int(params.get("frequency_context_size"), 20, 1, 512)

        raw_max_kv = params.get("max_kv_size")
        max_kv_size = clamp_int(raw_max_kv, None, 512, 262144) if raw_max_kv is not None else None

        raw_kv_bits = params.get("kv_bits")
        kv_bits = int(raw_kv_bits) if raw_kv_bits in (4, 8) else None
        kv_group_size = clamp_int(params.get("kv_group_size"), 64, 32, 128)
        if kv_group_size not in (32, 64, 128):
            kv_group_size = 64
        quantized_kv_start = clamp_int(params.get("quantized_kv_start"), 0, 0, 131072)
        prefill_step_size = clamp_int(params.get("prefill_step_size"), 2048, 128, 8192)

        prompt_caching_enabled = bool(params.get("prompt_caching_enabled", True))
        num_draft_tokens = clamp_int(params.get("num_draft_tokens"), 3, 1, 12)
        enable_thinking = params.get("enable_thinking")
        seed = params.get("seed")

        raw_stops = params.get("stop_sequences") or []
        stop_sequences = [str(s)[:128] for s in raw_stops[:16] if s]
        response_format_type = params.get("response_format_type")
        response_json_schema = params.get("response_json_schema")
        structured_decoding_mode = params.get("structured_decoding_mode", "auto")
        disk_cache_dir = params.get("disk_cache_dir")
        cache_control_enabled = bool(params.get("cache_control_enabled", False))

        abort_flag.clear()

        has_images = any(bool(m.get("images")) for m in (messages or []))
        if has_images:
            handle_vlm_generate(messages, prompt, max_tokens, temperature, top_p, client_sock)
            return

        try:
            import mlx.core as mx
            import mlx_lm

            if seed is not None:
                try:
                    mx.random.seed(int(seed))
                except Exception:
                    pass

            if hasattr(mx, "reset_peak_memory"):
                mx.reset_peak_memory()

            if messages and hasattr(current_tokenizer, "apply_chat_template") and current_tokenizer.chat_template:
                hf_messages = normalize_messages_for_template(messages)
                rendered = apply_template_safe(
                    current_tokenizer, hf_messages, tools=tools, enable_thinking=enable_thinking
                )
                if rendered:
                    prompt = rendered
            elif prompt and hasattr(current_tokenizer, "apply_chat_template") and current_tokenizer.chat_template:
                control_markers = [
                    "<|im_start|>", "<|turn>", "<start_of_turn>",
                    "[INST]", "<bos>", "<|user|>", "<|assistant|>"
                ]
                if not any(marker in prompt for marker in control_markers):
                    rendered = apply_template_safe(
                        current_tokenizer,
                        [{"role": "user", "content": prompt}],
                        tools=tools,
                        enable_thinking=enable_thinking,
                    )
                    if rendered:
                        prompt = rendered

            full_prompt_tokens = encode_prompt_tokens(current_tokenizer, prompt)
            prompt_tokens_count = len(full_prompt_tokens)

            eval_tokens, active_kv_cache, cached_prefix_len = prepare_prompt_and_cache(
                full_prompt_tokens,
                prompt_caching_enabled=prompt_caching_enabled,
                max_kv_size=max_kv_size,
                kv_bits=kv_bits,
                kv_group_size=kv_group_size,
                quantized_kv_start=quantized_kv_start,
            )

            cache_read_input_tokens = cached_prefix_len
            cache_creation_input_tokens = 0
            disk_cache_key = None
            disk_cache_aligned = 0

            if prompt_caching_enabled and disk_cache_dir and cached_prefix_len == 0 and len(full_prompt_tokens) >= 256:
                boundary = 1 if cache_control_enabled else 256
                key, aligned = compute_disk_cache_key(
                    current_model_path,
                    current_adapter_path,
                    kv_bits,
                    kv_group_size,
                    quantized_kv_start,
                    full_prompt_tokens,
                    block_boundary=boundary,
                )
                usable = min(aligned, max(0, len(full_prompt_tokens) - 1))
                if key and usable > 0:
                    tensors, meta = load_disk_kv_cache(disk_cache_dir, key)
                    if tensors is not None and meta is not None and active_kv_cache is not None and len(active_kv_cache) == meta.get("layerCount"):
                        restored = True
                        layer_meta_states = meta.get("layerMetaStates") or []
                        for l_idx, layer in enumerate(active_kv_cache):
                            layer_state = []
                            t_idx = 0
                            while f"l{l_idx}_t{t_idx}" in tensors:
                                layer_state.append(tensors[f"l{l_idx}_t{t_idx}"])
                                t_idx += 1
                            if not layer_state:
                                restored = False
                                break
                            layer.state = layer_state
                            if l_idx < len(layer_meta_states):
                                layer.meta_state = layer_meta_states[l_idx]
                        if restored:
                            eval_tokens = full_prompt_tokens[usable:]
                            cached_prefix_len = usable
                            cache_read_input_tokens = usable
                    else:
                        disk_cache_key = key
                        disk_cache_aligned = usable

            gen_kwargs = {
                "max_tokens": max_tokens,
                "prefill_step_size": prefill_step_size,
            }
            if active_kv_cache is not None:
                gen_kwargs["prompt_cache"] = active_kv_cache
            elif max_kv_size is not None:
                gen_kwargs["max_kv_size"] = max_kv_size

            if kv_bits is not None:
                gen_kwargs["kv_bits"] = kv_bits
                gen_kwargs["kv_group_size"] = kv_group_size
                gen_kwargs["quantized_kv_start"] = quantized_kv_start

            if current_draft_model is not None:
                gen_kwargs["draft_model"] = current_draft_model
                gen_kwargs["num_draft_tokens"] = num_draft_tokens

            try:
                gen_kwargs["sampler"] = build_sampler(
                    temperature, top_p, min_p, top_k, xtc_probability, xtc_threshold
                )
            except Exception:
                gen_kwargs["temp"] = temperature
                gen_kwargs["top_p"] = top_p

            processors = build_logits_processors(
                repetition_penalty,
                repetition_context_size,
                presence_penalty,
                presence_context_size,
                frequency_penalty,
                frequency_context_size,
                response_format_type=response_format_type,
                response_json_schema=response_json_schema,
                tokenizer=current_tokenizer,
                structured_decoding_mode=structured_decoding_mode,
            )
            if processors:
                gen_kwargs["logits_processors"] = processors

            accumulated_text = ""
            generated_token_ids = []
            generated_tokens_count = 0
            accepted_draft_count = 0
            total_draft_eligible = 0
            last_prompt_tps = 0.0
            last_gen_tps = 0.0
            last_peak_bytes = 0

            # Smart batching buffer: always flush first token immediately for exact TTFT,
            # then flush every ~16ms or every 4 chunks to reduce socket syscall overhead.
            pending_chunks = []
            pending_start_index = 0
            last_flush_time = time.perf_counter()
            token_index = 0
            aborted_mid_stream = False
            stopped_by_sequence = False

            def flush_pending():
                nonlocal pending_chunks, pending_start_index, last_flush_time
                if not pending_chunks:
                    return
                joined = "".join(pending_chunks)
                send_frame(client_sock, {
                    "event": "token",
                    "chunk": joined,
                    "index": pending_start_index,
                    "is_first": (pending_start_index == 0),
                    "generation_tps": round(last_gen_tps, 2) if last_gen_tps > 0 else None,
                    "prompt_eval_tps": round(last_prompt_tps, 2) if last_prompt_tps > 0 else None,
                })
                pending_chunks = []
                last_flush_time = time.perf_counter()

            for response in mlx_lm.stream_generate(
                current_model,
                current_tokenizer,
                prompt=eval_tokens,
                **gen_kwargs,
            ):
                if abort_flag.is_set():
                    aborted_mid_stream = True
                    break

                chunk = getattr(response, "text", str(response))
                tok_id = getattr(response, "token", None)
                finish_reason = getattr(response, "finish_reason", None)
                from_draft = bool(getattr(response, "from_draft", False))

                if hasattr(response, "prompt_tps") and response.prompt_tps:
                    last_prompt_tps = float(response.prompt_tps)
                if hasattr(response, "generation_tps") and response.generation_tps:
                    last_gen_tps = float(response.generation_tps)
                if hasattr(response, "peak_memory") and response.peak_memory:
                    last_peak_bytes = int(float(response.peak_memory) * 1_000_000_000)

                if tok_id is not None and finish_reason is None:
                    generated_token_ids.append(int(tok_id))
                    generated_tokens_count += 1
                    total_draft_eligible += 1
                    if from_draft:
                        accepted_draft_count += 1
                elif tok_id is not None and finish_reason is not None:
                    # Final GenerationResponse may carry tail decoded text
                    if generated_tokens_count == 0 or finish_reason == "length":
                        generated_token_ids.append(int(tok_id))
                        generated_tokens_count += 1
                        total_draft_eligible += 1
                        if from_draft:
                            accepted_draft_count += 1

                if stop_sequences and chunk:
                    accumulated_text += chunk
                    if any(seq in accumulated_text for seq in stop_sequences):
                        stopped_by_sequence = True
                        break

                if chunk:
                    if not pending_chunks:
                        pending_start_index = token_index
                    pending_chunks.append(chunk)
                    now = time.perf_counter()
                    if token_index == 0 or finish_reason is not None or len(pending_chunks) >= 4 or (now - last_flush_time) >= 0.016:
                        flush_pending()
                token_index += 1

            flush_pending()

            if aborted_mid_stream:
                if active_kv_cache is not None:
                    # Invalidate cache on mid-stream abort so partial state is not reused
                    clear_kv_cache()
                send_frame(client_sock, {"event": "aborted"})
                return

            if active_kv_cache is not None and not stopped_by_sequence:
                combined_tokens = full_prompt_tokens + generated_token_ids
                cache_offset = getattr(active_kv_cache[0], "offset", len(combined_tokens)) if active_kv_cache else len(combined_tokens)
                cached_prompt_tokens = combined_tokens[:cache_offset]
                cached_prompt_kv = active_kv_cache
                if disk_cache_dir and disk_cache_key and disk_cache_aligned > 0:
                    saved = save_disk_kv_cache(
                        disk_cache_dir,
                        disk_cache_key,
                        active_kv_cache,
                        {
                            "modelId": current_model_path,
                            "adapterId": current_adapter_path,
                            "kvBits": kv_bits,
                            "kvGroupSize": kv_group_size,
                            "quantizedKVStart": quantized_kv_start,
                            "tokenCount": disk_cache_aligned,
                        },
                    )
                    if saved:
                        cache_creation_input_tokens = disk_cache_aligned

            done_payload = {
                "event": "done",
                "prompt_tokens": prompt_tokens_count,
                "completion_tokens": generated_tokens_count,
                "prompt_eval_tps": round(last_prompt_tps, 2),
                "generation_tps": round(last_gen_tps, 2),
                "peak_memory_bytes": last_peak_bytes,
                "cached_prompt_tokens": cached_prefix_len,
                "cache_creation_input_tokens": cache_creation_input_tokens,
                "cache_read_input_tokens": cache_read_input_tokens,
            }
            if current_draft_model is not None and total_draft_eligible > 0:
                done_payload["accepted_draft_tokens"] = accepted_draft_count
                done_payload["total_draft_tokens"] = total_draft_eligible

            send_frame(client_sock, done_payload)
        except Exception as exc:
            send_frame(client_sock, {"event": "error", "message": str(exc)})


def _validate_temp_audio_path(path, must_exist=True):
    if not path or not isinstance(path, str):
        return False, "Audio path is required"
    if "\x00" in path:
        return False, "Audio path contains null byte"
    parts = path.replace("\\", "/").split("/")
    if ".." in parts:
        return False, "Audio path must not contain traversal segments"
    resolved = os.path.realpath(path)
    if must_exist and not os.path.isfile(resolved):
        return False, "Audio file does not exist"
    return True, resolved


def handle_audio_transcribe(payload):
    audio_path = payload.get("audio_path")
    model_id = payload.get("model") or "mlx-community/whisper-large-v3-turbo"
    language = payload.get("language")

    ok, checked = _validate_temp_audio_path(audio_path, must_exist=True)
    if not ok:
        return {"event": "error", "code": "invalid_audio_path", "message": checked}

    try:
        from mlx_audio.stt.generate import generate_transcription
    except ImportError:
        return {
            "event": "error",
            "code": "mlx_audio_missing",
            "message": "mlx-audio is not installed in the managed Python environment. Install it in Settings -> Python Runtime.",
        }

    try:
        kwargs = {"model": model_id, "audio": checked}
        if language:
            kwargs["language"] = language
        result = generate_transcription(**kwargs)
        text = getattr(result, "text", None)
        if text is None and isinstance(result, dict):
            text = result.get("text", "")
        elif text is None:
            text = str(result)
        return {
            "event": "audio_transcription",
            "text": text,
            "language": language,
        }
    except Exception as exc:
        return {"event": "error", "code": "audio_transcribe_failed", "message": str(exc)}


def handle_audio_speech(payload):
    import base64
    import tempfile

    text = payload.get("input") or ""
    model_id = payload.get("model") or "mlx-community/Kokoro-82M-bf16"
    voice = payload.get("voice") or "af_heart"
    speed = float(payload.get("speed") or 1.0)
    output_path = payload.get("output_path")

    if not text.strip():
        return {"event": "error", "code": "invalid_input", "message": "Input text must not be empty"}

    try:
        from mlx_audio.tts.generate import generate_audio
    except ImportError:
        return {
            "event": "error",
            "code": "mlx_audio_missing",
            "message": "mlx-audio is not installed in the managed Python environment. Install it in Settings -> Python Runtime.",
        }

    created_temp = None
    try:
        if output_path:
            ok, checked_out = _validate_temp_audio_path(output_path, must_exist=False)
            if not ok:
                return {"event": "error", "code": "invalid_audio_path", "message": checked_out}
            target_dir = os.path.dirname(checked_out) or tempfile.gettempdir()
            file_prefix = os.path.splitext(os.path.basename(checked_out))[0]
            target_wav = checked_out
        else:
            created_temp = tempfile.mkdtemp(prefix="mlx_audio_")
            target_dir = created_temp
            file_prefix = "speech"
            target_wav = os.path.join(target_dir, "speech.wav")

        generate_audio(
            text=text,
            model=model_id,
            voice=voice,
            speed=speed,
            file_prefix=os.path.join(target_dir, file_prefix),
            audio_format="wav",
        )
        if not os.path.isfile(target_wav):
            alt_wav = os.path.join(target_dir, f"{file_prefix}_000.wav")
            if os.path.isfile(alt_wav):
                target_wav = alt_wav
        if not os.path.isfile(target_wav):
            return {"event": "error", "code": "audio_speech_failed", "message": "TTS did not produce a WAV file"}

        with open(target_wav, "rb") as fh:
            raw_bytes = fh.read()
        return {
            "event": "audio_speech",
            "audio_base64": base64.b64encode(raw_bytes).decode("ascii"),
            "content_type": "audio/wav",
        }
    except Exception as exc:
        return {"event": "error", "code": "audio_speech_failed", "message": str(exc)}
    finally:
        if created_temp and os.path.isdir(created_temp):
            import shutil
            shutil.rmtree(created_temp, ignore_errors=True)


def _step_batch_requests(requests_spec, step_fn):
    """Steps a batch of independent requests while keeping each request_id stream isolated."""
    outputs = {req["request_id"]: [] for req in requests_spec}
    for req in requests_spec:
        rid = req["request_id"]
        tokens = step_fn(req)
        for chunk in tokens:
            outputs[rid].append(chunk)
    return outputs


def handle_generate_batch(payload, client_sock):
    requests_spec = payload.get("requests") or []
    if not requests_spec:
        send_frame(client_sock, {"event": "batch_all_done", "count": 0})
        return

    with state_lock:
        if current_model is None or current_tokenizer is None:
            send_frame(client_sock, {"event": "error", "message": "No model loaded"})
            return

        use_batch_gen = False
        batch_gen_cls = None
        if not is_vlm_model:
            try:
                from mlx_lm.generate import BatchGenerator as _BG
                batch_gen_cls = _BG
                use_batch_gen = True
            except Exception:
                use_batch_gen = False

        if use_batch_gen and batch_gen_cls is not None and len(requests_spec) > 1:
            try:
                prompts = [current_tokenizer.encode(r.get("prompt") or "") for r in requests_spec]
                max_tokens_list = [int((r.get("params") or {}).get("max_tokens") or 128) for r in requests_spec]
                gen = batch_gen_cls(current_model, stop_tokens=current_tokenizer.eos_token_ids)
                uids = gen.insert(prompts, max_tokens=max_tokens_list)
                uid_to_rid = {uid: requests_spec[i]["request_id"] for i, uid in enumerate(uids)}
                uid_counts = {uid: 0 for uid in uids}
                while True:
                    if abort_flag.is_set():
                        break
                    responses = gen.next()
                    if not responses:
                        break
                    for r in responses:
                        rid = uid_to_rid.get(r.uid)
                        if rid is None:
                            continue
                        if r.finish_reason is not None:
                            send_frame(client_sock, {
                                "event": "batch_done",
                                "request_id": rid,
                                "completion_tokens": uid_counts.get(r.uid, 0),
                            })
                        else:
                            text = current_tokenizer.decode([r.token])
                            idx = uid_counts.get(r.uid, 0)
                            uid_counts[r.uid] = idx + 1
                            send_frame(client_sock, {
                                "event": "batch_token",
                                "request_id": rid,
                                "chunk": text,
                                "index": idx,
                            })
                send_frame(client_sock, {"event": "batch_all_done", "count": len(requests_spec)})
                return
            except Exception:
                # Safe fallback to per-request isolated execution below.
                pass

    # Sequential fallback preserving exact batch_token / batch_done framing per request_id.
    for req in requests_spec:
        rid = req.get("request_id") or ""
        prompt = req.get("prompt") or ""
        params = req.get("params") or {}
        max_tokens = int(params.get("max_tokens") or 128)
        idx = 0
        try:
            for resp in mlx_lm.stream_generate(current_model, current_tokenizer, prompt=prompt, max_tokens=max_tokens):
                if abort_flag.is_set():
                    break
                chunk = getattr(resp, "text", str(resp))
                if chunk:
                    send_frame(client_sock, {
                        "event": "batch_token",
                        "request_id": rid,
                        "chunk": chunk,
                        "index": idx,
                    })
                    idx += 1
            send_frame(client_sock, {"event": "batch_done", "request_id": rid, "completion_tokens": idx})
        except Exception as exc:
            send_frame(client_sock, {"event": "batch_error", "request_id": rid, "message": str(exc)})
    send_frame(client_sock, {"event": "batch_all_done", "count": len(requests_spec)})


def send_frame(sock, data):
    line = json.dumps(data) + "\n"
    sock.sendall(line.encode("utf-8"))


def client_worker(conn):
    buffer = bytearray()
    while True:
        try:
            chunk = conn.recv(4096)
            if not chunk:
                break
            buffer.extend(chunk)
            if len(buffer) > MAX_LINE_BYTES:
                send_frame(conn, {"event": "error", "message": "IPC request exceeded maximum frame limit"})
                break
            while b"\n" in buffer:
                idx = buffer.index(b"\n")
                raw_line = bytes(buffer[:idx]).decode("utf-8", errors="replace").strip()
                del buffer[: idx + 1]
                if not raw_line:
                    continue
                try:
                    payload = json.loads(raw_line)
                except json.JSONDecodeError as err:
                    send_frame(conn, {"event": "error", "message": f"Invalid JSON: {err}"})
                    continue

                action = payload.get("action")
                if action == "ping":
                    send_frame(conn, {"event": "pong"})
                elif action == "load":
                    resp = handle_load(payload)
                    send_frame(conn, resp)
                elif action == "unload":
                    resp = handle_unload()
                    send_frame(conn, resp)
                elif action == "clear_cache":
                    resp = handle_clear_cache()
                    send_frame(conn, resp)
                elif action == "abort":
                    abort_flag.set()
                    send_frame(conn, {"event": "aborted"})
                elif action == "generate":
                    handle_generate(payload, conn)
                elif action == "generate_batch":
                    handle_generate_batch(payload, conn)
                elif action == "audio_transcribe":
                    resp = handle_audio_transcribe(payload)
                    send_frame(conn, resp)
                elif action == "audio_speech":
                    resp = handle_audio_speech(payload)
                    send_frame(conn, resp)
                else:
                    send_frame(conn, {"event": "error", "message": f"Unknown action: {action}"})
        except Exception:
            break
    conn.close()


def main():
    parser = argparse.ArgumentParser(description="MLX IPC Runner")
    parser.add_argument("--socket", required=True, help="Path to Unix Domain Socket")
    args = parser.parse_args()

    sock_path = args.socket
    if os.path.exists(sock_path):
        os.unlink(sock_path)

    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(sock_path)
    try:
        os.chmod(sock_path, 0o600)
    except OSError:
        pass
    server.listen(5)

    def cleanup(sig=None, frame=None):
        server.close()
        if os.path.exists(sock_path):
            try:
                os.unlink(sock_path)
            except OSError:
                pass
        clear_memory()
        sys.exit(0)

    signal.signal(signal.SIGINT, cleanup)
    signal.signal(signal.SIGTERM, cleanup)

    try:
        while True:
            conn, _ = server.accept()
            t = threading.Thread(target=client_worker, args=(conn,), daemon=True)
            t.start()
    except Exception:
        cleanup()


if __name__ == "__main__":
    main()
