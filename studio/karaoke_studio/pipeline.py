"""Các bước từ link hoặc file nhạc đến gói bài hát."""
from __future__ import annotations

import shutil
import time
from collections.abc import Callable
from pathlib import Path

import numpy as np

from . import align, audio, bundle, lyrics, pitch, separate, youtube
from .text import parse_lyrics

Progress = Callable[[str, float], None]
VOCAL_RATIO = 0.08  # giọng nhỏ hơn 8% bản phối thì coi là bản karaoke sẵn
SILENT_GAP = 8.0


def create(
    folder: Path, song_id: str, progress: Progress, *, video: str | None = None,
    upload: Path | None = None, title: str = "", artist: str = "", lyrics_text: str = "",
) -> dict:
    """Tạo đủ các file của bài hát trong `folder`, trả về manifest."""
    captions = ""
    if video:
        progress("download", 0)
        source, info = youtube.download(video, folder, lambda p: progress("download", p))
        guessed_title, guessed_artist = lyrics.guess_names(info["title"], info["artist"], info["has_track_info"])
        title, artist, captions = title or guessed_title, artist or guessed_artist, info["captions"]
    else:
        assert upload is not None
        source, title = upload, title or upload.stem

    progress("separate", 0)
    mix = audio.decode(source)
    duration = mix.shape[1] / audio.SAMPLE_RATE
    if duration > youtube.MAX_SECONDS:
        raise audio.AudioError("Bài dài hơn 15 phút.")
    instrumental, vocals = separate.separate(mix, lambda p: progress("separate", p))
    has_vocals = float(np.sqrt(np.mean(vocals**2))) > VOCAL_RATIO * float(np.sqrt(np.mean(mix**2)) + 1e-9)
    if not has_vocals:
        instrumental = mix
    audio.encode_m4a(instrumental, folder / "instrumental.m4a")
    audio.encode_m4a(vocals, folder / "vocals.m4a", bitrate="128k")
    del mix, instrumental

    progress("lyrics", 0)
    mono = audio.resample(vocals, audio.SAMPLE_RATE, align.RATE)
    loudness = audio.frame_rms(mono, 320)
    given = parse_lyrics(lyrics_text)
    warnings: list[str] = []
    if has_vocals:
        scores = align.emissions(mono, lambda p: progress("lyrics", p * 0.9))
        np.save(folder / "emissions.npy", scores.astype(np.float16))
        np.save(folder / "loudness.npy", loudness)
        heard = align.transcribe(scores, loudness)
        if given:
            lines, source_name = given, "user"
        else:
            candidates = lyrics.search(title, artist)
            if captions:
                candidates.append(lyrics.Candidate(parse_lyrics(captions), "captions"))
            picked = lyrics.choose(candidates, [" ".join(w["text"] for w in line["words"]) for line in heard])
            lines, source_name = (picked.lines, picked.source) if picked else ([], "heard")
        try:
            timed = align.align(lines, scores, loudness) if lines else heard
        except ValueError:
            timed, source_name = heard, "heard"
            warnings.append("lyrics_too_long")
        timing = "aligned"
        if source_name == "heard":
            warnings.append("lyrics_from_listening")
        if _uncovered(timed, loudness) > SILENT_GAP:
            warnings.append("lyrics_missing_part")
    else:
        warnings.append("no_guide_vocal")
        picked = None
        if not given:
            options = sorted(lyrics.search(title, artist), key=lambda c: (not c.synced, abs(c.duration - duration)))
            picked = options[0] if options else None
        lines, source_name = (given, "user") if given else (picked.lines, picked.source) if picked else ([], "none")
        synced = picked.synced if picked and abs(picked.duration - duration) <= 3 else ""
        timed, timing = lyrics.estimated(lines, duration, synced), "estimated"

    progress("package", 0)
    midi = pitch.track(mono) if has_vocals else np.full(len(mono) // pitch.HOP, np.nan)
    bundle.write_json(folder / "lyrics.json", {"version": bundle.VERSION, "lines": timed})
    bundle.write_json(folder / "pitch.json", bundle.pitch_document(midi, pitch.HOP / pitch.RATE))
    manifest = {
        "version": bundle.VERSION, "id": song_id, "title": title, "artist": artist,
        "duration": round(duration, 3), "hasGuideVocal": has_vocals,
        "lyricsSource": source_name, "lyricsTiming": timing, "warnings": warnings,
        "source": {"type": "youtube", "videoId": video} if video else {"type": "file"},
        "createdAt": int(time.time()),
    }
    bundle.write_json(folder / "manifest.json", manifest)
    bundle.pack(folder, folder / "song.karaoke")
    source.unlink(missing_ok=True)
    return manifest


def realign(folder: Path, text: str) -> dict:
    """Khớp lại sau khi người dùng sửa chữ. Dùng kết quả đã lưu nên chỉ mất vài giây."""
    lines = parse_lyrics(text)
    if not lines:
        raise ValueError("Lời đang trống.")
    if not (folder / "emissions.npy").exists():
        raise ValueError("Bài này không có giọng mẫu nên không khớp tự động được.")
    scores = np.load(folder / "emissions.npy").astype(np.float32)
    loudness = np.load(folder / "loudness.npy")
    timed = align.align(lines, scores, loudness)
    document = {"version": bundle.VERSION, "lines": timed}
    bundle.write_json(folder / "lyrics.json", document)
    manifest = bundle.read_json(folder / "manifest.json")
    manifest.update(lyricsSource="user", lyricsTiming="aligned", warnings=[
        w for w in manifest["warnings"] if not w.startswith("lyrics_")
    ] + (["lyrics_missing_part"] if _uncovered(timed, loudness) > SILENT_GAP else []))
    bundle.write_json(folder / "manifest.json", manifest)
    bundle.pack(folder, folder / "song.karaoke")
    return {"lyrics": document, "manifest": manifest}


def _uncovered(lines: list[dict], loudness: np.ndarray) -> float:
    """Số giây có giọng hát mà không có lời, thường do lời thiếu đoạn điệp khúc lặp lại."""
    singing = loudness > max(0.01, float(np.percentile(loudness, 90)) * 0.25)
    for line in lines:
        begin, end = int((line["start"] - 0.5) * 50), int((line["end"] + 0.5) * 50)
        singing[max(0, begin) : max(0, end)] = False
    return float(singing.sum()) / 50


def discard(folder: Path) -> None:
    shutil.rmtree(folder, ignore_errors=True)
