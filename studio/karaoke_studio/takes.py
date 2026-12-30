"""Bản thu trên máy tính: căn độ trễ của loa và lọc tiếng nhạc lọt vào micro.

Trình duyệt gửi lên file hai kênh: trái là micro, phải là nhạc vừa phát ra. Vì hai kênh cùng
đồng hồ nên so chúng với nhau là biết loa (kể cả loa Bluetooth) trễ bao nhiêu.
"""
from __future__ import annotations

import os
import re
import time
import uuid
from collections.abc import Callable
from pathlib import Path

import numpy as np

from . import audio, bundle, echo, pipeline, separate

MAX_DELAY = 1.2
MIN_CONFIDENCE = 8.0


def _correlate(microphone: np.ndarray, played: np.ndarray, rate: int) -> tuple[float, float]:
    if np.max(np.abs(played)) < 1e-4 or np.max(np.abs(microphone)) < 1e-4:
        return 0.0, 0.0
    size = 1 << int(np.ceil(np.log2(len(played) + rate * 2)))
    cross = np.fft.rfft(microphone, size) * np.conj(np.fft.rfft(played, size))
    frequency = np.fft.rfftfreq(size, 1 / rate)
    # Loa nhỏ không phát được tiếng trầm, micro thường cắt tiếng rất cao.
    band = (frequency > 150) & (frequency < 8000)
    whitened = np.where(band, cross / (np.abs(cross) + 1e-12), 0)
    curve = np.abs(np.fft.irfft(whitened, size)[: int(MAX_DELAY * rate)])
    peak = int(np.argmax(curve))
    return peak / rate, float(curve[peak] / (np.sqrt(np.mean(curve**2)) + 1e-12))


def measure_delay(microphone: np.ndarray, played: np.ndarray, rate: int) -> tuple[float, float]:
    """Độ trễ (giây) từ lúc phát tới lúc micro nghe thấy, và độ tin cậy của phép đo.

    Đo riêng hai nửa: nếu hai nửa không ra cùng một số thì đó chỉ là trùng hợp ngẫu nhiên.
    """
    span = min(len(microphone), len(played), rate * 90)
    if span < rate * 2:
        return 0.0, 0.0
    delay, confidence = _correlate(microphone[:span], played[:span], rate)
    half = span // 2
    for part in (slice(0, half), slice(half, span)):
        if abs(_correlate(microphone[part], played[part], rate)[0] - delay) > 0.004:
            return delay, 0.0
    return delay, confidence


def analyze(recording: Path) -> dict:
    samples = audio.decode(recording)
    delay, confidence = measure_delay(samples[0], samples[1], audio.SAMPLE_RATE)
    return {"delay": round(delay, 4), "confidence": round(confidence, 1), "reliable": confidence >= MIN_CONFIDENCE}


def create(
    song_folder: Path, recording: Path, *, key: int, song_start: float, fallback_delay: float,
    clean: bool, progress: Callable[[float], None] = lambda _: None,
) -> dict:
    """`song_start`: vị trí trong bài của mẫu đầu tiên ở kênh nhạc phát ra."""
    samples = audio.decode(recording)
    delay, confidence = measure_delay(samples[0], samples[1], audio.SAMPLE_RATE)
    measured = confidence >= MIN_CONFIDENCE
    if not measured:
        delay = fallback_delay
    take_id = uuid.uuid4().hex
    folder = song_folder / "takes" / take_id
    folder.mkdir(parents=True)
    try:
        microphone = np.stack([samples[0], samples[0]])
        audio.encode_m4a(microphone[:1], folder / "raw-0.m4a", bitrate="160k")
        name = "raw-0.m4a"
        # Không nghe thấy nhạc trong micro nghĩa là đang đeo tai nghe, khỏi cần lọc.
        if clean and measured:
            # Trừ bản nhạc đã biết trước, rồi để mô hình tách giọng dọn nốt phần loa làm méo.
            voice = echo.subtract(samples[0], samples[1], round(delay * audio.SAMPLE_RATE))
            _, voice = separate.separate(np.stack([voice, voice]), progress)
            audio.encode_m4a(voice.mean(axis=0, keepdims=True), folder / "voice-0.m4a", bitrate="160k")
            name = "voice-0.m4a"
        take = {
            "id": take_id, "createdAt": int(time.time()), "key": key,
            "segments": [{
                "file": name, "songStart": round(song_start - delay, 4),
                "duration": round(samples.shape[1] / audio.SAMPLE_RATE, 3),
            }],
            "mix": {"voice": 1, "music": 0.7, "reverb": 0.25, "voiceOffset": 0},
            "delay": round(delay, 4), "delayMeasured": measured,
        }
        bundle.write_json(folder / "take.json", take)
    except BaseException:
        pipeline.discard(folder)
        raise
    return take


def folder_of(song_folder: Path, take_id: str) -> Path | None:
    folder = song_folder / "takes" / take_id
    return folder if take_id.isalnum() and (folder / "take.json").exists() else None


def listing(song_folder: Path) -> list[dict]:
    found = [bundle.read_json(path) for path in (song_folder / "takes").glob("*/take.json")]
    return sorted(found, key=lambda t: -t["createdAt"])


def export(mixed: Path, title: str) -> Path:
    """Lưu bản trộn vào thư mục Nhạc của người dùng."""
    folder = Path(os.environ.get("KARAOKE_EXPORTS") or Path.home() / "Music" / "Karaoke")
    folder.mkdir(parents=True, exist_ok=True)
    name = re.sub(r'[\\/:*?"<>|\x00-\x1f]', " ", title).strip(" .")[:80] or "Bản thu"
    target = folder / f"{name} {time.strftime('%Y-%m-%d %H%M%S')}.m4a"
    audio.encode_m4a(audio.decode(mixed), target)
    return target
