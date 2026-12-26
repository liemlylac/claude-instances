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

Server nhỏ chạy trên máy, cho Claude Instances và extension Lồng Tiếng dùng giọng VieNeu-TTS (ví dụ "Hải Đăng")
và nhận dạng giọng nói Whisper (mlx-whisper, chỉ trên Mac chip Apple) cho chế độ nghe trực tiếp.
Chỉ lắng nghe trên 127.0.0.1. Trong trình duyệt, chỉ nhận request từ extension (Origin chrome-extension://).

Bản gốc: https://gist.github.com/phuongdm1987/77b4ca6131ce62101f4e642dcba986e5

Chạy (cần uv: https://docs.astral.sh/uv/). uv tự cài Python và thư viện theo khối "script" ở đầu file:
    uv run long-tieng-server.py [--port 8765] [--mode v3turbo|v3nano] [--stt turbo|small|base|none]
Lưu ý: dùng "uv run <file>", KHÔNG dùng "uv run python <file>" (cách đó bỏ qua danh sách thư viện → lỗi No module named …).

API:
    GET  /health  → {"ok": true, "voices": [{"id": "...", "description": "..."}], "default": "...", "stt": {...}}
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
    sys.exit(
        f"Missing package ({_e.name}). Run with uv to install it automatically:\n"
        f"    uv run {sys.argv[0]}\n"
        '(not "uv run python ..." or "python ..."). Install uv: https://docs.astral.sh/uv/getting-started/installation/'
    )

log = logging.getLogger("long-tieng-companion")

HOST = "127.0.0.1"
EXTENSION_SCHEME = "chrome-extension://"

PREFERRED_VOICE = "Hải Đăng"
TTS_RATE = 24_000
MAX_TTS_CHARS = 600
MAX_TTS_BYTES = 16_000

STT_MODELS = {
    "turbo": "mlx-community/whisper-large-v3-turbo",
    "small": "mlx-community/whisper-small-mlx",
    "base": "mlx-community/whisper-base-mlx",
}
STT_RATE = 16_000
MAX_STT_SECONDS = 60
MAX_STT_BYTES = 2_000_000  # ~60 giây WAV 16 kHz mono


# --- Âm thanh ---------------------------------------------------------------


def resample(audio: np.ndarray, rate: int, target: int) -> np.ndarray:
    if rate == target:
        return audio
    n = int(round(len(audio) * target / rate))
    return np.interp(np.linspace(0, len(audio) - 1, n), np.arange(len(audio)), audio).astype(np.float32)


def decode_wav(data: bytes) -> np.ndarray:
    """WAV bất kỳ → mono STT_RATE."""
    # Kiểm tra header trước khi giải mã: sample rate giả (ví dụ 1 Hz) sẽ khiến bước đổi tần số phình bộ nhớ.
    info = sf.info(io.BytesIO(data))
    if info.format != "WAV" or not 8_000 <= info.samplerate <= 48_000 or info.channels > 2:
        raise ValueError("unsupported wav")
    if info.frames / info.samplerate > MAX_STT_SECONDS:
        raise ValueError("audio too long")
    audio, rate = sf.read(io.BytesIO(data), dtype="float32", always_2d=True)
    return resample(audio.mean(axis=1), rate, STT_RATE)


def encode_wav(audio: np.ndarray, rate: int) -> bytes:
    """Đổi về mono TTS_RATE PCM 16-bit cho file nhỏ, gửi qua extension nhanh hơn."""
    audio = resample(np.asarray(audio, dtype=np.float32).reshape(-1), rate, TTS_RATE)
    buf = io.BytesIO()
    sf.write(buf, np.clip(audio, -1, 1), TTS_RATE, format="WAV", subtype="PCM_16")
    return buf.getvalue()


# --- Model ------------------------------------------------------------------


class Synthesizer:
    """Giọng đọc VieNeu-TTS."""

    def __init__(self, mode: str) -> None:
        from vieneu import Vieneu

        log.info("Loading VieNeu-TTS (%s)... the first run may take a few minutes to download the model", mode)
        started = time.time()
        self._model = Vieneu(mode=mode)
        self._lock = threading.Lock()  # model không an toàn khi chạy song song: xử lý lần lượt từng câu
        self.voices = [{"id": vid, "description": desc} for desc, vid in self._model.list_preset_voices()]
        self.default_voice = self._pick_default()
        log.info(
            "Ready in %.1fs, %d voices, default: %s",
            time.time() - started, len(self.voices), self.default_voice or "(none)",
        )

    def _pick_default(self) -> str:
        ids = [v["id"] for v in self.voices]
        candidates = (PREFERRED_VOICE, getattr(self._model, "_default_voice", None))
        return next((v for v in candidates if v in ids), ids[0] if ids else "")

    def has_voice(self, voice: str) -> bool:
        return not voice or not self.voices or any(v["id"] == voice for v in self.voices)

    def speak(self, text: str, voice: str) -> bytes:
        started = time.time()
        with self._lock:
            audio = self._model.infer(text, voice=voice or None)
        rate = self._model.sample_rate
        wav = encode_wav(audio, rate)
        log.info("TTS %.1fs of audio in %.1fs, %s: %s", len(audio) / rate, time.time() - started, voice, text[:60])
        return wav


class Recognizer:
    """Nhận dạng giọng nói Whisper, nạp ở luồng riêng để giọng đọc dùng được ngay."""

    def __init__(self) -> None:
        self.model: str | None = None
        self.error = ""
        self._lock = threading.Lock()

    @property
    def ready(self) -> bool:
        return self.model is not None

    def status(self) -> dict:
        return {"ready": self.ready, "model": self.model, "error": self.error}

    def load_in_background(self, name: str) -> None:
        threading.Thread(target=self._load, args=(name,), daemon=True).start()

    def _load(self, name: str) -> None:
        repo = STT_MODELS.get(name, name)
        try:
            import mlx_whisper
        except ImportError:
            self.error = "mlx-whisper is not installed (Apple silicon Macs only)"
            log.warning("Speech recognition: %s", self.error)
            return
        log.info("Loading Whisper (%s)... the first run downloads the model (turbo is about 1.6 GB)", repo)
        started = time.time()
        try:
            with self._lock:
                mlx_whisper.transcribe(np.zeros(STT_RATE, dtype=np.float32), path_or_hf_repo=repo, language="en")
        except Exception as e:  # noqa: BLE001
            self.error = str(e)
            log.exception("Could not load Whisper")
            return
        self.model = repo
        log.info("Whisper ready in %.1fs", time.time() - started)

    def transcribe(self, audio: np.ndarray, language: str | None, prompt: str | None) -> dict:
        import mlx_whisper

        started = time.time()
        with self._lock:
            result = mlx_whisper.transcribe(
                audio,
                path_or_hf_repo=self.model,
                language=language,
                initial_prompt=prompt,
                temperature=0.0,
                condition_on_previous_text=False,
            )
        text = str(result.get("text", "")).strip()
        detected = result.get("language")
        log.info("STT %.1fs of audio in %.2fs, %s: %s", len(audio) / STT_RATE, time.time() - started, detected, text[:60])
        return {"text": text, "language": detected}


# --- HTTP -------------------------------------------------------------------


class HTTPError(Exception):
    def __init__(self, code: int, message: str) -> None:
        super().__init__(message)
        self.code = code


class CompanionServer(ThreadingHTTPServer):
    def __init__(self, port: int, tts: Synthesizer, stt: Recognizer, allowed_origin: str | None) -> None:
        self.tts = tts
        self.stt = stt
        self.allowed_origin = allowed_origin
        self.allowed_hosts = {f"{HOST}:{port}", f"localhost:{port}"}
        super().__init__((HOST, port), Handler)


class Handler(BaseHTTPRequestHandler):
    server: CompanionServer
    server_version = "LongTiengCompanion/1.0"

    def log_message(self, fmt: str, *args) -> None:  # gọn log mặc định
        pass

    def do_OPTIONS(self) -> None:
        if not self._is_allowed():
            return self._send_json(403, {"error": "forbidden"})
        self.send_response(204)
        self.send_header("Access-Control-Allow-Origin", self.headers.get("Origin", ""))
        self.send_header("Access-Control-Allow-Methods", "GET, POST")
        self.send_header("Access-Control-Allow-Headers", "Content-Type")
        self.end_headers()

    def do_GET(self) -> None:
        self._dispatch({"/health": self._health})

    def do_POST(self) -> None:
        self._dispatch({"/tts": self._tts, "/stt": self._stt})

    def _dispatch(self, routes: dict) -> None:
        try:
            if not self._is_allowed():
                raise HTTPError(403, "forbidden")
            route = routes.get(urlsplit(self.path).path.rstrip("/"))
            if route is None:
                raise HTTPError(404, "not found")
            route()
        except HTTPError as e:
            self._send_json(e.code, {"error": str(e)})

    # Các API

    def _health(self) -> None:
        tts = self.server.tts
        self._send_json(
            200, {"ok": True, "voices": tts.voices, "default": tts.default_voice, "stt": self.server.stt.status()}
        )

    def _tts(self) -> None:
        tts = self.server.tts
        length = self._content_length()
        if length > MAX_TTS_BYTES:
            raise HTTPError(413, "request too large")
        try:
            request = json.loads(self.rfile.read(length) or b"{}")
        except ValueError:
            raise HTTPError(400, "bad request") from None
        if not isinstance(request, dict):
            raise HTTPError(400, "bad request")
        text = str(request.get("text", "")).strip()
        voice = str(request.get("voice") or tts.default_voice)
        if not text or len(text) > MAX_TTS_CHARS:
            raise HTTPError(400, "text empty or too long")
        if not tts.has_voice(voice):
            raise HTTPError(400, f"unknown voice: {voice}")
        try:
            wav = tts.speak(text, voice)
        except Exception as e:  # noqa: BLE001 — trả lỗi cho client thay vì sập server
            log.exception("Speech synthesis failed")
            raise HTTPError(500, str(e)) from e
        self._send(200, wav, "audio/wav")

    def _stt(self) -> None:
        stt = self.server.stt
        if not stt.ready:
            raise HTTPError(503, stt.error or "stt not ready")
        length = self._content_length()
        if not 0 < length <= MAX_STT_BYTES:
            raise HTTPError(413, "audio empty or too large")
        try:
            audio = decode_wav(self.rfile.read(length))
        except Exception:  # noqa: BLE001
            raise HTTPError(400, "invalid wav") from None
        query = parse_qs(urlsplit(self.path).query)
        language = query.get("lang", [""])[0] or None
        prompt = query.get("prompt", [""])[0][-200:] or None
        try:
            result = stt.transcribe(audio, language, prompt)
        except Exception as e:  # noqa: BLE001
            log.exception("Speech recognition failed")
            raise HTTPError(500, str(e)) from e
        self._send_json(200, result)

    # Đọc request, gửi trả lời

    def _is_allowed(self) -> bool:
        # Chặn DNS rebinding: trang web trỏ tên miền của nó về 127.0.0.1 thì Host sẽ khác.
        if self.headers.get("Host", "") not in self.server.allowed_hosts:
            return False
        # Chặn trang web bất kỳ gọi vào localhost: chỉ cho extension (hoặc công cụ không gửi Origin như curl).
        origin = self.headers.get("Origin")
        if origin is None:
            return True
        if self.server.allowed_origin:
            return origin == self.server.allowed_origin
        return origin.startswith(EXTENSION_SCHEME)

    def _content_length(self) -> int:
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            raise HTTPError(400, "bad request") from None
        if length < 0:  # read(-1) sẽ chờ tới khi client đóng kết nối
            raise HTTPError(400, "bad request")
        return length

    def _send_json(self, code: int, data: dict) -> None:
        self._send(code, json.dumps(data, ensure_ascii=False).encode(), "application/json; charset=utf-8")

    def _send(self, code: int, body: bytes, content_type: str) -> None:
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        origin = self.headers.get("Origin")
        if origin and origin.startswith(EXTENSION_SCHEME):
            self.send_header("Access-Control-Allow-Origin", origin)
        self.end_headers()
        self.wfile.write(body)


# --- Khởi động --------------------------------------------------------------


def configure_output() -> None:
    # Windows: cửa sổ dòng lệnh có thể không dùng UTF-8, in tên giọng tiếng Việt sẽ lỗi.
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")  # type: ignore[union-attr]
        except Exception:  # noqa: BLE001
            pass
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(message)s", datefmt="%H:%M:%S")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="VieNeu-TTS companion server for Claude Instances and Lồng Tiếng")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--mode", default="v3turbo", help="v3turbo (default) or v3nano (slower machines)")
    parser.add_argument(
        "--allow-origin",
        help="only accept browser requests from this extension, e.g. chrome-extension://<ID>",
    )
    parser.add_argument(
        "--stt",
        default="turbo",
        help="speech recognition model: turbo (default, most accurate), small, base (faster) or none (off)",
    )
    return parser.parse_args()


def main() -> None:
    configure_output()
    args = parse_args()
    stt = Recognizer()
    if args.stt != "none":
        stt.load_in_background(args.stt)
    server = CompanionServer(args.port, Synthesizer(args.mode), stt, args.allow_origin)
    log.info("Listening on http://%s:%d, press Ctrl+C to stop", HOST, args.port)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
