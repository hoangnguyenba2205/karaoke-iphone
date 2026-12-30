"""Đọc/ghi âm thanh qua ffmpeg đi kèm gói imageio-ffmpeg (không cần cài riêng)."""
from __future__ import annotations

import subprocess
from pathlib import Path

import imageio_ffmpeg
import numpy as np

SAMPLE_RATE = 44100


# Không để ffmpeg nháy cửa sổ lệnh khi chạy từ app Windows.
_NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)


class AudioError(RuntimeError):
    pass


def _run(args: list[str], stdin: bytes | None = None) -> bytes:
    cmd = [imageio_ffmpeg.get_ffmpeg_exe(), "-hide_banner", "-loglevel", "error", "-y", *args]
    result = subprocess.run(cmd, input=stdin, capture_output=True, creationflags=_NO_WINDOW)
    if result.returncode != 0:
        raise AudioError(result.stderr.decode("utf-8", "replace").strip()[-500:])
    return result.stdout


def decode(path: Path, rate: int = SAMPLE_RATE, channels: int = 2) -> np.ndarray:
    """Trả về mảng float32 dạng (channels, samples)."""
    raw = _run(["-i", str(path), "-vn", "-f", "f32le", "-ac", str(channels), "-ar", str(rate), "-"])
    data = np.frombuffer(raw, dtype=np.float32)
    if data.size == 0:
        raise AudioError("File không có âm thanh.")
    return data.reshape(-1, channels).T.copy()


def encode_m4a(samples: np.ndarray, path: Path, rate: int = SAMPLE_RATE, bitrate: str = "192k") -> None:
    _run(
        ["-f", "f32le", "-ac", str(samples.shape[0]), "-ar", str(rate), "-i", "-",
         "-c:a", "aac", "-b:a", bitrate, "-movflags", "+faststart", str(path)],
        stdin=np.clip(samples, -1, 1).T.astype(np.float32).tobytes(),
    )


def resample(samples: np.ndarray, source: int, target: int) -> np.ndarray:
    """Đổi tần số lấy mẫu, gộp về mono."""
    raw = _run(
        ["-f", "f32le", "-ac", str(samples.shape[0]), "-ar", str(source), "-i", "-",
         "-f", "f32le", "-ac", "1", "-ar", str(target), "-"],
        stdin=samples.T.astype(np.float32).tobytes(),
    )
    return np.frombuffer(raw, dtype=np.float32).copy()


def frame_rms(mono: np.ndarray, hop: int) -> np.ndarray:
    count = len(mono) // hop
    return np.sqrt(np.mean(mono[: count * hop].reshape(count, hop) ** 2, axis=1) + 1e-12)
