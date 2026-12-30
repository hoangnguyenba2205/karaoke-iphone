"""Máy chủ nhỏ trong mạng nhà: nhận link từ iPhone, trả về gói bài hát."""
from __future__ import annotations

import io
import logging
import os
import secrets
import shutil
import socket
import tempfile
import threading
import webbrowser
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from pathlib import Path
from urllib.parse import quote

import segno
import uvicorn
from fastapi import Depends, FastAPI, File, Form, Header, HTTPException, Query, UploadFile
from fastapi.responses import FileResponse, Response
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, Field

from . import bundle, pipeline, takes, youtube
from .jobs import Library
from .models import ModelStore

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


class SongRequest(BaseModel):
    title: str = Field(min_length=1, max_length=200)
    artist: str = Field("", max_length=200)


class SongSettings(BaseModel):
    key: int = Field(0, ge=-7, le=7)
    guideVolume: float = Field(0, ge=0, le=1)
    lyricOffset: float = Field(0, ge=-5, le=5)


class Mix(BaseModel):
    voice: float = Field(1, ge=0, le=1)
    music: float = Field(0.7, ge=0, le=1)
    reverb: float = Field(0.25, ge=0, le=1)
    voiceOffset: float = Field(0, ge=-2, le=2)


class Desktop:
    """Những việc chỉ có khi chạy trong app Windows; chạy trên trình duyệt thì để trống."""

    show: Callable[[], None] | None = None
    autostart: Callable[[bool | None], bool] | None = None
    reveal: Callable[[Path], None] | None = None


@contextmanager
def received(file: UploadFile) -> Iterator[Path]:
    if (file.size or 0) > MAX_UPLOAD:
        raise HTTPException(413, "File lớn hơn 300 MB.")
    with tempfile.TemporaryDirectory(prefix="karaoke-") as folder:
        target = Path(folder) / "recording.wav"
        with target.open("wb") as out:
            shutil.copyfileobj(file.file, out)
        yield target


def create_app(library: Library, token: str, address: str, desktop: Desktop | None = None) -> FastAPI:
    desktop = desktop or Desktop()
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
        with library.busy:
            try:
                return pipeline.realign(folder, body.text)
            except ValueError as error:
                raise HTTPException(422, str(error)) from error

    @app.get("/api/songs/{song_id}/files/{name}", dependencies=guard)
    def song_file(song_id: str, name: str) -> FileResponse:
        if name not in bundle.FILES:
            raise HTTPException(404, "Không có file này.")
        return FileResponse(song_folder(song_id) / name)

    @app.patch("/api/songs/{song_id}", dependencies=guard)
    def rename(song_id: str, body: SongRequest) -> dict:
        folder = song_folder(song_id)
        manifest = bundle.read_json(folder / "manifest.json")
        manifest.update(title=body.title.strip() or manifest["title"], artist=body.artist.strip())
        bundle.write_json(folder / "manifest.json", manifest)
        bundle.pack(folder, folder / "song.karaoke")
        return manifest

    @app.delete("/api/songs/{song_id}", dependencies=guard, status_code=204)
    def delete_song(song_id: str) -> None:
        song_folder(song_id)
        library.delete(song_id)

    @app.delete("/api/jobs/{job_id}", dependencies=guard, status_code=204)
    def dismiss(job_id: str) -> None:
        library.dismiss(job_id)

    # --- hát trên máy tính ---
    @app.get("/api/songs/{song_id}/settings", dependencies=guard)
    def read_settings(song_id: str) -> SongSettings:
        path = song_folder(song_id) / "settings.json"
        return SongSettings(**bundle.read_json(path)) if path.exists() else SongSettings()

    @app.put("/api/songs/{song_id}/settings", dependencies=guard)
    def write_settings(song_id: str, body: SongSettings) -> SongSettings:
        bundle.write_json(song_folder(song_id) / "settings.json", body.model_dump())
        return body

    @app.post("/api/latency", dependencies=guard)
    def latency(file: UploadFile = File()) -> dict:
        with received(file) as recording:
            return takes.analyze(recording)

    @app.get("/api/songs/{song_id}/takes", dependencies=guard)
    def list_takes(song_id: str) -> list[dict]:
        return takes.listing(song_folder(song_id))

    @app.post("/api/songs/{song_id}/takes", dependencies=guard)
    def add_take(
        song_id: str, file: UploadFile = File(), key: int = Form(ge=-7, le=7), song_start: float = Form(),
        fallback_delay: float = Form(ge=0, le=2), clean: bool = Form(True),
    ) -> dict:
        folder = song_folder(song_id)
        with received(file) as recording, library.busy:
            return takes.create(
                folder, recording, key=key, song_start=song_start, fallback_delay=fallback_delay, clean=clean)

    def take_folder(song_id: str, take_id: str) -> Path:
        folder = takes.folder_of(song_folder(song_id), take_id)
        if folder is None:
            raise HTTPException(404, "Không tìm thấy bản thu.")
        return folder

    @app.get("/api/songs/{song_id}/takes/{take_id}/{kind}.m4a", dependencies=guard)
    def take_audio(song_id: str, take_id: str, kind: str) -> FileResponse:
        path = take_folder(song_id, take_id) / f"{kind}-0.m4a"
        if kind not in {"voice", "raw"} or not path.exists():
            raise HTTPException(404, "Không có file này.")
        return FileResponse(path)

    @app.put("/api/songs/{song_id}/takes/{take_id}/mix", dependencies=guard)
    def save_mix(song_id: str, take_id: str, body: Mix) -> dict:
        path = take_folder(song_id, take_id) / "take.json"
        take = {**bundle.read_json(path), "mix": body.model_dump()}
        bundle.write_json(path, take)
        return take

    @app.delete("/api/songs/{song_id}/takes/{take_id}", dependencies=guard, status_code=204)
    def delete_take(song_id: str, take_id: str) -> None:
        pipeline.discard(take_folder(song_id, take_id))

    @app.post("/api/songs/{song_id}/export", dependencies=guard)
    def export(song_id: str, file: UploadFile = File()) -> dict:
        title = bundle.read_json(song_folder(song_id) / "manifest.json")["title"]
        with received(file) as mixed:
            target = takes.export(mixed, title)
        if desktop.reveal:
            desktop.reveal(target)
        return {"path": str(target)}

    # --- trạng thái app ---
    @app.get("/api/app", dependencies=guard)
    def app_state() -> dict:
        return {
            "models": library.models.public() if library.models else {"status": "ready", "progress": 1},
            "autostart": desktop.autostart(None) if desktop.autostart else None,
        }

    @app.post("/api/app/models", dependencies=guard, status_code=202)
    def fetch_models() -> None:
        if library.models:
            library.models.start()

    @app.put("/api/app/autostart", dependencies=guard)
    def set_autostart(enabled: bool) -> bool:
        if not desktop.autostart:
            raise HTTPException(404, "Chỉ có trong app Windows.")
        return desktop.autostart(enabled)

    @app.post("/api/app/show", dependencies=guard, status_code=204)
    def show() -> None:
        if desktop.show:
            desktop.show()

    app.mount("/", StaticFiles(directory=Path(__file__).parent / "static", html=True))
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


def data_folder() -> Path:
    default = Path(os.environ.get("LOCALAPPDATA") or Path.home()) / "KaraokeStudio"
    root = Path(os.environ.get("KARAOKE_HOME") or default)
    root.mkdir(parents=True, exist_ok=True)
    return root


def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(message)s")
    root = data_folder()
    token = load_token(root)
    address = f"http://{local_address()}:{PORT}"
    page = f"http://127.0.0.1:{PORT}/#{token}"
    print(f"\n  Karaoke Studio đang chạy.\n  Trang điều khiển: {page}\n  Đóng cửa sổ này để tắt.\n")
    if not os.environ.get("KARAOKE_NO_BROWSER"):
        threading.Timer(1.5, webbrowser.open, args=[page]).start()
    # Tắt nhật ký truy cập để mã ghép nối không bị ghi ra màn hình.
    store = ModelStore()
    store.start()
    uvicorn.run(create_app(Library(root, models_store=store), token, address), host="0.0.0.0", port=PORT, access_log=False)


if __name__ == "__main__":
    main()
