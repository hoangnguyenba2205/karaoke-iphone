"""Tìm lời có sẵn và chọn lời đúng bài bằng cách so với phần máy nghe được."""
from __future__ import annotations

import json
import re
import urllib.parse
import urllib.request
from dataclasses import dataclass
from difflib import SequenceMatcher

from .text import parse_lyrics, spoken, words_of

LRCLIB = "https://lrclib.net/api/search?"
MIN_MATCH = 0.45
_NOISE = re.compile(
    r"\b(official|music|video|mv|m/v|audio|lyrics?|lyric video|karaoke|beat|gốc|tone|nam|nữ|hd|4k|full|"
    r"visualizer|remastered|live|performance|dễ hát|chuẩn)\b", re.I)
_TIME = re.compile(r"\[(\d{1,3}):(\d{2}(?:\.\d{1,3})?)\]")


@dataclass
class Candidate:
    lines: list[str]
    source: str
    synced: str = ""
    duration: float = 0


def clean_title(title: str) -> str:
    title = re.sub(r"[\[(【][^\])】]*[\])】]", " ", title)
    title = re.split(r"\s[|｜]\s?|//", title)[0]
    stripped = " ".join(_NOISE.sub(" ", title).split()).strip(" -–|")
    return stripped or title.strip()


def guess_names(title: str, channel: str, has_track_info: bool) -> tuple[str, str]:
    """Đoán (tên bài, ca sĩ). Người dùng sửa lại được trong app."""
    if has_track_info:
        return title, channel
    parts = [p.strip() for p in re.split(r"\s+[-–]\s+", clean_title(title)) if p.strip()]
    channel = re.sub(r"\s*(-\s*Topic|Official|VEVO)\s*$", "", channel, flags=re.I).strip()
    if len(parts) >= 2:
        if channel and _same(parts[0], channel):
            return parts[1], parts[0]
        return parts[0], parts[1]
    return parts[0] if parts else title, channel


def _same(a: str, b: str) -> bool:
    x, y = spoken(a).replace(" ", ""), spoken(b).replace(" ", "")
    return bool(x) and bool(y) and (x in y or y in x)


def search(title: str, artist: str) -> list[Candidate]:
    found: dict[int, Candidate] = {}
    for query in (f"{title} {artist}".strip(), title):
        request = urllib.request.Request(
            LRCLIB + urllib.parse.urlencode({"q": query}), headers={"User-Agent": "KaraokeStudio/0.1"})
        try:
            with urllib.request.urlopen(request, timeout=20) as response:
                items = json.load(response)
        except (OSError, ValueError):
            continue
        for item in items[:12]:
            lines = parse_lyrics(item.get("plainLyrics") or item.get("syncedLyrics") or "")
            if lines and _same(item.get("trackName") or "", title):
                found[item["id"]] = Candidate(
                    lines, "lrclib", item.get("syncedLyrics") or "", float(item.get("duration") or 0))
        if found:
            break
    return list(found.values())


def similarity(lines: list[str], heard: list[str]) -> float:
    """Mức giống nhau giữa một bản lời và phần máy nghe được, từ 0 đến 1."""
    return SequenceMatcher(None, words_of(lines), words_of(heard), autojunk=False).ratio()


def choose(candidates: list[Candidate], heard: list[str]) -> Candidate | None:
    scored = [(similarity(c.lines, heard), i) for i, c in enumerate(candidates)]
    if not scored:
        return None
    best, index = max(scored, key=lambda s: (s[0], -s[1]))
    return candidates[index] if best >= MIN_MATCH else None


def estimated(lines: list[str], duration: float, synced: str = "") -> list[dict]:
    """Chia thời gian ước lượng khi bản nhạc không có giọng để khớp."""
    from .align import make_line

    marks = []
    for raw in synced.splitlines():
        stamp = _TIME.match(raw.strip())
        if stamp:
            text = parse_lyrics(raw)
            marks.append((int(stamp[1]) * 60 + float(stamp[2]), text[0] if text else ""))
    if marks:
        timed = [(start, text, marks[i + 1][0] if i + 1 < len(marks) else start + 5)
                 for i, (start, text) in enumerate(marks) if text]
    else:
        begin, step = duration * 0.1, duration * 0.8 / max(1, len(lines))
        timed = [(begin + i * step, line, begin + (i + 1) * step) for i, line in enumerate(lines)]
    result = []
    for start, text, stop in timed:
        words = text.split()
        sizes = [len(word) + 1 for word in words]
        length = min((stop - start) * 0.92, len(words) * 0.7)
        cursor, items = start, []
        for word, size in zip(words, sizes):
            end = cursor + length * size / sum(sizes)
            items.append({"text": word, "start": cursor, "end": end, "confidence": 0})
            cursor = end
        result.append(make_line(items))
    return result
