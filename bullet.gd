class_name Bullet
extends Node2D
## Viên đạn của skill 2 (Bắn súng). Hình vẽ trong bullet.tscn quay mặt sang +x.
##
## Bay thẳng, nhanh hơn bò (bò 500 px/s) nhưng tầm va chạm nhỏ hơn nhiều so với đầu bò.
## Trúng cao bồi khác (không phải người bắn) thì người đó mất một mạng, giống bị bò húc.
## Chỉ máy chủ phòng (hoặc máy offline) gọi simulate(); máy thành viên chỉ vẽ lại theo snapshot.

@export var speed := 1400.0
## Bán kính va chạm của viên đạn (đầu bò khoảng 53).
@export var hit_radius := 8.0
## Bay xa quá khoảng này thì tự biến mất.
@export var max_range := 1600.0

var bullet_id := 0
var velocity := Vector2.ZERO
var shooter: Cowboy = null
var _traveled := 0.0


func fire(from: Vector2, direction: Vector2, who: Cowboy) -> void:
	global_position = from
	velocity = direction.normalized() * speed
	rotation = velocity.angle()
	shooter = who


## Máy chủ phòng / offline. Trả về false khi viên đạn cần biến mất (trúng người hoặc hết tầm).
func simulate(delta: float) -> bool:
	var from := global_position
	var to := from + velocity * delta
	# Kiểm tra theo cả đoạn đã bay trong khung hình này để đạn nhanh không xuyên qua người
	for node in get_tree().get_nodes_in_group("cowboys"):
		var c := node as Cowboy
		if c == null or c == shooter or c.is_out():
			continue
		var p := Geometry2D.get_closest_point_to_segment(c.global_position, from, to)
		if p.distance_to(c.global_position) <= hit_radius + c.body_radius():
			c.take_hit()
			return false
	global_position = to
	_traveled += velocity.length() * delta
	return _traveled < max_range


# ================================================================ máy thành viên
func apply_snapshot(pos: Vector2, vel: Vector2) -> void:
	if velocity == Vector2.ZERO: # lần đầu thấy viên đạn này
		global_position = pos
	velocity = vel
	rotation = vel.angle()


## Đạn bay thẳng nên máy thành viên tự cho bay tiếp giữa hai snapshot (không bị giật).
func client_update(delta: float) -> void:
	global_position += velocity * delta
