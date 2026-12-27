import importlib.util
import json
import os
import socket
import sys
import tempfile
import threading
from pathlib import Path


def _load_runner_module():
    repo_root = Path(__file__).resolve().parents[2]
    runner_path = repo_root / "Sources" / "PythonRuntime" / "runner.py"
    spec = importlib.util.spec_from_file_location("mlxstation_runner", runner_path)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


def test_handle_load_rejects_missing_model_path():
    runner = _load_runner_module()
    res = runner.handle_load({})
    assert res["event"] == "error"
    assert "model_path" in res["message"]


def test_handle_load_rejects_null_byte_adapter_path():
    runner = _load_runner_module()
    res = runner.handle_load({"model_path": "/tmp/dummy", "adapter_path": "bad\x00path"})
    assert res["event"] == "error"
    assert "adapter_path" in res["message"]


def test_handle_load_rejects_nonexistent_adapter_path():
    runner = _load_runner_module()
    res = runner.handle_load(
        {"model_path": "/tmp/dummy", "adapter_path": "/nonexistent_adapter_dir_mlxstation"}
    )
    assert res["event"] == "error"
    assert "adapter" in res["message"].lower()


def test_clear_kv_cache_resets_state():
    runner = _load_runner_module()
    runner.cached_prompt_tokens = [1, 2, 3]
    runner.cached_prompt_kv = {"dummy": True}
    runner.cached_kv_signature = "sig"
    runner.clear_kv_cache()
    assert runner.cached_prompt_tokens == []
    assert runner.cached_prompt_kv is None
    assert runner.cached_kv_signature is None


def test_unix_socket_ping_roundtrip():
    runner = _load_runner_module()
    with tempfile.TemporaryDirectory() as tmpdir:
        sock_path = os.path.join(tmpdir, "ipc.sock")
        server_sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        server_sock.bind(sock_path)
        server_sock.listen(1)

        def _serve_once():
            conn, _ = server_sock.accept()
            with conn:
                runner.client_worker(conn)

        thread = threading.Thread(target=_serve_once, daemon=True)
        thread.start()

        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
            client.connect(sock_path)
            client.sendall((json.dumps({"action": "ping"}) + "\n").encode("utf-8"))
            response_line = client.recv(4096).decode("utf-8").strip()
            payload = json.loads(response_line)
            assert payload["event"] == "pong"

        thread.join(timeout=2.0)
        server_sock.close()


def test_compute_disk_cache_key_deterministic_and_aligned():
    runner = _load_runner_module()
    tokens = list(range(600))
    k1, aligned1 = runner.compute_disk_cache_key("m", None, 8, 64, 0, tokens, block_boundary=256)
    k2, aligned2 = runner.compute_disk_cache_key("m", None, 8, 64, 0, tokens + [999], block_boundary=256)
    k3, _ = runner.compute_disk_cache_key("m", "adapter", 8, 64, 0, tokens, block_boundary=256)
    assert aligned1 == 512
    assert aligned2 == 512
    assert len(k1) == 64
    assert k1 == k2
    assert k1 != k3


def test_disk_cache_path_validation_rejects_traversal():
    runner = _load_runner_module()
    with tempfile.TemporaryDirectory() as tmpdir:
        st, meta = runner._validate_disk_cache_paths(tmpdir, "../evil")
        assert st is None and meta is None
        st2, meta2 = runner._validate_disk_cache_paths(tmpdir, "a" * 64)
        assert st2 is not None and meta2 is not None


def test_json_constraint_logits_processor_prefix_validation():
    runner = _load_runner_module()
    proc = runner.JSONConstraintLogitsProcessor()
    assert proc._is_valid_json_prefix('{"a": 1') is True
    assert proc._is_valid_json_prefix("hello world") is False
    assert proc._is_valid_json_prefix("{]") is False
    proc._text = '{"a": 1}'
    assert proc.is_complete() is True


def test_audio_path_validation_rejects_traversal_and_null():
    runner = _load_runner_module()
    ok1, _ = runner._validate_temp_audio_path("../evil.wav", must_exist=False)
    assert ok1 is False
    ok2, _ = runner._validate_temp_audio_path("bad\x00.wav", must_exist=False)
    assert ok2 is False


def test_audio_handlers_report_missing_mlx_audio_gracefully():
    runner = _load_runner_module()
    with tempfile.NamedTemporaryFile(suffix=".wav") as tmp:
        tmp.write(b"RIFFfake")
        tmp.flush()
        stt_resp = runner.handle_audio_transcribe({"audio_path": tmp.name, "model": "whisper"})
        assert stt_resp["event"] == "error"
        assert stt_resp["code"] == "mlx_audio_missing"

    tts_resp = runner.handle_audio_speech({"input": "Hello world", "model": "kokoro"})
    assert tts_resp["event"] == "error"
    assert tts_resp["code"] == "mlx_audio_missing"


def test_step_batch_requests_keeps_streams_isolated():
    runner = _load_runner_module()
    specs = [{"request_id": f"r{i}", "prompt": f"p{i}"} for i in range(4)]

    def fake_step(req):
        rid = req["request_id"]
        return [f"{rid}_t0", f"{rid}_t1", f"{rid}_t2"]

    outputs = runner._step_batch_requests(specs, fake_step)
    assert set(outputs.keys()) == {"r0", "r1", "r2", "r3"}
    for i in range(4):
        rid = f"r{i}"
        assert outputs[rid] == [f"{rid}_t0", f"{rid}_t1", f"{rid}_t2"]
