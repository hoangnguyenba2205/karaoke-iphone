"""App Windows: cửa sổ riêng, thu nhỏ xuống khay hệ thống để iPhone vẫn gửi bài được."""
from __future__ import annotations

import logging
import os
import socket
import subprocess
import sys
import threading
import urllib.error
import urllib.request
from pathlib import Path

NAME = "Karaoke Studio"
RUN_KEY = r"Software\Microsoft\Windows\CurrentVersion\Run"
log = logging.getLogger("karaoke_studio")


def _resources() -> Path:
    return Path(getattr(sys, "_MEIPASS", Path(__file__).resolve().parent.parent / "packaging"))


def _alert(text: str) -> None:
    import ctypes

    ctypes.windll.user32.MessageBoxW(None, text, NAME, 0x10)


def _redirect_output(root: Path) -> None:
    """App không có cửa sổ lệnh nên mọi thông báo phải đi vào file nhật ký."""
    path = root / "studio.log"
    if path.exists() and path.stat().st_size > 2_000_000:
        path.replace(root / "studio.old.log")
    stream = path.open("a", encoding="utf-8", buffering=1)
    sys.stdout = sys.stderr = stream
    logging.basicConfig(level=logging.INFO, stream=stream, format="%(asctime)s %(levelname)s %(message)s")


def _autostart(enabled: bool | None) -> bool:
    import winreg

    access = winreg.KEY_READ | winreg.KEY_SET_VALUE
    with winreg.OpenKey(winreg.HKEY_CURRENT_USER, RUN_KEY, 0, access) as key:
        if enabled is True:
            winreg.SetValueEx(key, NAME, 0, winreg.REG_SZ, f'"{sys.executable}" --hidden')
        elif enabled is False:
            try:
                winreg.DeleteValue(key, NAME)
            except FileNotFoundError:
                pass
        try:
            winreg.QueryValueEx(key, NAME)
            return True
        except FileNotFoundError:
            return False


def _reveal(path: Path) -> None:
    subprocess.Popen(["explorer", f"/select,{path}"])


def _show_running_copy(port: int, token: str) -> bool:
    request = urllib.request.Request(
        f"http://127.0.0.1:{port}/api/app/show", method="POST", data=b"", headers={"Authorization": f"Bearer {token}"})
    try:
        with urllib.request.urlopen(request, timeout=3):
            return True
    except (urllib.error.URLError, OSError):
        return False


def _port_is_free(port: int) -> bool:
    with socket.socket() as probe:
        return probe.connect_ex(("127.0.0.1", port)) != 0


def main() -> None:
    from . import server, updates

    os.environ.setdefault("HF_HUB_DISABLE_XET", "1")
    os.environ.setdefault("HF_HUB_DISABLE_SYMLINKS_WARNING", "1")
    root = server.data_folder()
    os.environ.setdefault("HF_HOME", str(root / "models"))
    if "--self-test" in sys.argv:
        updates.activate(root, _resources() / "yt-dlp")
        from .selftest import run

        sys.exit(run(root))
    _redirect_output(root)
    token = server.load_token(root)
    if not _port_is_free(server.PORT):
        if not _show_running_copy(server.PORT, token):
            _alert(f"Cổng {server.PORT} đang bị chương trình khác dùng. Tắt chương trình đó rồi mở lại {NAME}.")
        return
    version = updates.activate(root, _resources() / "yt-dlp")
    threading.Thread(target=updates.refresh, args=[root, version], daemon=True).start()
    try:
        _run(root, token, hidden="--hidden" in sys.argv)
    except Exception as error:
        log.exception("App dừng vì lỗi")
        _alert(f"{NAME} gặp lỗi và phải đóng.\n\n{error}\n\nChi tiết nằm trong {root / 'studio.log'}")


def _run(root: Path, token: str, hidden: bool) -> None:
    import pystray
    import uvicorn
    import webview
    from PIL import Image

    from . import server
    from .jobs import Library
    from .models import ModelStore

    desktop = server.Desktop()
    store = ModelStore()
    store.start()
    address = f"http://{server.local_address()}:{server.PORT}"
    app = server.create_app(Library(root, models_store=store), token, address, desktop)
    web = uvicorn.Server(uvicorn.Config(app, host="0.0.0.0", port=server.PORT, access_log=False, log_config=None))
    threading.Thread(target=web.run, daemon=True).start()

    window = webview.create_window(
        NAME, f"http://127.0.0.1:{server.PORT}/#{token}", width=1240, height=820, min_size=(900, 620),
        hidden=hidden, background_color="#111417", text_select=True)
    quitting = threading.Event()

    def show() -> None:
        window.show()
        window.restore()

    def quit_app() -> None:
        quitting.set()
        icon.stop()
        window.destroy()

    def closing() -> bool:
        if quitting.is_set():
            return True
        threading.Thread(target=window.hide, daemon=True).start()
        return False

    window.events.closing += closing
    desktop.show, desktop.autostart, desktop.reveal = show, _autostart, _reveal
    icon = pystray.Icon(NAME, Image.open(_resources() / "icon.png"), NAME, pystray.Menu(
        pystray.MenuItem("Mở", lambda: show(), default=True), pystray.MenuItem("Thoát", lambda: quit_app())))
    icon.run_detached()
    webview.start(private_mode=False, storage_path=str(root / "webview"))
    web.should_exit = True


if __name__ == "__main__":
    main()
