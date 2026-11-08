extends Node2D
## Màn hình chơi của Stay Away Together.
##
## • Máy chủ phòng (hoặc máy offline) quyết định khi nào và ở đâu sinh chướng ngại vật,
##   rồi gửi lệnh sinh cho cả hai máy. Mỗi máy tự cho đá bay theo cùng thông số.
## • Online: chủ phòng chỉ thấy nửa bên TRÁI nhân vật, thành viên chỉ thấy nửa bên PHẢI.
## • Camera không đi theo nhân vật; nhân vật bị giới hạn bởi `border`.

const OBSTACLE_SCENE := preload("res://obstacle.tscn")
const MENU_SCENE_PATH := "res://menu.tscn"

@export_group("Sàn đấu")
## Lấy giới hạn sàn từ các ô đã vẽ trong `ground`. Nếu `ground` chưa vẽ gì thì dùng arena_rect.
@export var use_ground_bounds := true
@export var arena_rect := Rect2(160, 100, 960, 520)
@export var border_thickness := 64.0

@export_group("Chướng ngại vật")
## Khoảng cách ngoài mép màn hình nơi chướng ngại vật xuất hiện.
@export var spawn_margin := 80.0
## Lệch dọc ngẫu nhiên so với vị trí nhân vật lúc sinh.
@export var spawn_y_spread := 110.0
@export var start_interval := 1.2
@export var min_interval := 0.35
@export var interval_decay := 0.015
@export var start_speed := 220.0
@export var speed_gain := 4.0
@export var max_speed := 620.0

@onready var player: Player = $Player
@onready var ground: TileMapLayer = $ground
@onready var background: Sprite2D = $background
@onready var border: StaticBody2D = $border

var running := false
var elapsed := 0.0

var _rng := RandomNumberGenerator.new()
var _spawn_timer := 0.0
var _next_obstacle_id := 0
var _obstacles: Node2D
var _mask: ColorRect
var _time_label: Label
var _side_label: Label
var _sync_label: Label
var _info_label: Label
var _leaving := false


func _ready() -> void:
	_rng.randomize()
	_compute_arena()
	_build_border_if_empty()

	_obstacles = Node2D.new()
	_obstacles.name = "Obstacles"
	_obstacles.z_index = 10
	add_child(_obstacles)

	player.position = arena_rect.get_center()
	player.died.connect(_on_player_died)

	_build_vision_mask()
	_build_hud()
	Network.peer_left.connect(_on_peer_left)
	queue_redraw()

	if not Network.is_online():
		_start_round()
	elif Network.is_host():
		_show_info("Đang chờ đồng đội vào trận...")
		if Network.client_in_game:
			_begin_online_round()
		else:
			Network.client_entered_game.connect(_begin_online_round, CONNECT_ONE_SHOT)
	else:
		_show_info("Đang chờ chủ phòng bắt đầu...")
		Network.notify_entered_game()


func get_score() -> float:
	return elapsed


# ================================================================ vòng chơi
func _begin_online_round() -> void:
	_start_round.rpc()


@rpc("authority", "call_local", "reliable")
func _start_round() -> void:
	running = true
	elapsed = 0.0
	_spawn_timer = 1.0
	_show_info("")


func _physics_process(delta: float) -> void:
	if not running:
		return
	elapsed += delta
	if multiplayer.is_server(): # máy offline cũng là "server"
		_spawn_timer -= delta
		if _spawn_timer <= 0.0:
			var interval := maxf(min_interval, start_interval - elapsed * interval_decay)
			_spawn_timer = interval * _rng.randf_range(0.75, 1.25)
			_request_spawn()


func _process(_delta: float) -> void:
	_time_label.text = "%.1f" % elapsed
	_update_mask()
	match player.sync_state:
		Player.SYNC_TOGETHER:
			_sync_label.text = "ĐỒNG LÒNG ×2"
			_sync_label.add_theme_color_override("font_color", Color("7dff8a"))
		Player.SYNC_OPPOSED:
			_sync_label.text = "NGƯỢC HƯỚNG!"
			_sync_label.add_theme_color_override("font_color", Color("ff4f7b"))
		_:
			_sync_label.text = ""


func _request_spawn() -> void:
	var from_left := _rng.randf() < 0.5
	var y := clampf(player.global_position.y + _rng.randf_range(-spawn_y_spread, spawn_y_spread),
		arena_rect.position.y + 20.0, arena_rect.end.y - 20.0)
	var speed := minf(max_speed, start_speed + elapsed * speed_gain) * _rng.randf_range(0.85, 1.15)
	_next_obstacle_id += 1
	if Network.is_online():
		_spawn_obstacle.rpc(_next_obstacle_id, from_left, y, speed)
	else:
		_spawn_obstacle(_next_obstacle_id, from_left, y, speed)


@rpc("authority", "call_local", "reliable")
func _spawn_obstacle(id: int, from_left: bool, y: float, speed: float) -> void:
	if not running:
		return
	# Luôn sinh ngoài cả màn hình lẫn sàn đấu, để đá thật sự "đi từ ngoài vào"
	var view := _visible_world_rect().merge(arena_rect)
	var start_x := view.position.x - spawn_margin if from_left else view.end.x + spawn_margin
	var end_x := view.end.x + spawn_margin * 2.0 if from_left else view.position.x - spawn_margin * 2.0
	var obstacle: Obstacle = OBSTACLE_SCENE.instantiate()
	obstacle.name = "Obstacle_%d" % id
	obstacle.setup(Vector2(start_x, y), 1.0 if from_left else -1.0, speed, end_x)
	obstacle.game_over.connect(player.on_game_over)
	_obstacles.add_child(obstacle)


func _on_player_died(_score: float) -> void:
	running = false
	for obstacle in _obstacles.get_children():
		obstacle.set_physics_process(false)
	_show_info("")
	if _mask != null:
		# Hé lộ nửa còn lại để cả hai cùng thấy thứ đã húc mình
		create_tween().tween_property(_mask, "modulate:a", 0.0, 0.6)


func _on_peer_left() -> void:
	if _leaving or player.is_dead:
		return
	_leaving = true
	running = false
	_show_info("Đồng đội đã mất kết nối.\nĐang quay về phòng chờ...")
	await get_tree().create_timer(2.5).timeout
	if is_inside_tree():
		get_tree().change_scene_to_file(MENU_SCENE_PATH)


# ================================================================ sàn đấu
func _compute_arena() -> void:
	if not use_ground_bounds or ground.tile_set == null:
		return
	var used := ground.get_used_rect()
	if used.size == Vector2i.ZERO:
		return
	var half_tile := Vector2(ground.tile_set.tile_size) / 2.0
	var top_left := ground.to_global(ground.map_to_local(used.position) - half_tile)
	var bottom_right := ground.to_global(ground.map_to_local(used.end - Vector2i.ONE) + half_tile)
	arena_rect = Rect2(top_left, bottom_right - top_left)


## Nếu `border` chưa có hình va chạm nào thì tự dựng 4 bức tường bao quanh arena_rect.
func _build_border_if_empty() -> void:
	for child in border.get_children():
		if child is CollisionShape2D or child is CollisionPolygon2D:
			return
	var t := border_thickness
	var r := arena_rect
	var walls := [
		Rect2(r.position.x - t, r.position.y - t, r.size.x + 2.0 * t, t), # trên
		Rect2(r.position.x - t, r.end.y, r.size.x + 2.0 * t, t),           # dưới
		Rect2(r.position.x - t, r.position.y, t, r.size.y),                # trái
		Rect2(r.end.x, r.position.y, t, r.size.y),                         # phải
	]
	for wall: Rect2 in walls:
		var rect_shape := RectangleShape2D.new()
		rect_shape.size = wall.size
		var cs := CollisionShape2D.new()
		cs.shape = rect_shape
		cs.position = border.to_local(wall.get_center())
		border.add_child(cs)


func _visible_world_rect() -> Rect2:
	var vp := get_viewport()
	return vp.get_canvas_transform().affine_inverse() * vp.get_visible_rect()


## Hình tạm khi chưa gán ảnh nền hoặc chưa vẽ tileset, để game chạy được ngay.
func _draw() -> void:
	if background.texture == null:
		draw_rect(_visible_world_rect().grow(400.0), Color("141a2e"))
	if ground.tile_set == null or ground.get_used_cells().is_empty():
		draw_rect(arena_rect, Color("222a45"))
		var step := 64.0
		var x := arena_rect.position.x + step
		while x < arena_rect.end.x:
			draw_line(Vector2(x, arena_rect.position.y), Vector2(x, arena_rect.end.y), Color("2b3456"), 1.0)
			x += step
		var y := arena_rect.position.y + step
		while y < arena_rect.end.y:
			draw_line(Vector2(arena_rect.position.x, y), Vector2(arena_rect.end.x, y), Color("2b3456"), 1.0)
			y += step
		draw_rect(arena_rect, Color("4a5684"), false, 4.0)


# ================================================================ tầm nhìn một nửa
func _build_vision_mask() -> void:
	if not Network.is_online():
		return # offline: hai người cùng nhìn một màn hình nên không che
	_mask = ColorRect.new()
	_mask.color = Color.BLACK
	_mask.z_index = 50 # trên chướng ngại vật (10), dưới nhân vật (100)
	_mask.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_mask)


func _update_mask() -> void:
	if _mask == null:
		return
	var view := _visible_world_rect().grow(200.0)
	var w := view.size.x * 2.0
	var px := player.global_position.x
	# Chủ phòng nhìn bên trái → che bên phải; thành viên nhìn bên phải → che bên trái
	var left_x := px if Network.is_host() else px - w
	_mask.global_position = Vector2(left_x, view.position.y)
	_mask.size = Vector2(w, view.size.y)


# ================================================================ HUD
func _build_hud() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 10
	add_child(layer)
	_time_label = _make_label(layer, VERTICAL_ALIGNMENT_TOP, 44, 12.0)
	_side_label = _make_label(layer, VERTICAL_ALIGNMENT_TOP, 18, 72.0)
	_sync_label = _make_label(layer, VERTICAL_ALIGNMENT_BOTTOM, 26, 24.0)
	_info_label = _make_label(layer, VERTICAL_ALIGNMENT_CENTER, 28, 0.0)

	if not Network.is_online():
		_side_label.text = "Chơi offline: WASD và phím mũi tên cùng điều khiển một nhân vật"
	elif Network.is_host():
		_side_label.text = "Bạn chỉ thấy bên TRÁI – báo cho đồng đội khi đá lao tới từ trái!"
		_side_label.add_theme_color_override("font_color", Color("ffb547"))
	else:
		_side_label.text = "Bạn chỉ thấy bên PHẢI – báo cho đồng đội khi đá lao tới từ phải!"
		_side_label.add_theme_color_override("font_color", Color("3fd6c6"))


func _make_label(parent: Node, v_align: int, font_size: int, margin: float) -> Label:
	var l := Label.new()
	parent.add_child(l)
	l.set_anchors_preset(Control.PRESET_FULL_RECT)
	l.offset_left = 16.0
	l.offset_right = -16.0
	l.offset_top = margin
	l.offset_bottom = -margin
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.vertical_alignment = v_align
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_constant_override("outline_size", 8)
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	return l


func _show_info(text: String) -> void:
	if _info_label != null:
		_info_label.text = text
