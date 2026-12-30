"""Dò cao độ giọng mẫu (thuật toán YIN) để dùng cho chấm điểm về sau."""
from __future__ import annotations

import numpy as np

RATE = 16000
HOP = 320  # 20 ms
WINDOW = 1024
MIN_HZ, MAX_HZ = 70.0, 1000.0
THRESHOLD = 0.15


def _yin_block(frames: np.ndarray) -> np.ndarray:
    """frames: (n, 2*WINDOW). Trả về hàm hiệu chuẩn hoá (n, max_lag + 1)."""
    max_lag = int(RATE / MIN_HZ) + 1
    size = frames.shape[1]
    head = np.fft.rfft(frames[:, :WINDOW], n=size * 2)
    full = np.fft.rfft(frames, n=size * 2)
    corr = np.fft.irfft(np.conj(head) * full, n=size * 2)[:, : max_lag + 1]
    squares = np.cumsum(np.pad(frames.astype(np.float64) ** 2, ((0, 0), (1, 0))), axis=1)
    lags = np.arange(max_lag + 1)
    energy = squares[:, lags + WINDOW] - squares[:, lags]
    diff = np.maximum(energy[:, :1] + energy - 2 * corr, 0)
    running = np.cumsum(diff[:, 1:], axis=1)
    normalized = np.ones_like(diff)
    normalized[:, 1:] = diff[:, 1:] * lags[1:] / np.maximum(running, 1e-9)
    return normalized


def track(mono: np.ndarray) -> np.ndarray:
    """Trả về số nốt MIDI (có phần lẻ) mỗi 20 ms; NaN ở chỗ không có giọng."""
    count = max(0, len(mono) // HOP)
    result = np.full(count, np.nan, dtype=np.float32)
    if count == 0:
        return result
    span = 2 * WINDOW
    padded = np.pad(mono, (WINDOW, span))
    min_lag = int(RATE / MAX_HZ)
    level = np.sqrt(np.mean(mono**2)) if len(mono) else 0
    gate = max(0.003, level * 0.15)

    for begin in range(0, count, 512):
        index = np.arange(begin, min(count, begin + 512))
        frames = padded[index[:, None] * HOP + np.arange(span)[None, :]]
        rms = np.sqrt(np.mean(frames**2, axis=1))
        curve = _yin_block(frames)
        for row, frame in enumerate(index):
            if rms[row] < gate:
                continue
            values = curve[row]
            below = np.flatnonzero(values[min_lag:-1] < THRESHOLD)
            if below.size == 0:
                continue
            lag = int(below[0]) + min_lag
            while lag + 1 < len(values) - 1 and values[lag + 1] < values[lag]:
                lag += 1
            a, b, c = values[lag - 1], values[lag], values[lag + 1]
            curvature = a - 2 * b + c
            shift = 0.5 * (a - c) / curvature if curvature > 1e-9 else 0.0
            hz = RATE / (lag + float(np.clip(shift, -0.5, 0.5)))
            result[frame] = 69 + 12 * np.log2(hz / 440)
    return _clean(result)


def _clean(midi: np.ndarray) -> np.ndarray:
    """Bỏ các khung lẻ loi và những cú nhảy quãng tám ngắn."""
    padded = np.pad(midi, 3, constant_values=np.nan)
    windows = np.lib.stride_tricks.sliding_window_view(padded, 7)
    voiced = np.sum(~np.isnan(windows), axis=1)
    cleaned = np.full_like(midi, np.nan)
    keep = (voiced >= 4) & ~np.isnan(midi)
    if keep.any():
        median = np.nanmedian(windows[keep], axis=1)
        values = midi[keep]
        cleaned[keep] = np.where(np.abs(values - median) > 5, median, values)
    return cleaned
