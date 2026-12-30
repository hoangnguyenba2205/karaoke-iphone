"""Tải hai mô hình trong lần chạy đầu và báo tiến độ."""
from __future__ import annotations

import logging
import threading
from pathlib import Path

LYRICS = "nguyenvulebinh/lyric-alignment"
SEPARATION = "adefossez/HTDemucs"
_FILES = {
    SEPARATION: ("htdemucs.yaml", "955717e8.safetensors"),
    LYRICS: ("config.json", "vocab.json", "pytorch_model.bin"),
}
_TOTAL_BYTES = 84_025_440 + 1_274_951_623
log = logging.getLogger("karaoke_studio")


class ModelError(RuntimeError):
    pass


def path(repo: str, name: str) -> Path:
    from huggingface_hub import hf_hub_download

    return Path(hf_hub_download(repo, name))


def _cached() -> bool:
    from huggingface_hub import try_to_load_from_cache

    return all(isinstance(try_to_load_from_cache(repo, name), str) for repo, names in _FILES.items() for name in names)


def _downloaded_bytes() -> int:
    from huggingface_hub.constants import HF_HUB_CACHE

    total = 0
    for repo in _FILES:
        folder = Path(HF_HUB_CACHE) / f"models--{repo.replace('/', '--')}"
        for file in folder.rglob("*"):
            try:
                if file.is_file() and not file.is_symlink():
                    total += file.stat().st_size
            except OSError:  # file tạm vừa được đổi tên
                continue
    return total


class ModelStore:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self.status = "ready" if _cached() else "missing"  # missing, downloading, ready, failed

    def public(self) -> dict:
        progress = 1.0 if self.status == "ready" else min(0.99, _downloaded_bytes() / _TOTAL_BYTES)
        return {"status": self.status, "progress": round(progress, 3)}

    def ensure(self) -> None:
        """Chờ tới khi đủ mô hình. Tải dở lần trước thì tải tiếp."""
        with self._lock:
            if self.status == "ready":
                return
            self.status = "downloading"
            try:
                for repo, names in _FILES.items():
                    for name in names:
                        path(repo, name)
            except Exception as error:
                self.status = "failed"
                log.exception("Không tải được mô hình")
                raise ModelError("Chưa tải được mô hình xử lý. Kiểm tra mạng và dung lượng ổ đĩa rồi thử lại.") from error
            self.status = "ready"

    def start(self) -> None:
        def work() -> None:
            try:
                self.ensure()
            except ModelError:
                pass  # trạng thái đã ghi lại để giao diện hiện nút thử lại

        threading.Thread(target=work, daemon=True).start()
