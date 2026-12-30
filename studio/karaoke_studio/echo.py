"""Trừ tiếng nhạc lọt vào micro, dựa trên đúng bản nhạc vừa phát ra loa.

Coi loa cộng căn phòng là một bộ lọc chưa biết, tính bộ lọc đó cho từng dải tần rồi trừ đi.
Bình phương tối thiểu có trọng số: lúc đang hát to thì tính nhẹ đi, nên giọng hát không làm lệch bộ lọc.
"""
from __future__ import annotations

import numpy as np

SIZE = 2048
HOP = 512
TAPS = 10          # khoảng 0,12 giây vang của phòng
BLOCK = 690        # khoảng 8 giây: đủ dài để tính chắc, đủ ngắn để theo kịp khi loa đổi âm lượng
ROUNDS = 4
WINDOW = np.sqrt(np.hanning(SIZE + 1)[:-1]).astype(np.float32)


def _forward(samples: np.ndarray) -> np.ndarray:
    padded = np.pad(samples, (SIZE, SIZE + HOP))
    frames = np.lib.stride_tricks.sliding_window_view(padded, SIZE)[::HOP]
    return np.fft.rfft(frames * WINDOW, axis=1).astype(np.complex64)


def _backward(spectrum: np.ndarray, length: int) -> np.ndarray:
    frames = np.fft.irfft(spectrum, SIZE, axis=1) * WINDOW
    out = np.zeros((len(frames) - 1) * HOP + SIZE)
    for index, frame in enumerate(frames):
        out[index * HOP : index * HOP + SIZE] += frame
    return (out / (SIZE / HOP / 2))[SIZE : SIZE + length].astype(np.float32)


def _residual(mic: np.ndarray, history: np.ndarray) -> np.ndarray:
    """mic: tần x khung; history: tần x khung x TAPS."""
    floor = 1e-4 * np.mean(np.abs(mic) ** 2, axis=1, keepdims=True) + 1e-10
    left = mic
    ridge = np.eye(TAPS, dtype=np.complex64)
    for _ in range(ROUNDS):
        weight = 1 / np.maximum(np.abs(left) ** 2, floor)
        weighted = np.conj(history) * weight[..., None]
        normal = np.swapaxes(weighted, 1, 2) @ history
        size = np.trace(normal, axis1=1, axis2=2).real[:, None, None] / TAPS
        target = np.swapaxes(weighted, 1, 2) @ mic[..., None]
        left = mic - (history @ np.linalg.solve(normal + (1e-3 * size + 1e-9) * ridge, target))[..., 0]
    return left


def subtract(microphone: np.ndarray, played: np.ndarray, delay: int) -> np.ndarray:
    """Trả về tiếng micro đã trừ nhạc. `delay` là độ trễ của loa, tính bằng mẫu."""
    length = len(microphone)
    # Lùi lại một chút để bộ lọc còn chỗ khi độ trễ đo hơi dư.
    shift = max(0, delay - HOP)
    reference = np.pad(played, (shift, 0))[:length]
    mic, ref = _forward(microphone).T, _forward(reference).T
    padded = np.pad(ref, ((0, 0), (TAPS - 1, 0)))
    history = np.lib.stride_tricks.sliding_window_view(padded, TAPS, axis=1)
    frames = mic.shape[1]
    total, weights = np.zeros_like(mic), np.zeros(frames, np.float32)
    step = BLOCK // 2
    fade = np.hanning(BLOCK + 2)[1:-1].astype(np.float32)
    starts = range(0, max(1, frames - step), step)
    for start in starts:
        # Khối cuối kéo lùi cho đủ dài.
        begin = max(0, min(start, frames - BLOCK))
        part = slice(begin, min(frames, begin + BLOCK))
        shape = fade[: part.stop - begin] + 1e-3
        total[:, part] += _residual(mic[:, part], np.ascontiguousarray(history[:, part])) * shape
        weights[part] += shape
    return _backward((total / weights).T, length)
