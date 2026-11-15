extends Node2D
## Màn hình chơi của Stay Away Together.
##
## Mục tiêu: đưa nhân vật từ StartPoint (đáy bản đồ) lên tới Goal (đỉnh bản đồ)
## mà không bị chướng ngại vật húc trúng.
##
## • Tầm nhìn là hình quạt 150° (shader trên VisionLayer/VisionMask).
##   Online: chủ phòng nhìn sang TRÁI, thành viên nhìn sang PHẢI.
##   Offline: một người chơi, bấm Space để quay góc nhìn trái ↔ phải.
## • Camera đi theo nhân vật, dừng lại ở mép bản đồ.
## • Máy chủ phòng (hoặc máy offline) quyết định sinh đá, va chạm và về đích.
## • Toàn bộ HUD / bảng kết quả được dựng sẵn trong game.tscn.

const OBSTACLE_SCENE := preload("res://obstacle.tscn")
const MENU_SCENE_PATH := "res://menu.tscn"
const FACING_RIGHT := 0.0
const FACING_LEFT := PI

@export_group("Bản đồ")
## Lấy giới hạn sàn từ các ô đã vẽ trong `ground`. Nếu `ground` chưa vẽ gì thì dùng arena_rect.
@export var use_ground_bounds := true
@export var arena_rect := Rect2(160, -2900, 960, 3500)
@export var border_thickness := 64.0
## Tự đặt StartPoint ở đáy và Goal ở đỉnh sàn đấu. Tắt nếu muốn tự đặt hai node này trong editor.
@export var auto_layout := true
@export var start_offset := 90.0
@export var goal_offset := 00.0

@export_group("Camera")
## Khoảng camera được phép đi ra ngoài sàn đấu (ngang, dọc).
@export var camera_margin := Vector2(0, 160)

@export_group("Tầm nhìn")
@export_range(30.0, 360.0) var view_angle_degrees := 150.0
## Thời gian quay góc nhìn khi bấm Space (giây).
@export var turn_time := 0.5

@export_group("Chướng ngại vật")
## Khoảng cách ngoài mép màn hình nơi chướng ngại vật xuất hiện.
@export var spawn_margin := 80.0
## Đá xuất hiện trong khoảng từ spawn_ahead phía trên tới spawn_behind phía dưới nhân vật.
@export var spawn_ahead := 260.0
@export var spawn_behind := 60.0
## Độ khó tăng dần theo quãng đường đã đi (0% → 100%).
@export var start_interval := 1.3
@export var min_interval := 0.45
@export var start_speed := 220.0
@export var max_speed := 520.0

@onready var player: Player = $Player
@onready var ground: TileMapLayer = $ground
@onready var background: Sprite2D = $background
@onready var border: StaticBody2D = $border
@onready var start_point: Marker2D = $StartPoint
@onready var goal: Area2D = $Goal
@onready var obstacles: Node2D = $Obstacles
@onready var camera: Camera2D = $Camera
@onready var vision_mask: ColorRect = %VisionMask
@onready var time_label: Label = %TimeLabel
@onready var side_label: Label = %SideLabel
@onready var sync_label: Label = %SyncLabel
@onready var info_label: Label = %InfoLabel
@onready var progress_bar: ProgressBar = %ProgressBar
@onready var result_screen: GameOverScreen = %GameOver

var running := false
var elapsed := 0.0
## Hướng nhìn hiện tại của máy này.
var facing_left := true

var _rng := RandomNumberGenerator.new()
var _spawn_timer := 0.0
var _next_obstacle_id := 0
var _facing_angle := FACING_LEFT
var _turn_tween: Tween
var _start_y := 0.0
var _goal_y := 0.0
var _leaving := false


func _ready() -> void:
	_rng.randomize()
	_compute_arena()
	_build_border_if_empty()
	#if auto_layout:
		#start_point.global_position = Vector2(arena_rect.get_center().x, arena_rect.end.y - start_offset)
		#goal.global_position = Vector2(arena_rect.get_center().x, arena_rect.position.y + goal_offset)
	_start_y = start_point.global_position.y
	_goal_y = goal.global_position.y
	player.global_position = start_point.global_position

	player.died.connect(_on_player_died)
	goal.body_entered.connect(_on_goal_body_entered)
	Network.peer_left.connect(_on_peer_left)

	_setup_camera()
	_setup_view_for_role()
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


## Tỉ lệ quãng đường đã đi từ StartPoint tới Goal (0 → 1).
func get_progress() -> float:
	var total := _start_y - _goal_y
	if absf(total) < 1.0:
		return 0.0
	return clampf((_start_y - player.global_position.y) / total, 0.0, 1.0)


# ================================================================ vòng chơi
func _begin_online_round() -> void:
	_start_round.rpc()


@rpc("authority", "call_local", "reliable")
func _start_round() -> void:
	running = true
	elapsed = 0.0
	_spawn_timer = 1.0
	_show_info("Tiến lên ĐÍCH ở phía trên cùng!")
	get_tree().create_timer(2.0).timeout.connect(func() -> void:
		if running and info_label.text.begins_with("Tiến lên"):
			_show_info(""))


func _physics_process(delta: float) -> void:
	if not running:
		return
	elapsed += delta
	if multiplayer.is_server(): # máy offline cũng là "server"
		_spawn_timer -= delta
		if _spawn_timer <= 0.0:
			var p := get_progress()
			_spawn_timer = lerpf(start_interval, min_interval, p) * _rng.randf_range(0.75, 1.25)
			_request_spawn(p)


func _process(_delta: float) -> void:
	time_label.text = "%.1f" % elapsed
	progress_bar.value = get_progress()
	if not player.is_dead:
		camera.global_position = player.global_position
	_update_vision()
	match player.sync_state:
		Player.SYNC_TOGETHER:
			sync_label.text = "ĐỒNG LÒNG ×2"
			sync_label.modulate = Color("7dff8a")
		Player.SYNC_OPPOSED:
			sync_label.text = "NGƯỢC HƯỚNG!"
			sync_label.modulate = Color("ff4f7b")
		_:
			sync_label.text = ""


func _unhandled_input(event: InputEvent) -> void:
	# Chỉ chơi offline mới được quay góc nhìn
	if Network.is_online() or not running or player.is_dead:
		return
	if event.is_action_pressed("turn"):
		_turn(not facing_left)
		get_viewport().set_input_as_handled()


func _request_spawn(progress: float) -> void:
	var view := _visible_world_rect()
	var left_edge := minf(view.position.x, arena_rect.position.x) - spawn_margin
	var right_edge := maxf(view.end.x, arena_rect.end.x) + spawn_margin
	var from_left := _rng.randf() < 0.5
	var start_x := left_edge if from_left else right_edge
	var end_x := right_edge + spawn_margin if from_left else left_edge - spawn_margin
	var y := clampf(player.global_position.y + _rng.randf_range(-spawn_ahead, spawn_behind),
		arena_rect.position.y + 20.0, arena_rect.end.y - 20.0)
	var speed := lerpf(start_speed, max_speed, progress) * _rng.randf_range(0.85, 1.15)
	_next_obstacle_id += 1
	if Network.is_online():
		_spawn_obstacle.rpc(_next_obstacle_id, start_x, end_x, y, speed)
	else:
		_spawn_obstacle(_next_obstacle_id, start_x, end_x, y, speed)


@rpc("authority", "call_local", "reliable")
func _spawn_obstacle(id: int, start_x: float, end_x: float, y: float, speed: float) -> void:
	if not running:
		return
	var obstacle: Obstacle = OBSTACLE_SCENE.instantiate()
	obstacle.name = "Obstacle_%d" % id
	obstacle.setup(Vector2(start_x, y), signf(end_x - start_x), speed, end_x)
	obstacle.game_over.connect(player.on_game_over)
	obstacles.add_child(obstacle)


# ================================================================ về đích / thua
func _on_goal_body_entered(body: Node2D) -> void:
	print("GOAL")
	if not running or not multiplayer.is_server() or not (body is Player) or player.is_dead:
		return
	if Network.is_online():
		_finish_round.rpc(elapsed)
	else:
		_finish_round(elapsed)


@rpc("authority", "call_local", "reliable")
func _finish_round(time: float) -> void:
	running = false
	_stop_world()
	result_screen.show_win(time)


func _on_player_died() -> void:
	running = false
	_stop_world()


func _stop_world() -> void:
	for obstacle in obstacles.get_children():
		obstacle.set_physics_process(false)
	_show_info("")
	# Hé lộ toàn bộ bản đồ khi trận kết thúc
	create_tween().tween_property(vision_mask, "modulate:a", 0.0, 0.6)


func _on_peer_left() -> void:
	if _leaving or player.is_dead or result_screen.visible:
		return
	_leaving = true
	running = false
	_show_info("Đồng đội đã mất kết nối.\nĐang quay về phòng chờ...")
	await get_tree().create_timer(2.5).timeout
	if is_inside_tree():
		get_tree().change_scene_to_file(MENU_SCENE_PATH)


# ================================================================ tầm nhìn hình quạt
func _setup_view_for_role() -> void:
	sync_label.text = ""
	info_label.text = ""
	if Network.is_client():
		facing_left = false
	_facing_angle = FACING_LEFT if facing_left else FACING_RIGHT
	player.look(facing_left)
	_update_side_label()


func _update_side_label() -> void:
	var side := "TRÁI" if facing_left else "PHẢI"
	if not Network.is_online():
		side_label.text = "Bạn đang nhìn bên %s · Space để quay" % side
	else:
		side_label.text = "Bạn chỉ thấy bên %s – báo cho đồng đội khi đá lao tới!" % side
	side_label.modulate = Color("ffb547") if facing_left else Color("3fd6c6")


## Quay góc nhìn, quét qua phía trên (hướng về đích) cho tự nhiên.
func _turn(to_left: bool) -> void:
	if to_left == facing_left:
		return
	facing_left = to_left
	player.look(facing_left)
	_update_side_label()
	if _turn_tween != null:
		_turn_tween.kill()
	# trái = PI, phải = 0, phía trên = -PI/2 (≡ 3PI/2)
	var from := wrapf(_facing_angle, 0.0, TAU) if not to_left else wrapf(_facing_angle, -PI, PI)
	var to := TAU if not to_left else -PI
	_facing_angle = from
	_turn_tween = create_tween()
	_turn_tween.tween_property(self, "_facing_angle", to, turn_time) \
		.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)


func _update_vision() -> void:
	var mat := vision_mask.material as ShaderMaterial
	if mat == null:
		return
	mat.set_shader_parameter("center", player.get_global_transform_with_canvas().origin)
	mat.set_shader_parameter("rect_size", vision_mask.size)
	mat.set_shader_parameter("facing", _facing_angle)
	mat.set_shader_parameter("half_angle", deg_to_rad(view_angle_degrees) * 0.5)


# ================================================================ camera
func _setup_camera() -> void:
	var view := get_viewport_rect().size / camera.zoom
	var r := arena_rect.grow_individual(camera_margin.x, camera_margin.y, camera_margin.x, camera_margin.y)
	# Sàn hẹp hơn màn hình thì giữ camera ở giữa theo chiều đó
	if r.size.x < view.x:
		r = Rect2(r.get_center().x - view.x * 0.5, r.position.y, view.x, r.size.y)
	if r.size.y < view.y:
		r = Rect2(r.position.x, r.get_center().y - view.y * 0.5, r.size.x, view.y)
	camera.limit_left = floori(r.position.x - 1000)
	camera.limit_top = floori(r.position.y - 1000)
	camera.limit_right = ceili(r.end.x + 1000)
	camera.limit_bottom = ceili(r.end.y - 300)
	camera.global_position = player.global_position
	camera.reset_smoothing()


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
#func _draw() -> void:
	#if background.texture == null:
		#draw_rect(arena_rect.grow(2000.0), Color("141a2e"))
	#if ground.tile_set == null or ground.get_used_cells().is_empty():
		#draw_rect(arena_rect, Color("222a45"))
		#var step := 64.0
		#var x := arena_rect.position.x + step
		#while x < arena_rect.end.x:
			#draw_line(Vector2(x, arena_rect.position.y), Vector2(x, arena_rect.end.y), Color("2b3456"), 1.0)
			#x += step
		#var y := arena_rect.position.y + step
		#while y < arena_rect.end.y:
			#draw_line(Vector2(arena_rect.position.x, y), Vector2(arena_rect.end.x, y), Color("2b3456"), 1.0)
			#y += step
		#draw_rect(arena_rect, Color("4a5684"), false, 4.0)


func _show_info(text: String) -> void:
	info_label.text = text
