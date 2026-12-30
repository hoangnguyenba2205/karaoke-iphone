"""Chạy thử trọn quy trình bằng âm thanh tự tạo: `KaraokeStudio.exe --self-test`."""
from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import time
import traceback
from pathlib import Path

import numpy as np


def _song(rate: int, seconds: int) -> np.ndarray:
    t = np.arange(rate * seconds) / rate
    music = sum(0.08 * np.sin(2 * np.pi * hz * t) for hz in (110, 220, 277.2, 329.6))
    voice = 0.25 * np.sin(2 * np.pi * 330 * t + 4 * np.sin(2 * np.pi * 5 * t)) * (np.sin(2 * np.pi * 0.5 * t) > 0)
    # Tiếng trống ở những lúc không đều: nhạc lặp y hệt thì không thể đo độ trễ.
    random = np.random.default_rng(0)
    for start in random.integers(0, len(t) - rate, seconds * 3):
        hit = np.arange(rate // 8)
        music[start : start + len(hit)] += 0.2 * random.normal(size=len(hit)) * np.exp(-hit / (rate * 0.02))
    return np.stack([music + voice] * 2).astype(np.float32)


def run(root: Path) -> int:
    report: dict = {}
    try:
        from . import align, audio, pipeline, takes, youtube
        from .models import ModelStore

        started = time.time()
        import yt_dlp
        import yt_dlp_ejs  # noqa: F401

        report["yt_dlp"] = [yt_dlp.version.__version__, str(Path(yt_dlp.__file__).parent)]
        report["deno"] = subprocess.run(
            [youtube._deno()["path"], "--version"], capture_output=True, text=True, check=True).stdout.split("\n")[0]
        if sys.platform == "win32":
            import pystray  # noqa: F401
            import webview  # noqa: F401
            from webview.platforms import edgechromium  # noqa: F401
        ModelStore().ensure()
        report["models_seconds"] = round(time.time() - started, 1)
        with tempfile.TemporaryDirectory() as temporary:
            folder = Path(temporary)
            source = folder / "source.wav"
            audio._run(["-f", "f32le", "-ac", "2", "-ar", "44100", "-i", "-", str(source)],
                       stdin=_song(44100, 12).T.tobytes())
            started = time.time()
            manifest = pipeline.create(
                folder, "thu", lambda *_: None, upload=source, title="Thử", lyrics_text="một hai ba\nbốn năm")
            report["song_seconds"] = round(time.time() - started, 1)
            report["manifest"] = manifest
            assert (folder / "song.karaoke").stat().st_size > 50_000
            assert align.vocabulary()["ế"] == 64
            played = audio.decode(folder / "instrumental.m4a")[0]
            late = np.concatenate([np.zeros(11025, np.float32), played * 0.3])[: len(played)]
            delay, _ = takes.measure_delay(late, played, 44100)
            assert abs(delay - 0.25) < 0.002, delay
        report["ok"] = True
    except Exception:
        report["ok"], report["error"] = False, traceback.format_exc()
    (root / "self-test.json").write_text(json.dumps(report, ensure_ascii=False, indent=1), encoding="utf-8")
    return 0 if report["ok"] else 1
