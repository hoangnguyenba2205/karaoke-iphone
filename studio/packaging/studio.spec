# Chạy: uv run --group build pyinstaller packaging/studio.spec --noconfirm
import sys
from pathlib import Path

import deno
from PyInstaller.utils.hooks import collect_submodules

sys.path.insert(0, str(Path(SPECPATH).parent))
from karaoke_studio import updates

here = Path(SPECPATH)
stage = here / "stage"
# yt-dlp để dạng file rời, không gộp vào exe, để app tự thay được bản mới.
if not any((stage / "yt-dlp").glob("*")):
    assert updates.refresh(stage, "0"), "Không tải được yt-dlp"

# yt-dlp nằm ngoài exe nên PyInstaller không thấy nó cần gì: mang theo cả thư viện chuẩn và các gói phụ.
skipped = {"antigravity", "this", "idlelib", "lib2to3", "test", "tkinter", "turtle", "turtledemo", "ensurepip", "venv"}
standard = [name for name in sys.stdlib_module_names if name not in skipped and not name.startswith("_")]
packages = ["asyncio", "concurrent", "ctypes", "email", "html", "http", "importlib", "json", "logging", "urllib", "xml"]
helpers = ["Cryptodome", "brotli", "certifi", "mutagen", "requests", "urllib3", "websockets"]
hidden = standard + [m for name in packages + helpers for m in collect_submodules(name, filter=lambda m: ".SelfTest" not in m)]
hidden += ["demucs.hf", "demucs.htdemucs", "demucs.apply", "uvicorn.loops.auto", "uvicorn.protocols.http.auto",
           "uvicorn.protocols.websockets.auto", "uvicorn.lifespan.on", "pystray._win32"]
hidden += collect_submodules("karaoke_studio")

analysis = Analysis(
    [str(here / "launch.py")],
    pathex=[str(here.parent)],
    binaries=[(str(deno.find_deno_bin()), "bin")],
    datas=[
        (str(here.parent / "karaoke_studio" / "static"), "karaoke_studio/static"),
        (str(stage / "yt-dlp"), "yt-dlp"),
        (str(here / "icon.png"), "."),
    ],
    hiddenimports=hidden,
    excludes=["yt_dlp", "yt_dlp_ejs", "tkinter", "matplotlib", "IPython", "tensorboard", "torchaudio", "torchvision"],
)
exe = EXE(
    PYZ(analysis.pure), analysis.scripts, exclude_binaries=True, name="KaraokeStudio",
    console=False, icon=str(here / "icon.ico"),
)
COLLECT(exe, analysis.binaries, analysis.datas, name="KaraokeStudio")
