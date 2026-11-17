# Stay Away Together – bản thử nghiệm Rodeo (Godot 4.3+, 1920×1080)

Giải nén rồi mở thư mục bằng Godot (Import → chọn `project.godot`), bấm F5.

**Cách cập nhật an toàn (tránh lỗi scene và code lệch nhau):**
1. Đóng hẳn Godot.
2. Xoá thư mục project cũ (hoặc ít nhất xoá toàn bộ file .gd, .tscn cũ và thư mục ẩn `.godot`).
3. Giải nén thư mục này ra chỗ mới, mở `project.godot` bằng Godot, đợi import xong rồi bấm F5.

Đừng chép đè từng file khi editor đang mở: editor có thể lưu đè scene cũ lên file mới,
và class mới (Cowboy, Bull, EdgeWarning…) chưa được đăng ký nên sẽ báo "Could not find type".

**Tự kiểm tra:** khi mở menu, `scene_check.gd` đối chiếu mọi .tscn với code. Nếu lệch,
dòng trạng thái của menu chuyển đỏ và cửa sổ Output liệt kê chính xác node nào thiếu ở file nào,
cùng các file của phiên bản cũ cần xoá (player.gd, obstacle.gd, vision_cone.gd, game_over.gd…).

Autoload `Network`, màn hình 1920×1080 và phím điều khiển đã cấu hình sẵn.

## Điều khiển
- **WASD / phím mũi tên:** di chuyển
- **Space:** phi người về hướng đang quay mặt, sau đó mất thời gian đứng dậy
- **Giữ chuột trái:** vận sức (thanh LỰC NÉM, không hiện điểm rơi); **thả chuột:** quăng dây về phía con trỏ
- **Chuột trái hoặc phải khi đang giữ bò:** thả dây, bò lao theo hướng tiếp tuyến
- **Bị trói:** click chuột trái 5 lần để thoát

## Các file
| File | Nội dung |
| --- | --- |
| `game.tscn` / `game.gd` | Sân, hàng rào, 4 chỗ cao bồi, HUD; sinh bò, nhận input, đồng bộ mạng, thắng thua |
| `cowboy.tscn` / `cowboy.gd` | Cao bồi: di chuyển, phi người, dây thừng, bị trói, mạng, AI máy |
| `bull.tscn` / `bull.gd` | Bò tót: chạy thẳng, bị bắt thì quay vòng, thả thì lao theo tiếp tuyến |
| `result_screen.gd` | Bảng kết quả (node `HUD/ResultPanel` trong game.tscn) |
| `edge_warning.tscn` / `edge_warning.gd` | Dấu cảnh báo ở viền màn hình khi bò sắp chạy vào |
| `scene_check.gd` | Tự kiểm tra scene có khớp với code không (chạy khi mở menu) |
| `menu.*`, `player_card.*`, `network.gd`, `assets/ui/` | Giữ nguyên từ bản trước (chỉ đổi chữ vai trò) |

## Thông số chỉnh trong Inspector
- **Game:** `max_bulls`, `spawn_interval`, `offline_bot_count`, …
- **Cowboy** (mở cowboy.tscn): tốc độ, phi người (`dive_*`, `recover_time`), dây (`charge_time`, `min_throw`, `max_throw`, `loop_radius`, `min_hold_radius`, `mash_to_escape`), `max_lives`, AI máy.
- **Bull** (mở bull.tscn): `speed`, `release_grace`.
- Kích thước sân = node `Arena` (ColorRect) trong game.tscn; hàng rào là 4 StaticBody2D trong `Fences`.

## Test online trên một máy
Debug → Customize Run Instances → Enable Multiple Instances = 2. Cửa sổ 2 nhập ID của cửa sổ 1 → Join → Ready → cửa sổ 1 bấm Play.
