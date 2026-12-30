"""Lấy âm thanh từ một video YouTube bằng yt-dlp."""
from __future__ import annotations

import json
import re
import sys
from collections.abc import Callable
from pathlib import Path
from urllib.parse import parse_qs, urlparse

import imageio_ffmpeg

MAX_SECONDS = 15 * 60
_ID = re.compile(r"^[A-Za-z0-9_-]{11}$")


class YouTubeError(RuntimeError):
    pass


def video_id(url: str) -> str:
    """Rút mã video. Chỉ nhận link YouTube, nên máy tính không bao giờ mở link lạ."""
    parts = urlparse(url.strip() if "://" in url else "https://" + url.strip())
    host = (parts.hostname or "").lower()
    path = [p for p in parts.path.split("/") if p]
    found = ""
    if host == "youtu.be" and path:
        found = path[0]
    elif host in {"youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com"}:
        if path[:1] == ["watch"]:
            found = parse_qs(parts.query).get("v", [""])[0]
        elif len(path) >= 2 and path[0] in {"shorts", "live", "embed"}:
            found = path[1]
    if not _ID.match(found):
        raise YouTubeError("Đây không phải link một video YouTube.")
    return found


def _deno() -> dict:
    """YouTube cần một trình chạy JavaScript; dùng bản deno cài kèm."""
    if hasattr(sys, "_MEIPASS"):
        return {"path": str(Path(sys._MEIPASS) / "bin" / "deno.exe")}
    try:
        import deno

        return {"path": str(deno.find_deno_bin())}
    except (ImportError, FileNotFoundError):
        return {}


def download(video: str, folder: Path, on_progress: Callable[[float], None]) -> tuple[Path, dict]:
    from yt_dlp import YoutubeDL
    from yt_dlp.utils import DownloadError

    def hook(status: dict) -> None:
        total = status.get("total_bytes") or status.get("total_bytes_estimate")
        if status.get("status") == "downloading" and total:
            on_progress(status.get("downloaded_bytes", 0) / total)

    options = {
        "format": "bestaudio/best", "outtmpl": str(folder / "source.%(ext)s"), "noplaylist": True,
        "quiet": True, "no_warnings": True, "noprogress": True, "progress_hooks": [hook],
        "ffmpeg_location": imageio_ffmpeg.get_ffmpeg_exe(), "js_runtimes": {"deno": _deno()},
    }
    try:
        with YoutubeDL(options) as client:
            info = client.extract_info(f"https://www.youtube.com/watch?v={video}", download=False)
            if (info.get("duration") or 0) > MAX_SECONDS:
                raise YouTubeError("Video dài hơn 15 phút. Hãy chọn link của riêng một bài.")
            if info.get("is_live"):
                raise YouTubeError("Không tạo được từ video đang phát trực tiếp.")
            client.process_ie_result(info, download=True)
            captions = _captions(client, info)
    except DownloadError as error:
        raise YouTubeError(f"YouTube không cho tải video này: {str(error)[-200:]}") from error
    files = [p for p in folder.glob("source.*") if p.suffix != ".part"]
    if not files:
        raise YouTubeError("Tải xong nhưng không thấy file âm thanh.")
    return files[0], {
        "title": info.get("track") or info.get("title") or "",
        "artist": info.get("artist") or info.get("channel") or "",
        "has_track_info": bool(info.get("track") and info.get("artist")),
        "duration": float(info.get("duration") or 0),
        "captions": captions,
    }


def _captions(client, info: dict) -> str:
    """Phụ đề do người đăng tự gõ. Không dùng phụ đề tự động vì hay sai với bài hát."""
    for language, formats in (info.get("subtitles") or {}).items():
        if language.split("-")[0] != "vi":
            continue
        source = next((f for f in formats if f.get("ext") == "json3"), None)
        if not source:
            continue
        try:
            events = json.loads(client.urlopen(source["url"]).read()).get("events", [])
        except Exception:  # phụ đề chỉ là nguồn phụ, thiếu cũng không sao
            return ""
        return "\n".join("".join(s.get("utf8", "") for s in e.get("segs", [])) for e in events)
    return ""
