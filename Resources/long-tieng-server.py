# /// script
# requires-python = ">=3.10,<3.14"  # onnxruntime chưa có bản cho Python mới hơn
# dependencies = [
#   "vieneu>=3.8.5",
#   "soundfile",
#   "numpy",
#   "mlx-whisper; sys_platform == 'darwin' and platform_machine == 'arm64'",
# ]
# ///
"""
Lồng Tiếng · VieNeu companion
=============================

Server nhỏ chạy trên máy, cho extension Lồng Tiếng dùng giọng VieNeu-TTS (ví dụ "Hải Đăng")
và nhận dạng giọng nói Whisper (mlx-whisper, chỉ trên Mac chip Apple) cho chế độ nghe trực tiếp.
Chỉ lắng nghe trên 127.0.0.1 và chỉ nhận request từ extension (Origin chrome-extension://).

Chạy (cần uv: https://docs.astral.sh/uv/). uv tự cài Python và thư viện theo khối "script" ở đầu file:
    uv run long-tieng-server.py [--port 8765] [--mode v3turbo|v3nano] [--stt turbo|small|base|none]
hoặc chạy thẳng từ gist, không cần tải file:
    uv run https://gist.githubusercontent.com/phuongdm1987/77b4ca6131ce62101f4e642dcba986e5/raw/long-tieng-server.py
Lưu ý: dùng "uv run <file>", KHÔNG dùng "uv run python <file>" (cách đó bỏ qua danh sách thư viện → lỗi No module named …).

API:
    GET  /health  → {"ok": true, "voices": [{"id": "...", "description": "..."}], "default": "..."}
    POST /tts     {"text": "...", "voice": "Hải Đăng"} → audio/wav (24 kHz, PCM 16-bit, mono)
    POST /stt?lang=vi&prompt=...   body: audio/wav → {"text": "...", "language": "vi"}
"""
from __future__ import annotations

import argparse
import io
import json
import logging
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

try:
    import numpy as np
    import soundfile as sf
except ImportError as _e:  # chạy bằng "python file.py" / "uv run python file.py": thư viện chưa được cài
    import sys

    sys.exit(
        f"Thiếu thư viện ({_e.name}). Hãy chạy bằng uv để tự cài:\n"
        f"    uv run {sys.argv[0]}\n"
        "(không dùng \"uv run python ...\" hay \"python ...\"). Cài uv: https://docs.astral.sh/uv/getting-started/installation/"
    )

# Windows: cửa sổ dòng lệnh có thể không dùng UTF-8, in tiếng Việt sẽ lỗi.
for _stream in (sys.stdout, sys.stderr):
    try:
        _stream.reconfigure(encoding="utf-8", errors="replace")  # type: ignore[union-attr]
    except Exception:  # noqa: BLE001
        pass

log = logging.getLogger("long-tieng-companion")
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(message)s", datefmt="%H:%M:%S")

MAX_CHARS = 600
OUT_RATE = 24_000
PREFERRED_DEFAULT = "Hải Đăng"
MAX_STT_BYTES = 2_000_000  # ~60 giây WAV 16 kHz mono
STT_MODELS = {
    "turbo": "mlx-community/whisper-large-v3-turbo",
    "small": "mlx-community/whisper-small-mlx",
    "base": "mlx-community/whisper-base-mlx",
}

tts = None
voices: list[dict[str, str]] = []
default_voice = ""
# Model không an toàn khi chạy song song: xử lý lần lượt từng câu.
lock = threading.Lock()
# Host hợp lệ (chặn DNS rebinding) và Origin được phép (mặc định: mọi extension; nên chỉ định ID).
allowed_hosts: set[str] = set()
allowed_origin: str | None = None
# Nhận dạng giọng nói (mlx-whisper): nạp ở luồng riêng để giọng đọc dùng được ngay.
stt_model: str | None = None
stt_ready = False
stt_error = ""
stt_lock = threading.Lock()


def load_model(mode: str) -> None:
    global tts, voices, default_voice
    from vieneu import Vieneu

    log.info("Đang nạp VieNeu-TTS (%s)… lần đầu có thể mất vài phút để tải model", mode)
    t = time.time()
    tts = Vieneu(mode=mode)
    voices = [{"id": vid, "description": desc} for desc, vid in tts.list_preset_voices()]
    ids = [v["id"] for v in voices]
    model_default = getattr(tts, "_default_voice", None)
    default_voice = next((v for v in (PREFERRED_DEFAULT, model_default) if v in ids), ids[0] if ids else "")
    log.info("Sẵn sàng sau %.1fs · %d giọng · mặc định: %s", time.time() - t, len(voices), default_voice or "(không có)")


def load_stt(name: str) -> None:
    global stt_model, stt_ready, stt_error
    repo = STT_MODELS.get(name, name)
    try:
        import mlx_whisper
    except ImportError:
        stt_error = "mlx-whisper chưa cài (chỉ hỗ trợ Mac chip Apple)"
        log.warning("Nhận dạng giọng nói: %s", stt_error)
        return
    log.info("Đang nạp Whisper (%s)… lần đầu phải tải model (turbo ~1.6 GB)", repo)
    t = time.time()
    try:
        with stt_lock:
            mlx_whisper.transcribe(np.zeros(16_000, dtype=np.float32), path_or_hf_repo=repo, language="en")
    except Exception as e:  # noqa: BLE001
        stt_error = str(e)
        log.exception("Không nạp được Whisper")
        return
    stt_model, stt_ready = repo, True
    log.info("Whisper sẵn sàng sau %.1fs", time.time() - t)


def read_wav16k(data: bytes) -> np.ndarray:
    # Kiểm tra header trước khi giải mã: sample rate giả (ví dụ 1 Hz) sẽ khiến bước đổi tần số phình bộ nhớ.
    info = sf.info(io.BytesIO(data))
    if info.format != "WAV" or not 8_000 <= info.samplerate <= 48_000 or info.channels > 2:
        raise ValueError("unsupported wav")
    if info.frames / info.samplerate > 60:
        raise ValueError("audio too long")
    audio, rate = sf.read(io.BytesIO(data), dtype="float32", always_2d=True)
    audio = audio.mean(axis=1)
    if rate != 16_000:
        n = int(round(len(audio) * 16_000 / rate))
        audio = np.interp(np.linspace(0, len(audio) - 1, n), np.arange(len(audio)), audio).astype(np.float32)
    return audio


def to_wav(audio: np.ndarray, rate: int) -> bytes:
    """Đổi về mono 24 kHz PCM 16-bit cho file nhỏ, gửi qua extension nhanh hơn."""
    audio = np.asarray(audio, dtype=np.float32).reshape(-1)
    if rate != OUT_RATE:
        n = int(round(len(audio) * OUT_RATE / rate))
        audio = np.interp(np.linspace(0, len(audio) - 1, n), np.arange(len(audio)), audio).astype(np.float32)
    buf = io.BytesIO()
    sf.write(buf, np.clip(audio, -1, 1), OUT_RATE, format="WAV", subtype="PCM_16")
    return buf.getvalue()


class Handler(BaseHTTPRequestHandler):
    server_version = "LongTiengCompanion/1.0"

    def log_message(self, fmt: str, *args) -> None:  # gọn log mặc định
        pass

    def _origin_ok(self) -> bool:
        # Chặn DNS rebinding: trang web trỏ tên miền của nó về 127.0.0.1 thì Host sẽ khác.
        if self.headers.get("Host", "") not in allowed_hosts:
            return False
        # Chặn trang web bất kỳ gọi vào localhost: chỉ cho extension (hoặc công cụ không gửi Origin như curl).
        origin = self.headers.get("Origin")
        if origin is None:
            return True
        if allowed_origin:
            return origin == allowed_origin
        return origin.startswith("chrome-extension://")

    def _send(self, code: int, body: bytes, ctype: str) -> None:
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        origin = self.headers.get("Origin")
        if origin and origin.startswith("chrome-extension://"):
            self.send_header("Access-Control-Allow-Origin", origin)
        self.end_headers()
        self.wfile.write(body)

    def _json(self, code: int, data: dict) -> None:
        self._send(code, json.dumps(data, ensure_ascii=False).encode(), "application/json; charset=utf-8")

    def do_OPTIONS(self) -> None:
        if not self._origin_ok():
            return self._json(403, {"error": "forbidden"})
        self.send_response(204)
        self.send_header("Access-Control-Allow-Origin", self.headers.get("Origin", ""))
        self.send_header("Access-Control-Allow-Methods", "GET, POST")
        self.send_header("Access-Control-Allow-Headers", "Content-Type")
        self.end_headers()

    def do_GET(self) -> None:
        if not self._origin_ok():
            return self._json(403, {"error": "forbidden"})
        if self.path.rstrip("/") == "/health":
            return self._json(
                200,
                {
                    "ok": tts is not None,
                    "voices": voices,
                    "default": default_voice,
                    "stt": {"ready": stt_ready, "model": stt_model, "error": stt_error},
                },
            )
        self._json(404, {"error": "not found"})

    def do_POST(self) -> None:
        if not self._origin_ok():
            return self._json(403, {"error": "forbidden"})
        route = urlsplit(self.path)
        if route.path.rstrip("/") == "/stt":
            return self._stt(parse_qs(route.query))
        if route.path.rstrip("/") != "/tts":
            return self._json(404, {"error": "not found"})
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if length > 16_000:
                return self._json(413, {"error": "request too large"})
            req = json.loads(self.rfile.read(length) or b"{}")
            text = str(req.get("text", "")).strip()
            voice = str(req.get("voice") or default_voice)
        except (ValueError, json.JSONDecodeError):
            return self._json(400, {"error": "bad request"})
        if not text or len(text) > MAX_CHARS:
            return self._json(400, {"error": "text empty or too long"})
        if voice and voices and voice not in {v["id"] for v in voices}:
            return self._json(400, {"error": f"unknown voice: {voice}"})
        try:
            t = time.time()
            with lock:
                audio = tts.infer(text, voice=voice or None)
            wav = to_wav(audio, tts.sample_rate)
            secs = len(audio) / tts.sample_rate
            log.info("%.1fs audio trong %.1fs · %s · %s", secs, time.time() - t, voice, text[:60])
            self._send(200, wav, "audio/wav")
        except Exception as e:  # noqa: BLE001 — trả lỗi cho extension thay vì sập server
            log.exception("Lỗi tạo giọng")
            self._json(500, {"error": str(e)})


    def _stt(self, query: dict[str, list[str]]) -> None:
        if not stt_ready:
            return self._json(503, {"error": stt_error or "stt not ready"})
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            return self._json(400, {"error": "bad request"})
        if length <= 0 or length > MAX_STT_BYTES:
            return self._json(413, {"error": "audio empty or too large"})
        try:
            audio = read_wav16k(self.rfile.read(length))
        except Exception:  # noqa: BLE001
            return self._json(400, {"error": "invalid wav"})
        lang = (query.get("lang") or [None])[0] or None
        prompt = ((query.get("prompt") or [""])[0])[-200:] or None
        import mlx_whisper

        try:
            t = time.time()
            with stt_lock:
                r = mlx_whisper.transcribe(
                    audio,
                    path_or_hf_repo=stt_model,
                    language=lang,
                    initial_prompt=prompt,
                    temperature=0.0,
                    condition_on_previous_text=False,
                )
            text = str(r.get("text", "")).strip()
            log.info("STT %.1fs audio trong %.2fs · %s · %s", len(audio) / 16_000, time.time() - t, r.get("language"), text[:60])
            self._json(200, {"text": text, "language": r.get("language")})
        except Exception as e:  # noqa: BLE001
            log.exception("Lỗi nhận dạng giọng nói")
            self._json(500, {"error": str(e)})


def main() -> None:
    ap = argparse.ArgumentParser(description="VieNeu-TTS companion cho extension Lồng Tiếng")
    ap.add_argument("--port", type=int, default=8765)
    ap.add_argument("--mode", default="v3turbo", help="v3turbo (mặc định) hoặc v3nano (máy yếu)")
    ap.add_argument(
        "--allow-origin",
        default=None,
        help="Chỉ nhận request từ extension này, ví dụ chrome-extension://<ID> (xem ID trong trang quản lý extension)",
    )
    ap.add_argument(
        "--stt",
        default="turbo",
        help="Model nhận dạng giọng nói: turbo (mặc định, chính xác), small, base (nhanh hơn), none (tắt)",
    )
    args = ap.parse_args()
    global allowed_origin
    allowed_origin = args.allow_origin
    allowed_hosts.update({f"127.0.0.1:{args.port}", f"localhost:{args.port}"})
    if args.stt != "none":
        threading.Thread(target=load_stt, args=(args.stt,), daemon=True).start()
    load_model(args.mode)
    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    log.info("Đang chạy tại http://127.0.0.1:%d · Ctrl+C để dừng", args.port)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
