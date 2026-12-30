"""Đóng gói bài hát thành một file .karaoke (zip không nén). Xem docs/bundle-format.md."""
from __future__ import annotations

import json
import os
import zipfile
from pathlib import Path

import numpy as np

VERSION = 1
FILES = ("manifest.json", "lyrics.json", "pitch.json", "instrumental.m4a", "vocals.m4a")


def write_json(path: Path, data: object) -> None:
    temporary = path.with_suffix(path.suffix + ".tmp")
    temporary.write_text(json.dumps(data, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    os.replace(temporary, path)


def read_json(path: Path):
    return json.loads(path.read_text(encoding="utf-8"))


def pitch_document(midi: np.ndarray, hop_seconds: float) -> dict:
    return {
        "version": VERSION, "hop": hop_seconds,
        "midi": [None if np.isnan(v) else round(float(v), 2) for v in midi],
    }


def pack(folder: Path, target: Path) -> None:
    temporary = target.with_suffix(".tmp")
    with zipfile.ZipFile(temporary, "w", zipfile.ZIP_STORED) as archive:
        for name in FILES:
            archive.write(folder / name, name)
    os.replace(temporary, target)
