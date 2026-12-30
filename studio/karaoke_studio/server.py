"""Máy chủ nhỏ trong mạng nhà: nhận link từ iPhone, trả về gói bài hát."""
from __future__ import annotations

import io
import logging
import os
import secrets
import shutil
import socket
import threading
import webbrowser
from pathlib import Path
from urllib.parse import quote

import segno
import uvicorn
from fastapi import Depends, FastAPI, File, Form, Header, HTTPException, Query, UploadFile
from fastapi.responses import FileResponse, HTMLResponse, Response
from pydantic import BaseModel, Field

from . import pipeline, youtube
from .jobs import Library

PORT = 8765
MAX_UPLOAD = 300 * 1024 * 1024
AUDIO_TYPES = {".mp3", ".m4a", ".wav", ".flac", ".aac", ".ogg", ".opus", ".mp4", ".webm"}


class LinkRequest(BaseModel):
    url: str = Field(max_length=500)
    title: str = Field("", max_length=200)
    artist: str = Field("", max_length=200)
    lyrics: str = Field("", max_length=20000)


class LyricsRequest(BaseModel):
    text: str = Field(max_length=20000)


def create_app(library: Library, token: str, address: str) -> FastAPI:
    app = FastAPI(title="Karaoke Studio", docs_url=None, redoc_url=None, openapi_url=None)

    def check(authorization: str = Header(""), key: str = Query("")) -> None:
        given = authorization.removeprefix("Bearer ").strip() or key
        if not secrets.compare_digest(given.encode(), token.encode()):
            raise HTTPException(401, "Chưa ghép nối với máy tính này.")

    guard = [Depends(check)]

    def song_folder(song_id: str) -> Path:
        folder = library.folder(song_id)
        if folder is None:
            raise HTTPException(404, "Không tìm thấy bài hát.")
        return folder

    @app.get("/", response_class=HTMLResponse)
    def page() -> str:
        return (Path(__file__).parent / "page.html").read_text(encoding="utf-8")

    @app.get("/api/pair.svg", dependencies=guard)
    def pair() -> Response:
        link = f"karaoke://pair?url={quote(address, safe='')}&token={token}"
        buffer = io.BytesIO()
        segno.make(link, error="m").save(buffer, kind="svg", scale=6, border=2)
        return Response(buffer.getvalue(), media_type="image/svg+xml", headers={"Cache-Control": "no-store"})

    @app.get("/api/health", dependencies=guard)
    def health() -> dict:
        return {"name": socket.gethostname(), "version": 1, "address": address}

    @app.get("/api/jobs", dependencies=guard)
    def jobs() -> list[dict]:
        return library.jobs()

    @app.get("/api/jobs/{job_id}", dependencies=guard)
    def job(job_id: str) -> dict:
        found = library.job(job_id)
        if found is None:
            raise HTTPException(404, "Không tìm thấy lượt xử lý này.")
        return found.public()

    @app.post("/api/jobs", dependencies=guard, status_code=202)
    def add_link(body: LinkRequest) -> dict:
        try:
            video = youtube.video_id(body.url)
        except youtube.YouTubeError as error:
            raise HTTPException(422, str(error)) from error
        song_id, _ = library.workspace()
        return library.submit(
            body.title or f"youtu.be/{video}", song_id, video=video, title=body.title.strip(),
            artist=body.artist.strip(), lyrics_text=body.lyrics).public()

    @app.post("/api/jobs/upload", dependencies=guard, status_code=202)
    def add_file(
        file: UploadFile = File(), title: str = Form("", max_length=200),
        artist: str = Form("", max_length=200), lyrics: str = Form("", max_length=20000),
    ) -> dict:
        name = Path(file.filename or "bai-hat")
        if name.suffix.lower() not in AUDIO_TYPES:
            raise HTTPException(422, "Chưa hỗ trợ loại file này. Hãy dùng MP3, M4A, WAV hoặc FLAC.")
        if (file.size or 0) > MAX_UPLOAD:
            raise HTTPException(413, "File lớn hơn 300 MB.")
        song_id, folder = library.workspace()
        target = folder / f"source{name.suffix.lower()}"
        with target.open("wb") as out:
            shutil.copyfileobj(file.file, out)
        label = title.strip() or name.stem
        return library.submit(label, song_id, upload=target, title=label, artist=artist.strip(), lyrics_text=lyrics).public()

    @app.get("/api/songs", dependencies=guard)
    def songs() -> list[dict]:
        return library.songs()

    @app.get("/api/songs/{song_id}/bundle", dependencies=guard)
    def download(song_id: str) -> FileResponse:
        return FileResponse(song_folder(song_id) / "song.karaoke", media_type="application/octet-stream")

    @app.post("/api/songs/{song_id}/align", dependencies=guard)
    def realign(song_id: str, body: LyricsRequest) -> dict:
        folder = song_folder(song_id)
        with library.align_lock:
            try:
                return pipeline.realign(folder, body.text)
            except ValueError as error:
                raise HTTPException(422, str(error)) from error

    return app


def local_address() -> str:
    """Địa chỉ của máy trong mạng nhà. Lệnh connect của UDP không gửi gói tin nào."""
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
        try:
            probe.connect(("192.168.1.1", 9))
            return probe.getsockname()[0]
        except OSError:
            return "127.0.0.1"


def load_token(root: Path) -> str:
    path = root / "token.txt"
    if path.exists() and (token := path.read_text(encoding="utf-8").strip()):
        return token
    token = secrets.token_urlsafe(18)
    path.write_text(token, encoding="utf-8")
    return token


def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(message)s")
    default = Path(os.environ.get("LOCALAPPDATA") or Path.home()) / "KaraokeStudio"
    root = Path(os.environ.get("KARAOKE_HOME") or default)
    root.mkdir(parents=True, exist_ok=True)
    token = load_token(root)
    address = f"http://{local_address()}:{PORT}"
    page = f"http://127.0.0.1:{PORT}/#{token}"
    print(f"\n  Karaoke Studio đang chạy.\n  Trang điều khiển: {page}\n  Đóng cửa sổ này để tắt.\n")
    if not os.environ.get("KARAOKE_NO_BROWSER"):
        threading.Timer(1.5, webbrowser.open, args=[page]).start()
    # Tắt nhật ký truy cập để mã ghép nối không bị ghi ra màn hình.
    uvicorn.run(create_app(Library(root), token, address), host="0.0.0.0", port=PORT, access_log=False)


if __name__ == "__main__":
    main()
