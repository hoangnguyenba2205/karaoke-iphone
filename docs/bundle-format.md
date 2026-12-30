# Gói bài hát `.karaoke` (phiên bản 1)

File zip **không nén** (âm thanh đã nén sẵn, nên app đọc thẳng được). Có đúng năm file:

| File | Nội dung |
|---|---|
| `manifest.json` | `version`, `id` (chỉ chữ và số), `title`, `artist`, `duration` (giây), `hasGuideVocal`, `lyricsSource`, `lyricsTiming`, `warnings`, `source`, `createdAt` |
| `lyrics.json` | `lines[]`, mỗi dòng có `start`, `end`, `words[]`; mỗi từ có `text`, `start`, `end` (giây), `confidence` (0–1) |
| `pitch.json` | `hop` (giây giữa hai mốc), `midi[]`: cao độ giọng mẫu theo số nốt MIDI có phần lẻ, `null` khi không hát |
| `instrumental.m4a` | Nhạc nền, tông gốc |
| `vocals.m4a` | Giọng ca sĩ, cùng mốc thời gian với nhạc nền |

- `lyricsSource`: `user`, `lrclib`, `captions`, `heard` (máy tự nghe), `none`.
- `lyricsTiming`: `aligned` (khớp theo giọng), `estimated` (ước lượng), `manual` (gõ nhịp).
- `warnings`: `lyrics_from_listening`, `lyrics_missing_part`, `lyrics_too_long`, `no_guide_vocal`.

## Dùng cho chấm điểm sau này

- Cao độ mục tiêu tại thời điểm `t` là `midi[t / hop] + key`, với `key` là số nửa cung người hát đã chỉnh.
- Trường độ mục tiêu lấy từ `start` và `end` của từng từ.
- Mỗi bản thu (`takes/<id>/take.json`) giữ giọng thô chưa trộn, `key` và `songStart` của từng đoạn, nên chấm lại được các bản thu cũ.
- Bài có `hasGuideVocal = false` không có cao độ mẫu, chỉ chấm được độ ổn định và hợp tông.
