class_name Player
extends CharacterBody2D
## Nhân vật dùng chung của hai người chơi.
##
## Vận tốc = (hướng người 1 + hướng người 2) × base_speed
##   cùng hướng → nhanh gấp đôi, vuông góc → đi chéo, ngược hướng → đứng yên.
##
## Online: máy chủ phòng tính di chuyển rồi gửi vị trí cho thành viên;
## thành viên chỉ gửi hướng phím của mình lên máy chủ phòng.

signal died(score: float)

const MENU_SCENE_PATH := "res://menu.tscn"

const SYNC_IDLE := 0
const SYNC_NORMAL := 1
const SYNC_TOGETHER := 2
const SYNC_OPPOSED := 3

@export var base_speed := 160.0
## Bán kính dùng khi CollisionShape2D chưa có shape và để vẽ hình tạm khi chưa gán sprite.
@export var fallback_radius := 16.0
@export_group("Hiệu ứng bị húc bay")
@export var knockback_distance := 520.0
@export var knockback_height := 220.0
@export var knockback_time := 1.2
@export var spin_turns := 3.0

var is_dead := false
var sync_state := SYNC_IDLE

var _remote_dir := Vector2.ZERO
var _target_pos := Vector2.ZERO
var _has_sync := false

@onready var sprite: Sprite2D = $Sprite2D
@onready var collision: CollisionShape2D = $CollisionShape2D


func _ready() -> void:
	add_to_group("player")
	ensure_input_actions()
	motion_mode = CharacterBody2D.MOTION_MODE_FLOATING
	if collision.shape == null:
		var circle := CircleShape2D.new()
		circle.radius = fallback_radius
		collision.shape = circle
	queue_redraw()


func _physics_process(_delta: float) -> void:
	if is_dead:
		return
	var game := get_parent()
	if game == null or not game.get("running"):
		velocity = Vector2.ZERO
		return

	if not Network.is_online():
		# Offline: 2 người chung bàn phím
		var p1 := Input.get_vector("p1_left", "p1_right", "p1_up", "p1_down")
		var p2 := Input.get_vector("p2_left", "p2_right", "p2_up", "p2_down")
		_move(p1, p2)
	elif multiplayer.is_server():
		_move(_local_dir(), _remote_dir)
		_sync_state.rpc(global_position, sync_state)
	else:
		_submit_input.rpc_id(1, _local_dir())
		if _has_sync:
			var old_x := global_position.x
			global_position = global_position.lerp(_target_pos, 0.35)
			_face(global_position.x - old_x)


## Online mỗi người chơi trên máy riêng nên WASD và phím mũi tên đều được.
func _local_dir() -> Vector2:
	var a := Input.get_vector("p1_left", "p1_right", "p1_up", "p1_down")
	var b := Input.get_vector("p2_left", "p2_right", "p2_up", "p2_down")
	return (a + b).limit_length(1.0)


func _move(dir_a: Vector2, dir_b: Vector2) -> void:
	velocity = (dir_a + dir_b) * base_speed
	move_and_slide()
	sync_state = _classify(dir_a, dir_b)
	_face(velocity.x)


func _classify(a: Vector2, b: Vector2) -> int:
	if a == Vector2.ZERO and b == Vector2.ZERO:
		return SYNC_IDLE
	if a == Vector2.ZERO or b == Vector2.ZERO:
		return SYNC_NORMAL
	var d := a.normalized().dot(b.normalized())
	if d > 0.9:
		return SYNC_TOGETHER
	if d < -0.9:
		return SYNC_OPPOSED
	return SYNC_NORMAL


func _face(dx: float) -> void:
	if absf(dx) > 0.5:
		sprite.flip_h = dx < 0.0


# ================================================================ RPC di chuyển
@rpc("any_peer", "call_remote", "unreliable_ordered")
func _submit_input(dir: Vector2) -> void:
	if not multiplayer.is_server():
		return
	if multiplayer.get_remote_sender_id() != Network.peer_id:
		return
	_remote_dir = dir.limit_length(1.0)


@rpc("authority", "call_remote", "unreliable_ordered")
func _sync_state(pos: Vector2, state: int) -> void:
	_target_pos = pos
	sync_state = state
	_has_sync = true


# ================================================================ Game Over
## Nối với tín hiệu game_over của Obstacle. Chỉ chạy trên máy chủ phòng hoặc offline.
func on_game_over(hit_direction: float) -> void:
	if is_dead:
		return
	var score := 0.0
	var game := get_parent()
	if game != null and game.has_method("get_score"):
		score = float(game.call("get_score"))
	if Network.is_online():
		_die.rpc(hit_direction, score)
	else:
		_die(hit_direction, score)


@rpc("authority", "call_local", "reliable")
func _die(hit_direction: float, score: float) -> void:
	if is_dead:
		return
	is_dead = true
	velocity = Vector2.ZERO
	collision.set_deferred("disabled", true)
	died.emit(score)

	var dir := signf(hit_direction) if hit_direction != 0.0 else 1.0
	var start := global_position
	var tw := create_tween().set_parallel(true)
	tw.tween_method(_fly_step.bind(start, dir), 0.0, 1.0, knockback_time)
	tw.tween_property(self, "rotation", rotation + dir * TAU * spin_turns, knockback_time) \
		.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tw.tween_property(self, "scale", Vector2(0.5, 0.5), knockback_time * 0.6).set_delay(knockback_time * 0.4)
	tw.tween_property(self, "modulate:a", 0.0, knockback_time * 0.35).set_delay(knockback_time * 0.65)
	tw.chain().tween_callback(_show_game_over.bind(score))


## Quỹ đạo parabol: bay theo hướng bị húc, vọt lên rồi rơi xuống.
func _fly_step(t: float, start: Vector2, dir: float) -> void:
	var x := dir * knockback_distance * t
	var y := -4.0 * knockback_height * t * (1.0 - t) + 0.3 * knockback_height * t
	global_position = start + Vector2(x, y)


func _show_game_over(score: float) -> void:
	var layer := CanvasLayer.new()
	layer.layer = 50
	get_parent().add_child(layer)

	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0)
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(dim)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)

	var center := CenterContainer.new()
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(center)
	center.set_anchors_preset(Control.PRESET_FULL_RECT)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 12)
	box.modulate = Color(1, 1, 1, 0)
	center.add_child(box)

	var title := _make_label("GAME OVER", 80, Color("ff4f7b"))
	box.add_child(title)
	box.add_child(_make_label("Sống sót: %.1f giây" % score, 34, Color.WHITE))
	var hint := _make_label("", 20, Color(1, 1, 1, 0.7))
	box.add_child(hint)

	var tw := create_tween().set_parallel(true)
	tw.tween_property(dim, "color:a", 0.7, 0.4)
	tw.tween_property(box, "modulate:a", 1.0, 0.4)

	for i in range(3, 0, -1):
		hint.text = "Quay về phòng chờ sau %d giây..." % i
		await get_tree().create_timer(1.0).timeout
		if not is_inside_tree():
			return
	get_tree().change_scene_to_file(MENU_SCENE_PATH)


func _make_label(text: String, font_size: int, color: Color) -> Label:
	var l := Label.new()
	l.text = text
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_color_override("font_color", color)
	l.add_theme_constant_override("outline_size", 10)
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	return l


# ================================================================ hình tạm khi chưa gán sprite
func _draw() -> void:
	if sprite.texture != null:
		return
	var r := fallback_radius
	draw_colored_polygon(_half_disc(r, PI * 0.5, PI * 1.5), Color("ffb547"))  # nửa trái
	draw_colored_polygon(_half_disc(r, -PI * 0.5, PI * 0.5), Color("3fd6c6")) # nửa phải
	draw_arc(Vector2.ZERO, r, 0.0, TAU, 32, Color.WHITE, 2.0)


func _half_disc(r: float, from_angle: float, to_angle: float) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for i in 17:
		var a := lerpf(from_angle, to_angle, i / 16.0)
		pts.append(Vector2(cos(a), sin(a)) * r)
	return pts


# ================================================================ phím điều khiển
## Tự tạo Input Map nếu project chưa khai báo: p1_* = WASD, p2_* = phím mũi tên.
static func ensure_input_actions() -> void:
	var keys := {
		"p1_up": KEY_W, "p1_down": KEY_S, "p1_left": KEY_A, "p1_right": KEY_D,
		"p2_up": KEY_UP, "p2_down": KEY_DOWN, "p2_left": KEY_LEFT, "p2_right": KEY_RIGHT,
	}
	for action in keys:
		if InputMap.has_action(action):
			continue
		InputMap.add_action(action)
		var ev := InputEventKey.new()
		ev.physical_keycode = keys[action]
		InputMap.action_add_event(action, ev)
