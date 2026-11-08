class_name Obstacle
extends Area2D
## Chướng ngại vật xuất hiện ở mép trái hoặc phải màn hình (ngang tầm nhân vật)
## rồi bay ngang về phía nhân vật.
##
## Chỉ máy chủ phòng (hoặc máy offline) kiểm tra va chạm và phát tín hiệu game_over;
## máy thành viên chỉ hiển thị chướng ngại vật bay theo cùng thông số.

## hit_direction = +1 nếu đá bay sang phải (đến từ bên trái), -1 nếu ngược lại.
signal game_over(hit_direction: float)

## Bán kính hình va chạm tạm khi CollisionPolygon2D chưa có điểm nào.
@export var fallback_radius := 22.0
## Sprite gốc quay mặt sang phải? Nếu sprite của bạn quay sang trái thì bỏ chọn.
@export var sprite_faces_right := true

var direction := 1.0
var speed := 250.0
var despawn_x := 0.0
var _has_hit := false

@onready var sprite: Sprite2D = $Sprite2D
@onready var shape: CollisionPolygon2D = $CollisionPolygon2D


## Gọi trước add_child.
func setup(start_position: Vector2, move_direction: float, move_speed: float, end_x: float) -> void:
	position = start_position
	direction = signf(move_direction) if move_direction != 0.0 else 1.0
	speed = move_speed
	despawn_x = end_x


func _ready() -> void:
	if shape.polygon.is_empty():
		shape.polygon = _circle_points(fallback_radius, 10)
	# Quay mặt về hướng bay: lật sprite và lật luôn đa giác va chạm cho khớp
	var face_left := direction < 0.0
	sprite.flip_h = face_left if sprite_faces_right else not face_left
	if face_left:
		shape.polygon = _mirror_x(shape.polygon)

	monitorable = false
	monitoring = multiplayer.is_server() # thành viên không tự quyết định va chạm
	body_entered.connect(_on_body_entered)
	queue_redraw()


func _physics_process(delta: float) -> void:
	position.x += direction * speed * delta
	var passed := position.x > despawn_x if direction > 0.0 else position.x < despawn_x
	if passed:
		queue_free()


func _on_body_entered(body: Node2D) -> void:
	if _has_hit or not multiplayer.is_server():
		return
	if body is Player:
		_has_hit = true
		game_over.emit(direction)


func _draw() -> void:
	if sprite.texture == null:
		draw_colored_polygon(shape.polygon, Color("ff4f7b"))


func _circle_points(r: float, count: int) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for i in count:
		var a := TAU * i / count
		pts.append(Vector2(cos(a) * r * 1.2, sin(a) * r))
	return pts


func _mirror_x(points: PackedVector2Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	for i in range(points.size() - 1, -1, -1):
		out.append(Vector2(-points[i].x, points[i].y))
	return out
