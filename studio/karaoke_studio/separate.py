"""Tách giọng hát khỏi nhạc bằng HTDemucs (giấy phép MIT)."""
from __future__ import annotations

from collections.abc import Callable
from functools import lru_cache

import numpy as np


def device() -> str:
    import torch

    return "cuda" if torch.cuda.is_available() else "cpu"


@lru_cache(maxsize=1)
def _model(name: str):
    from demucs.hf import get_hf_model

    return get_hf_model(name).eval()


def separate(
    mix: np.ndarray,
    on_progress: Callable[[float], None] = lambda _: None,
    model_name: str = "htdemucs",
) -> tuple[np.ndarray, np.ndarray]:
    """Nhận (2, samples) ở 44,1 kHz, trả về (nhạc nền, giọng hát)."""
    import torch
    from demucs.apply import apply_model

    model = _model(model_name)
    wav = torch.from_numpy(mix)
    mean, std = wav.mean(), wav.std() + 1e-8
    total = wav.shape[-1]

    def callback(info: dict) -> None:
        if info.get("state") == "end":
            on_progress(min(1.0, info.get("segment_offset", 0) / total))

    with torch.inference_mode():
        stems = apply_model(
            model, ((wav - mean) / std)[None], device=device(), shifts=0,
            split=True, overlap=0.25, callback=callback,
        )[0]
    vocals = (stems[model.sources.index("vocals")] * std + mean).cpu().numpy()
    # Lấy bản gốc trừ giọng để nhạc nền giữ trọn chi tiết, thay vì cộng ba phần còn lại.
    return (mix - vocals).astype(np.float32), vocals.astype(np.float32)
