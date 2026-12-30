"""Khớp lời với giọng hát, từng từ một.

Mô hình âm học: nguyenvulebinh/lyric-alignment (CC-BY-NC-4.0, chỉ dùng phi thương mại).
"""
from __future__ import annotations

from collections.abc import Callable
from functools import lru_cache

import numpy as np

from .text import spoken

MODEL_ID = "nguyenvulebinh/lyric-alignment"
RATE = 16000
FRAME = 320 / RATE  # mỗi khung đầu ra dài 20 ms
BLANK, SPACE = 95, 0


@lru_cache(maxsize=1)
def _load():
    """Mô hình có thêm ba lớp trước lớp phân loại mà `Wav2Vec2ForCTC` không có sẵn.

    Nạp thẳng bằng lớp chuẩn sẽ bỏ qua các lớp này và cho kết quả vô nghĩa.
    """
    import json

    import torch
    from huggingface_hub import hf_hub_download
    from torch import nn
    from transformers import Wav2Vec2Config, Wav2Vec2Model

    from .separate import device

    config = Wav2Vec2Config.from_pretrained(MODEL_ID)
    with open(hf_hub_download(MODEL_ID, "vocab.json"), encoding="utf-8") as file:
        vocab = json.load(file)
    size = config.hidden_size

    class LyricModel(nn.Module):
        def __init__(self) -> None:
            super().__init__()
            self.wav2vec2 = Wav2Vec2Model(config)
            self.feature_transform = nn.Sequential()
            for i in (1, 2, 3):
                self.feature_transform.add_module(f"linear{i}", nn.Linear(size, size))
                self.feature_transform.add_module(f"bn{i}", nn.BatchNorm1d(size))
                self.feature_transform.add_module(f"activation{i}", nn.LeakyReLU())
            self.lm_head = nn.Linear(size, config.vocab_size)

        def forward(self, audio: torch.Tensor) -> torch.Tensor:
            hidden = self.wav2vec2(audio).last_hidden_state[0]
            return self.lm_head(self.feature_transform(hidden))

    model = LyricModel()
    weights = torch.load(hf_hub_download(MODEL_ID, "pytorch_model.bin"), map_location="cpu", weights_only=True)
    # Tên tham số weight norm đã đổi trong các bản PyTorch mới.
    renamed = {
        name.replace("conv.weight_g", "conv.parametrizations.weight.original0")
            .replace("conv.weight_v", "conv.parametrizations.weight.original1"): value
        for name, value in weights.items()
    }
    missing, unexpected = model.load_state_dict(renamed, strict=False)
    if missing or unexpected:
        raise RuntimeError(f"Mô hình khớp lời không đúng cấu trúc: {missing[:3]} {unexpected[:3]}")
    return model.eval().to(device()), vocab


def vocabulary() -> dict[str, int]:
    return _load()[1]


def emissions(mono: np.ndarray, on_progress: Callable[[float], None] = lambda _: None) -> np.ndarray:
    """Log xác suất từng ký tự theo thời gian, dạng (khung, ký tự)."""
    import torch

    model, _ = _load()
    where = next(model.parameters()).device
    chunk, margin = 20 * RATE, 2 * RATE
    total = max(1, int(np.ceil(len(mono) / chunk)))
    parts = []
    for i in range(total):
        begin = i * chunk
        body = mono[max(0, begin - margin) : begin + chunk + margin]
        left = min(begin, margin) // 320
        wanted = min(chunk, len(mono) - begin) // 320
        piece = np.pad(body, (0, max(0, 3200 - len(body))))
        piece = (piece - piece.mean()) / np.sqrt(piece.var() + 1e-7)
        with torch.inference_mode():
            logits = model(torch.from_numpy(piece.astype(np.float32))[None].to(where))
            scores = torch.log_softmax(logits.float(), dim=-1).cpu().numpy()
        part = scores[left : left + wanted]
        if len(part) < wanted:
            filler = np.full((wanted - len(part), scores.shape[1]), -20.0, dtype=np.float32)
            filler[:, BLANK] = 0
            part = np.concatenate([part, filler])
        parts.append(part)
        on_progress((i + 1) / total)
    return np.concatenate(parts).astype(np.float32)


def viterbi(scores: np.ndarray, tokens: list[int]) -> tuple[np.ndarray, np.ndarray]:
    """Đường đi CTC tốt nhất. Trả về khung đầu và khung cuối của từng ký tự."""
    frames, count = len(scores), len(tokens)
    states = np.full(2 * count + 1, BLANK)
    states[1::2] = tokens
    if frames < count:
        raise ValueError("Lời dài hơn bản nhạc.")
    # Chỉ được nhảy qua khoảng trống khi hai ký tự kề nhau khác nhau.
    skip = np.zeros(len(states), dtype=bool)
    skip[3::2] = states[3::2] != states[1:-2:2]
    best = np.full(len(states), -np.inf)
    best[0], best[1] = scores[0, states[0]], scores[0, states[1]]
    back = np.zeros((frames, len(states)), dtype=np.uint8)
    for t in range(1, frames):
        one = np.concatenate([[-np.inf], best[:-1]])
        two = np.where(skip, np.concatenate([[-np.inf, -np.inf], best[:-2]]), -np.inf)
        options = np.stack([best, one, two])
        choice = np.argmax(options, axis=0)
        back[t] = choice
        best = options[choice, np.arange(len(states))] + scores[t, states]
    state = len(states) - 1 if best[-1] >= best[-2] else len(states) - 2
    first, last = np.zeros(count, dtype=int), np.full(count, -1)
    for t in range(frames - 1, -1, -1):
        if state % 2:
            token = state // 2
            first[token] = t
            if last[token] < 0:
                last[token] = t
        state -= int(back[t, state])
    return first, last


def align(lines: list[str], scores: np.ndarray, loudness: np.ndarray | None = None) -> list[dict]:
    """Gán thời gian cho từng từ. `loudness` là RMS giọng hát mỗi 20 ms."""
    vocab = vocabulary()
    tokens: list[int] = []
    spans: list[tuple[int, int] | None] = []
    flat = [word for line in lines for word in line.split()]
    for word in flat:
        said = spoken(word)
        if not said:
            spans.append(None)
            continue
        if tokens:
            tokens.append(SPACE)
        begin = len(tokens)
        tokens += [SPACE if c == " " else vocab[c] for c in said]
        spans.append((begin, len(tokens)))
    if not tokens:
        return []
    first, last = viterbi(scores, tokens)
    probability = np.exp(scores)

    timed: list[dict | None] = []
    for word, span in zip(flat, spans):
        if span is None:
            timed.append(None)
            continue
        begin, end = span
        picks = [probability[first[i] : last[i] + 1, tokens[i]].max() for i in range(begin, end)]
        timed.append({
            "text": word, "start": first[begin] * FRAME, "end": (last[end - 1] + 1) * FRAME,
            "confidence": float(np.mean(picks)),
        })
    _fill_gaps(flat, timed)
    _extend_ends(timed, loudness)

    result, cursor = [], 0
    for line in lines:
        size = len(line.split())
        result.append(make_line(timed[cursor : cursor + size]))
        cursor += size
    return result


def _fill_gaps(flat: list[str], timed: list[dict | None]) -> None:
    """Từ không đọc được (dấu, ký hiệu) dùng luôn mốc của từ bên cạnh."""
    for i, item in enumerate(timed):
        if item is None:
            previous = timed[i - 1]["end"] if i else None
            following = next((x["start"] for x in timed[i:] if x), previous)
            point = previous if previous is not None else following
            timed[i] = {"text": flat[i], "start": point, "end": point, "confidence": 1.0}


def _extend_ends(timed: list[dict], loudness: np.ndarray | None) -> None:
    """CTC thường cắt sớm nốt ngân, nên kéo dài từ tới khi giọng tắt hoặc từ sau bắt đầu."""
    if loudness is not None and len(loudness):
        gate = max(0.004, float(np.percentile(loudness, 90)) * 0.12)
    for i, item in enumerate(timed):
        limit = timed[i + 1]["start"] if i + 1 < len(timed) else item["end"] + 4
        end = item["end"]
        if loudness is None or not len(loudness):
            end = min(limit, end + 0.2)
        else:
            frame = int(end / FRAME)
            while frame < len(loudness) and frame * FRAME < min(limit, end + 6) and loudness[frame] > gate:
                frame += 1
            end = max(end, min(limit, frame * FRAME))
        if 0 < limit - end < 0.12:
            end = limit
        item["end"] = max(end, item["start"])


def make_line(words: list[dict]) -> dict:
    words = [
        {"text": w["text"], "start": round(float(w["start"]), 3), "end": round(float(w["end"]), 3),
         "confidence": round(float(w["confidence"]), 3)}
        for w in words
    ]
    return {"start": words[0]["start"], "end": words[-1]["end"], "words": words}


def transcribe(scores: np.ndarray, loudness: np.ndarray | None = None) -> list[dict]:
    """Nghe ra lời khi không tìm được lời có sẵn."""
    names = {index: char for char, index in vocabulary().items()}
    best = scores.argmax(axis=1)
    probability = np.exp(scores[np.arange(len(scores)), best])
    words: list[dict] = []
    current: dict | None = None
    previous = BLANK
    for t, token in enumerate(best):
        if token == SPACE:
            current = None
        elif token != BLANK and len(names[token]) == 1:
            if current is None:
                current = {"text": "", "start": t * FRAME, "end": 0.0, "picks": []}
                words.append(current)
            if token != previous:
                current["text"] += names[token]
            current["end"] = (t + 1) * FRAME
            current["picks"].append(probability[t])
        previous = token
    for word in words:
        word["confidence"] = float(np.mean(word.pop("picks")))
    raw_ends = [word["end"] for word in words]
    _extend_ends(words, loudness)

    lines, line = [], []
    for i, word in enumerate(words):
        line.append(word)
        gap = words[i + 1]["start"] - raw_ends[i] if i + 1 < len(words) else 99
        if gap > 0.9 or (len(line) >= 5 and gap > 0.45) or len(line) >= 10:
            line[0]["text"] = line[0]["text"].capitalize()
            lines.append(make_line(line))
            line = []
    return lines
