# Karaoke

Dán link YouTube hoặc chọn file nhạc, máy tính ở nhà tạo bản karaoke, iPhone lưu lại để hát với tông tuỳ chỉnh.

- `studio/`: chương trình trên Windows. Tải nhạc, tách giọng, khớp lời từng từ, đo cao độ giọng mẫu.
- `ios/`: app iPhone (SwiftUI). Thư viện, hát, chỉnh tông, thu âm, sửa lời. Hát không cần máy tính.
- `docs/bundle-format.md`: định dạng file bài hát dùng chung cho hai phần.

## App Windows

Cài bằng `KaraokeStudio-Setup.exe` (workflow **Build Windows app**). App có cửa sổ riêng để tạo bài và hát; đóng cửa sổ thì app thu xuống khay hệ thống để iPhone vẫn gửi bài được. Lần đầu mở, app tải 1,4 GB mô hình.

Chạy từ mã nguồn: mở `studio\start.bat`, trang điều khiển sẽ mở trong trình duyệt.

Dữ liệu nằm trong `%LOCALAPPDATA%\KaraokeStudio`. Mã ghép nối là chìa khoá vào chương trình, đừng gửi cho người lạ.

## Build IPA

Chạy tay workflow **Build IPA** trong tab Actions, tải `Karaoke-unsigned.ipa` rồi ký và cài bằng ESign.

## Kiểm thử

```
cd studio && uv run pytest
KaraokeStudio.exe --self-test   # chạy thử trọn quy trình bằng bản đã đóng gói
cd ios/KaraokeCore && swift test
```

## Giấy phép của mô hình

- Chỉnh tông trên PC: Signalsmith Stretch, giấy phép MIT.
- Tách giọng: HTDemucs, giấy phép MIT.
- Khớp lời: `nguyenvulebinh/lyric-alignment`, giấy phép CC BY-NC 4.0, **không được dùng cho mục đích thương mại**.
- Tải nội dung từ YouTube có thể trái điều khoản của YouTube. Chỉ dùng với nội dung bạn có quyền.
