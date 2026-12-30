"""Chuẩn hoá lời bài hát sang bộ ký tự mà mô hình khớp lời hiểu."""
from __future__ import annotations

import re
import unicodedata

_DIGITS = ["không", "một", "hai", "ba", "bốn", "năm", "sáu", "bảy", "tám", "chín"]
_ALLOWED = set(
    "abcdefghijklmnopqrstuvwxyzàáâãèéêìíòóôõùúýăđĩũơưạảấầẩẫậắằẳẵặẹẻẽếềểễệỉịọỏốồổỗộớờởỡợụủứừửữựỳỵỷỹ"
)
_TAG = re.compile(r"^\s*[\[(](?:verse|chorus|bridge|intro|outro|hook|pre-?chorus|rap|điệp khúc|đk|ver)\b.*?[\])]\s*:?\s*$", re.I)
_LRC_TIME = re.compile(r"\[\d{1,3}:\d{2}(?:[.:]\d{1,3})?\]|<\d{1,3}:\d{2}(?:[.:]\d{1,3})?>")
_LRC_META = re.compile(r"^\s*\[[a-z]+:.*\]\s*$", re.I)


def read_number(value: int) -> str:
    """Đọc số 0–9999 thành chữ; số lớn hơn thì đọc từng chữ số."""
    if value > 9999:
        return " ".join(_DIGITS[int(d)] for d in str(value))
    if value >= 1000:
        rest = value % 1000
        head = f"{_DIGITS[value // 1000]} nghìn"
        if rest == 0:
            return head
        if rest < 100:
            tail = f"không trăm {'lẻ ' if rest < 10 else ''}{read_number(rest)}"
        else:
            tail = read_number(rest)
        return f"{head} {tail}"
    if value >= 100:
        rest = value % 100
        head = f"{_DIGITS[value // 100]} trăm"
        if rest == 0:
            return head
        return f"{head} {'lẻ ' if rest < 10 else ''}{read_number(rest)}"
    if value < 10:
        return _DIGITS[value]
    tens, unit = divmod(value, 10)
    head = "mười" if tens == 1 else f"{_DIGITS[tens]} mươi"
    if unit == 0:
        return head
    if unit == 5:
        return f"{head} lăm"
    if unit == 1 and tens > 1:
        return f"{head} mốt"
    return f"{head} {_DIGITS[unit]}"


def spoken(word: str) -> str:
    """Dạng đọc của một từ, chỉ gồm ký tự mô hình biết; rỗng nếu không đọc được."""
    text = unicodedata.normalize("NFC", word).lower()
    text = re.sub(r"\d+", lambda m: f" {read_number(int(m.group()))} ", text)
    out = []
    for char in text:
        if char in _ALLOWED:
            out.append(char)
        elif char.isspace():
            out.append(" ")
        else:
            base = unicodedata.normalize("NFD", char)[0]
            if base in _ALLOWED:
                out.append(base)
    return " ".join("".join(out).split())


def parse_lyrics(raw: str) -> list[str]:
    """Tách lời thành từng dòng, bỏ mốc thời gian LRC và nhãn như [Chorus]."""
    lines = []
    for line in unicodedata.normalize("NFC", raw).replace("\r", "").split("\n"):
        if _LRC_META.match(line) or _TAG.match(line):
            continue
        line = " ".join(_LRC_TIME.sub(" ", line).replace("♪", " ").split())
        if any(spoken(word) for word in line.split()):
            lines.append(line)
    return lines


def words_of(lines: list[str]) -> list[str]:
    return [s for line in lines for word in line.split() for s in spoken(word).split()]
