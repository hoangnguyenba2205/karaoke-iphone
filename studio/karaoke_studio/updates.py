"""Giữ yt-dlp luôn mới. YouTube thay đổi thường xuyên nên bản đóng gói cũ sẽ sớm hỏng."""
from __future__ import annotations

import hashlib
import io
import json
import logging
import re
import shutil
import sys
import urllib.request
import zipfile
from pathlib import Path

log = logging.getLogger("karaoke_studio")


def _version_key(name: str) -> tuple[int, ...]:
    return tuple(int(part) for part in re.findall(r"\d+", name))


def activate(root: Path, bundled: Path | None) -> str:
    """Ưu tiên bản đã tải về nếu mới hơn bản đi kèm app. Phải gọi trước khi import yt_dlp."""
    choices = [p for p in (root / "yt-dlp").glob("*") if p.is_dir() and not p.name.endswith(".tmp")]
    if bundled and bundled.is_dir():
        choices += [p for p in bundled.iterdir() if p.is_dir()]
    if not choices:
        return ""
    best = max(choices, key=lambda p: _version_key(p.name))
    sys.path.insert(0, str(best))
    return best.name


def _json(url: str) -> dict:
    with urllib.request.urlopen(url, timeout=30) as response:
        return json.load(response)


def _wheel(info: dict) -> bytes:
    entry = next(f for f in info["urls"] if f["packagetype"] == "bdist_wheel" and f["filename"].endswith("-none-any.whl"))
    with urllib.request.urlopen(entry["url"], timeout=60) as response:
        data = response.read()
    if hashlib.sha256(data).hexdigest() != entry["digests"]["sha256"]:
        raise ValueError("File tải về không khớp mã kiểm tra.")
    return data


def refresh(root: Path, current: str) -> str | None:
    """Tải bản mới nhất, dùng từ lần mở app sau. Trả về số phiên bản nếu có bản mới."""
    try:
        info = _json("https://pypi.org/pypi/yt-dlp/json")
        version = info["info"]["version"]
        if _version_key(version) <= _version_key(current):
            return None
        pinned = next(
            (m[1] for r in info["info"]["requires_dist"] or [] if (m := re.match(r"yt-dlp-ejs==([\d.]+)", r))), None)
        wheels = [_wheel(info)]
        if pinned:
            wheels.append(_wheel(_json(f"https://pypi.org/pypi/yt-dlp-ejs/{pinned}/json")))
        target = root / "yt-dlp" / version
        staging = target.with_name(version + ".tmp")
        shutil.rmtree(staging, ignore_errors=True)
        for wheel in wheels:
            zipfile.ZipFile(io.BytesIO(wheel)).extractall(staging)
        staging.rename(target)
        for old in target.parent.iterdir():
            if old.name not in {version, current}:
                shutil.rmtree(old, ignore_errors=True)
        log.info("Đã tải yt-dlp %s, dùng từ lần mở sau", version)
        return version
    except (OSError, ValueError, StopIteration, KeyError, zipfile.BadZipFile) as error:
        log.warning("Chưa cập nhật được yt-dlp: %s", error)
        return None
