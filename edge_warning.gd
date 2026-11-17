class_name EdgeWarning
extends Node2D
## Dấu cảnh báo ở viền màn hình: bò tót sắp chạy vào từ đây theo hướng mũi tên.
## Hình vẽ + hiệu ứng nhấp nháy nằm trong edge_warning.tscn; game.gd chỉ đặt vị trí và hướng.

@onready var arrow: Node2D = $Arrow


func point(screen_position: Vector2, direction: Vector2) -> void:
	position = screen_position
	arrow.rotation = direction.angle()
