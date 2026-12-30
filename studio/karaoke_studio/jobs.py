"""Hàng đợi xử lý: mỗi lúc một bài để không làm máy tính quá tải."""
from __future__ import annotations

import logging
import queue
import threading
import time
import uuid
from collections.abc import Callable
from dataclasses import asdict, dataclass, field
from pathlib import Path

from . import audio, bundle, models, pipeline, youtube

log = logging.getLogger("karaoke_studio")
# Tỉ trọng thời gian của từng bước, để thanh tiến độ chạy đều.
_WEIGHTS = {"download": (0, 0.1), "separate": (0.1, 0.5), "lyrics": (0.6, 0.35), "package": (0.95, 0.05)}


@dataclass
class Job:
    id: str
    label: str
    stage: str = "queued"
    progress: float = 0
    status: str = "queued"  # queued, running, done, failed
    error: str = ""
    song_id: str = ""
    created: float = field(default_factory=time.time)
    options: dict = field(default_factory=dict)

    def public(self) -> dict:
        data = asdict(self)
        del data["options"]
        return {**{k: v for k, v in data.items() if k != "song_id"}, "songId": self.song_id}


class Library:
    def __init__(
        self, root: Path, create: Callable[..., dict] = pipeline.create, models_store: models.ModelStore | None = None,
    ) -> None:
        self.songs_root = root / "songs"
        self.work_root = root / "work"
        self.songs_root.mkdir(parents=True, exist_ok=True)
        self.work_root.mkdir(parents=True, exist_ok=True)
        for leftover in self.work_root.iterdir():
            pipeline.discard(leftover)
        self._create = create
        self.models = models_store
        self._jobs: dict[str, Job] = {}
        self._queue: queue.Queue[Job] = queue.Queue()
        # Tách giọng và khớp lời dùng gần hết máy, nên mỗi lúc chỉ làm một việc.
        self.busy = threading.Lock()
        threading.Thread(target=self._work, daemon=True).start()

    # --- bài hát ---
    def folder(self, song_id: str) -> Path | None:
        if not song_id.isalnum():
            return None
        folder = self.songs_root / song_id
        return folder if (folder / "manifest.json").exists() else None

    def songs(self) -> list[dict]:
        found = [bundle.read_json(path) for path in self.songs_root.glob("*/manifest.json")]
        return sorted(found, key=lambda m: -m["createdAt"])

    def delete(self, song_id: str) -> None:
        folder = self.folder(song_id)
        if folder:
            pipeline.discard(folder)

    # --- hàng đợi ---
    def jobs(self) -> list[dict]:
        return [job.public() for job in sorted(self._jobs.values(), key=lambda j: -j.created)]

    def job(self, job_id: str) -> Job | None:
        return self._jobs.get(job_id)

    def dismiss(self, job_id: str) -> None:
        job = self._jobs.get(job_id)
        if job and job.status in {"done", "failed"}:
            del self._jobs[job_id]

    def workspace(self) -> tuple[str, Path]:
        song_id = uuid.uuid4().hex
        folder = self.work_root / song_id
        folder.mkdir()
        return song_id, folder

    def submit(self, label: str, song_id: str, **options) -> Job:
        video = options.get("video")
        if video:
            for job in list(self._jobs.values()):
                if job.options.get("video") == video and job.status in {"queued", "running"}:
                    pipeline.discard(self.work_root / song_id)
                    return job
        job = Job(id=uuid.uuid4().hex, label=label, song_id=song_id, options=options)
        self._jobs[job.id] = job
        self._queue.put(job)
        return job

    def _work(self) -> None:
        while True:
            job = self._queue.get()
            folder = self.work_root / job.song_id
            job.status = "running"

            def progress(stage: str, value: float, job: Job = job) -> None:
                begin, share = _WEIGHTS[stage]
                job.stage, job.progress = stage, round(begin + share * min(1.0, value), 3)

            try:
                if self.models:
                    self.models.ensure()
                with self.busy:
                    manifest = self._create(folder, job.song_id, progress, **job.options)
                folder.rename(self.songs_root / job.song_id)
                job.label, job.progress, job.stage, job.status = manifest["title"], 1.0, "done", "done"
            except (youtube.YouTubeError, audio.AudioError, models.ModelError) as error:
                job.error, job.status = str(error), "failed"
            except Exception as error:  # một bài hỏng không được làm dừng hàng đợi
                log.exception("Lỗi khi tạo bài %s", job.label)
                job.error, job.status = f"Lỗi không mong đợi: {error}", "failed"
            if job.status == "failed":
                pipeline.discard(folder)
