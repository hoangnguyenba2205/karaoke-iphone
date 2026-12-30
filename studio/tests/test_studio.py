import time
import zipfile

import numpy as np
import pytest
from fastapi.testclient import TestClient

from karaoke_studio import align, audio, bundle, lyrics, pipeline, pitch, separate, takes, text, updates, youtube
from karaoke_studio.jobs import Library
from karaoke_studio.server import Desktop, create_app


@pytest.mark.parametrize("url", [
    "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=abc", "https://youtu.be/dQw4w9WgXcQ?si=x",
    "youtube.com/shorts/dQw4w9WgXcQ", "https://music.youtube.com/watch?v=dQw4w9WgXcQ",
])
def test_video_id(url):
    assert youtube.video_id(url) == "dQw4w9WgXcQ"


@pytest.mark.parametrize("url", [
    "http://192.168.1.1/watch?v=dQw4w9WgXcQ", "https://youtube.com.evil.net/watch?v=dQw4w9WgXcQ",
    "file:///etc/passwd", "https://youtube.com/playlist?list=1", "",
])
def test_video_id_rejects(url):
    with pytest.raises(youtube.YouTubeError):
        youtube.video_id(url)


def test_spoken():
    assert text.spoken("Yêu,") == "yêu"
    assert text.spoken("24/7") == "hai mươi bốn bảy"
    assert text.spoken("3000") == "ba nghìn"
    assert text.spoken("2005") == "hai nghìn không trăm lẻ năm"
    assert text.spoken("...") == ""
    assert text.spoken("café") == "café"


def test_parse_lyrics():
    raw = "[ti:Bài]\n[00:12.30] Dòng một\r\n[Chorus]\n\n<00:15.00>Dòng <00:16.00>hai ♪\n---"
    assert text.parse_lyrics(raw) == ["Dòng một", "Dòng hai"]


def test_guess_names():
    assert lyrics.guess_names("Diễm Xưa - Khánh Ly (Official Audio)", "Nhạc", False) == ("Diễm Xưa", "Khánh Ly")
    assert lyrics.guess_names("Khánh Ly - Diễm Xưa | MV", "Khánh Ly Official", False) == ("Diễm Xưa", "Khánh Ly")


def test_choose_rejects_wrong_song():
    right = lyrics.Candidate(["mưa vẫn mưa bay trên tầng tháp cổ"], "lrclib")
    wrong = lyrics.Candidate(["một con vịt xòe ra hai cái cánh"], "lrclib")
    heard = ["mưa vẫn mưa bay trên từng tháp cỗ"]
    assert lyrics.choose([wrong, right], heard) is right
    assert lyrics.choose([wrong], heard) is None


def test_estimated_uses_synced_lines():
    lines = lyrics.estimated(["a b", "c d"], 60, "[00:10.00] a b\n[00:14.00] c d")
    assert lines[0]["start"] == 10 and lines[1]["start"] == 14 and lines[0]["end"] <= 14


def _scores(sequence, size=98):
    scores = np.full((len(sequence), size), -12.0, dtype=np.float32)
    for frame, token in enumerate(sequence):
        scores[frame, token] = -0.01
    return scores


def test_align_places_words(monkeypatch):
    vocab = {"a": 1, "b": 2, "|": 0}
    monkeypatch.setattr(align, "vocabulary", lambda: vocab)
    blank = align.BLANK
    # "ab" ở khung 10, "bb" ở khung 40; hai chữ b liền nhau cần khoảng trống ở giữa.
    sequence = [blank] * 10 + [1, 2, 2, 0] + [blank] * 26 + [2, blank, 2] + [blank] * 10
    lines = align.align(["ab !", "bb"], _scores(sequence))
    assert [w["text"] for w in lines[0]["words"]] == ["ab", "!"]
    assert lines[0]["words"][0]["start"] == pytest.approx(0.2)
    assert lines[1]["words"][0]["start"] == pytest.approx(0.8)
    with pytest.raises(ValueError):
        align.align(["ab ab ab"], _scores([blank] * 4))


def test_word_end_follows_held_note():
    words = [{"text": "a", "start": 0.2, "end": 0.3}, {"text": "b", "start": 2.0, "end": 2.1}]
    loud = np.zeros(150)
    loud[10:75] = 0.3
    align._extend_ends(words, loud)
    assert words[0]["end"] == pytest.approx(1.5)
    assert words[1]["end"] == pytest.approx(2.1)


@pytest.mark.parametrize("hz,midi", [(110, 45), (220, 57), (440, 69), (880, 81)])
def test_pitch(hz, midi):
    t = np.arange(pitch.RATE) / pitch.RATE
    wave = 0.3 * sum(np.sin(2 * np.pi * hz * k * t) / k for k in (1, 2, 3))
    found = pitch.track(wave.astype(np.float32))
    assert np.nanmedian(found) == pytest.approx(midi, abs=0.1)
    assert np.isnan(pitch.track(np.zeros(16000, dtype=np.float32))).all()


def _fake_create(folder, song_id, progress, **options):
    progress("separate", 0.5)
    if options.get("title") == "hỏng":
        raise audio.AudioError("File không có âm thanh.")
    for name in bundle.FILES[1:]:
        (folder / name).write_bytes(b"{}")
    manifest = {"id": song_id, "title": options["title"], "artist": "", "createdAt": 1, "warnings": []}
    bundle.write_json(folder / "manifest.json", manifest)
    bundle.pack(folder, folder / "song.karaoke")
    return manifest


@pytest.fixture
def client(tmp_path):
    library = Library(tmp_path, create=_fake_create)
    client = TestClient(create_app(library, "bi-mat", "http://192.168.1.5:8765"))
    client.headers["Authorization"] = "Bearer bi-mat"
    return client


def _finish(client, job):
    for _ in range(100):
        state = client.get(f"/api/jobs/{job['id']}").json()
        if state["status"] in {"done", "failed"}:
            return state
        time.sleep(0.02)
    raise AssertionError("quá lâu")


def test_requires_token(client):
    for path in ("/api/health", "/api/songs", "/api/jobs", "/api/pair.svg"):
        assert client.get(path, headers={"Authorization": ""}).status_code == 401
    assert client.get("/", headers={"Authorization": ""}).status_code == 200


def test_upload_to_bundle(client, tmp_path):
    job = client.post("/api/jobs/upload", files={"file": ("Bài.mp3", b"x")}, data={"title": "Bài"}).json()
    state = _finish(client, job)
    assert state["status"] == "done"
    data = client.get(f"/api/songs/{state['songId']}/bundle").content
    (tmp_path / "x.zip").write_bytes(data)
    with zipfile.ZipFile(tmp_path / "x.zip") as archive:
        assert tuple(archive.namelist()) == bundle.FILES
        assert all(i.compress_type == zipfile.ZIP_STORED for i in archive.infolist())


def test_failure_reported_and_cleaned(client, tmp_path):
    job = client.post("/api/jobs/upload", files={"file": ("a.mp3", b"x")}, data={"title": "hỏng"}).json()
    assert _finish(client, job)["error"] == "File không có âm thanh."
    assert list((tmp_path / "work").iterdir()) == []


def test_bad_requests(client):
    assert client.post("/api/jobs", json={"url": "https://example.com"}).status_code == 422
    assert client.post("/api/jobs/upload", files={"file": ("a.exe", b"x")}).status_code == 422
    assert client.get("/api/songs/..%2F..%2Ftoken/bundle").status_code == 404


def test_uncovered_detects_missing_chorus():
    loud = np.zeros(50 * 40)
    loud[50 * 5 : 50 * 35] = 0.2
    assert pipeline._uncovered([{"start": 5, "end": 15}], loud) == pytest.approx(19.5, abs=0.1)


RATE = audio.SAMPLE_RATE


def _music(seconds=6):
    t = np.arange(RATE * seconds) / RATE
    noise = np.random.default_rng(1).normal(size=len(t)) * np.exp(-(t % 0.5) * 12)
    return (0.2 * noise + 0.1 * np.sin(2 * np.pi * 440 * t)).astype(np.float32)


def _heard(delay, bleed=0.2):
    """Micro nghe nhạc từ loa trễ `delay` giây, lẫn với giọng hát to hơn nhạc."""
    played = _music()
    t = np.arange(len(played)) / RATE
    voice = 0.4 * np.sin(2 * np.pi * 300 * t + 5 * np.sin(2 * np.pi * 6 * t))
    late = np.concatenate([np.zeros(round(delay * RATE)), played])[: len(played)]
    return (bleed * late + voice + 0.003 * np.random.default_rng(2).normal(size=len(t))).astype(np.float32), played


@pytest.mark.parametrize("delay", [0.02, 0.18, 0.45])
def test_measures_speaker_delay(delay):
    found, confidence = takes.measure_delay(*_heard(delay), RATE)
    assert found == pytest.approx(delay, abs=0.002)
    assert confidence > takes.MIN_CONFIDENCE


def test_headphones_give_no_reliable_delay():
    _, confidence = takes.measure_delay(*_heard(0.2, bleed=0), RATE)
    assert confidence < takes.MIN_CONFIDENCE
    assert takes.measure_delay(np.zeros(RATE * 2), np.zeros(RATE * 2), RATE) == (0.0, 0.0)


def _wav(tmp_path, *channels):
    path = tmp_path / "in.wav"
    audio._run(["-f", "f32le", "-ac", str(len(channels)), "-ar", str(RATE), "-i", "-", str(path)],
               stdin=np.stack(channels).T.astype(np.float32).tobytes())
    return path


@pytest.fixture
def song(client):
    job = client.post("/api/jobs/upload", files={"file": ("Bài.mp3", b"x")}, data={"title": "Bài"}).json()
    return f"/api/songs/{_finish(client, job)['songId']}"


def test_take_from_speaker(client, song, tmp_path, monkeypatch):
    monkeypatch.setattr(separate, "separate", lambda mix, progress: (mix * 0, mix))
    recording = _wav(tmp_path, *_heard(0.25)).read_bytes()
    form = {"key": -2, "song_start": 1.0, "fallback_delay": 0.05}
    take = client.post(f"{song}/takes", files={"file": ("r.wav", recording)}, data=form).json()
    assert take["delayMeasured"] and take["segments"][0]["file"] == "voice-0.m4a"
    assert take["segments"][0]["songStart"] == pytest.approx(0.75, abs=0.003)
    assert [t["id"] for t in client.get(f"{song}/takes").json()] == [take["id"]]
    assert client.get(f"{song}/takes/{take['id']}/voice.m4a").status_code == 200
    assert client.put(f"{song}/takes/{take['id']}/mix", json={"voice": 0.5}).json()["mix"]["voice"] == 0.5
    assert client.delete(f"{song}/takes/{take['id']}").status_code == 204
    assert client.get(f"{song}/takes").json() == []


def test_take_with_headphones_is_not_filtered(client, song, tmp_path):
    recording = _wav(tmp_path, *_heard(0.2, bleed=0)).read_bytes()
    form = {"key": 0, "song_start": 0, "fallback_delay": 0.05}
    take = client.post(f"{song}/takes", files={"file": ("r.wav", recording)}, data=form).json()
    assert not take["delayMeasured"] and take["segments"] == [{"file": "raw-0.m4a", "songStart": -0.05, "duration": 6.0}]


def test_export_names_file_safely(client, song, tmp_path, monkeypatch):
    monkeypatch.setenv("KARAOKE_EXPORTS", str(tmp_path / "out"))
    client.patch(song, json={"title": 'A/B: "C"?'})
    path = client.post(f"{song}/export", files={"file": ("m.wav", _wav(tmp_path, _music(1), _music(1)).read_bytes())}).json()["path"]
    assert path.startswith(str(tmp_path / "out" / "A B   C"))
    assert audio.decode(path).shape[1] > RATE * 0.9


def test_song_files_and_settings(client, song):
    assert client.get(f"{song}/files/lyrics.json").status_code == 200
    assert client.get(f"{song}/files/emissions.npy").status_code == 404
    assert client.get(f"{song}/settings").json()["key"] == 0
    assert client.put(f"{song}/settings", json={"key": 3}).json()["key"] == 3
    assert client.get(f"{song}/settings").json()["key"] == 3
    assert client.put(f"{song}/settings", json={"key": 30}).status_code == 422
    assert client.delete(song).status_code == 204
    assert client.get("/api/songs").json() == []


def test_desktop_actions(tmp_path):
    shown = []
    desktop = Desktop()
    desktop.show = lambda: shown.append(1)
    desktop.autostart = lambda enabled: bool(enabled)
    client = TestClient(create_app(Library(tmp_path, create=_fake_create), "k", "http://x", desktop))
    assert client.post("/api/app/show").status_code == 401 and not shown
    client.headers["Authorization"] = "Bearer k"
    assert client.post("/api/app/show").status_code == 204 and shown
    assert client.put("/api/app/autostart?enabled=true").json() is True
    assert client.get("/api/app").json() == {"models": {"status": "ready", "progress": 1}, "autostart": False}


def test_update_prefers_newest(tmp_path, monkeypatch):
    monkeypatch.setattr("sys.path", [])
    (tmp_path / "bundled" / "2026.12.12").mkdir(parents=True)
    assert updates.activate(tmp_path, tmp_path / "bundled") == "2026.12.12"
    (tmp_path / "yt-dlp" / "2027.1.3").mkdir(parents=True)
    (tmp_path / "yt-dlp" / "2028.1.1.tmp").mkdir()
    assert updates.activate(tmp_path, tmp_path / "bundled") == "2027.1.3"
    assert updates.activate(tmp_path / "none", None) == ""


def test_subtracts_known_music_but_keeps_the_voice():
    from karaoke_studio import echo

    rate, random = audio.SAMPLE_RATE, np.random.default_rng(1)
    count = rate * 10
    music = (random.normal(size=count) * 0.1).astype(np.float32)
    clock = np.arange(count) / rate
    voice = (0.2 * np.sin(2 * np.pi * 220 * clock + 3 * np.sin(2 * np.pi * 5 * clock)) * (np.sin(2 * np.pi * 0.4 * clock) > 0)).astype(np.float32)
    delay = int(0.2 * rate)
    leak = np.convolve(np.pad(music, (delay, 0))[:count], [1, 0, 0.4, -0.2])[:count].astype(np.float32)
    cleaned = echo.subtract(voice + leak, music, delay)
    before, after = np.sum(leak**2), np.sum((cleaned - voice) ** 2)
    assert cleaned.shape == voice.shape
    assert 10 * np.log10(before / after) > 12
