extends Node2D

const BULL_SCENE := preload("res://bull.tscn")
const WARNING_SCENE := preload("res://edge_warning.tscn")
const BULLET_SCENE := preload("res://bullet.tscn")
const MENU_SCENE_PATH := "res://menu.tscn"
const HOST_COLOR := Color("e4572e")
const GUEST_COLOR := Color("2bb3a3")
const BOT_COLOR := Color("8d99ae")

@export_group("Bò tót")
## Số bò tối đa trong sân cùng lúc.
@export var max_bulls := 4
@export var spawn_interval := 2
@export var first_spawn_delay := 1.5
## Bò xuất hiện cách rìa sân bao xa (bên ngoài hàng rào).
@export var spawn_margin := 90.0
## Bò chạy ra khỏi sân quá khoảng này thì biến mất.
@export var despawn_margin := 260.0
## Cảnh báo ở viền màn hình bao lâu trước khi bò xuất hiện (giây).
@export var spawn_warning_time := 1.2

@export_group("Cảnh báo viền")
## Khoảng cách từ mép trái/phải màn hình tới dấu cảnh báo.
@export var warning_inset := 50.0
## Khoảng cách từ mép trên (tránh thanh tên người chơi) và mép dưới (tránh dòng hướng dẫn).
@export var warning_top_inset := 100.0
@export var warning_bottom_inset := 80.0

@export_group("Offline")
@export_range(1, 3) var offline_bot_count := 3

@export_group("Mạng")
@export var snapshot_rate := 30.0

@export_group("Rung màn hình")
## Độ rung khi cao bồi của máy này bị húc / trúng đạn (0..1).
@export_range(0.0, 1.0) var hit_shake := 0.65
## Độ rung khi cao bồi của máy này bị loại.
@export_range(0.0, 1.0) var out_shake := 1.0
## Camera giật ngược hướng bắn bao nhiêu pixel khi chính mình bắn.
@export var shoot_kick := 12.0

@export_group("Hitstop")
## Dừng hình bao lâu khi có người trúng đòn (giây thật). 0 = tắt.
@export var hitstop_time := 0.07
## Tốc độ game trong lúc dừng hình (0.05 = gần như đứng yên).
@export_range(0.0, 1.0) var hitstop_scale := 0.05

@onready var arena: ColorRect = $Arena
@onready var bulls_root: Node2D = $Bulls
@onready var cowboys_root: Node2D = $Cowboys
@onready var slots: Array[Label] = [%Slot1, %Slot2, %Slot3, %Slot4]
@onready var info_label: Label = %InfoLabel
@onready var result_panel: ResultScreen = %ResultPanel
# Các node HUD mới: lấy bằng get_node_or_null để nếu game.tscn là bản cũ thì game vẫn chạy
# và chỉ báo một lỗi rõ ràng (xem _check_scene_nodes) thay vì báo lỗi mỗi khung hình.
@onready var warnings_root: Node2D = get_node_or_null("%Warnings")
@onready var power_panel: Control = get_node_or_null("%PowerPanel")
@onready var power_bar: Range = get_node_or_null("%PowerBar")
@onready var bullets_root: Node2D = get_node_or_null("Bullets")
@onready var skill_grow_slot: SkillSlot = get_node_or_null("%SkillGrow")
@onready var skill_shoot_slot: SkillSlot = get_node_or_null("%SkillShoot")
@onready var skill_dash_slot: SkillSlot = get_node_or_null("%SkillDash")
@onready var camera: ShakeCamera = get_node_or_null("Camera")

var running := false
var arena_rect := Rect2()
var cowboys: Array[Cowboy] = []
var local_cowboy: Cowboy = null

var _rng := RandomNumberGenerator.new()
var _spawn_timer := 0.0
var _next_bull_id := 0
var _client_bulls := {} # máy thành viên: bull_id → Bull
var _client_bullets := {} # máy thành viên: bullet_id → Bullet
var _next_bullet_id := 0
var _snapshot_timer := 0.0
var _charging := false
var _charge := 0.0
var _ended := false
var _leaving := false
## Bò đã lên lịch nhưng chưa thả: {pos, dir, time}
var _pending_spawns: Array[Dictionary] = []
## Danh sách cảnh báo hiện tại: [vị trí bò, hướng chạy]. Máy thành viên nhận qua snapshot.
var _warnings: Array = []
var _warning_nodes: Array[Node2D] = []


func _ready() -> void:
	_rng.randomize()
	Engine.time_scale = 1.0
	GameAudio.play_music("western")
	Cowboy.ensure_input_actions()
	_check_scene_nodes()
	arena_rect = Rect2(arena.position, arena.size)
	_setup_cowboys()
	Network.peer_left.connect(_on_peer_left)

	if not Network.is_online():
		_start_round()
	elif Network.is_host():
		_show_info("Đang chờ đối thủ vào trận...")
		if Network.client_in_game:
			_start_round.rpc()
		else:
			Network.client_entered_game.connect(func() -> void: _start_round.rpc(), CONNECT_ONE_SHOT)
	else:
		_show_info("Đang chờ chủ phòng bắt đầu...")
		Network.notify_entered_game()


func _setup_cowboys() -> void:
	var nodes := cowboys_root.get_children()
	var count := 1 + offline_bot_count if not Network.is_online() else 2
	for i in nodes.size():
		if i < count:
			cowboys.append(nodes[i] as Cowboy)
		else:
			nodes[i].queue_free()

	if not Network.is_online():
		cowboys[0].setup(str(Network.my_profile.get("name", "Bạn")), HOST_COLOR, 1, false, arena_rect)
		for i in range(1, cowboys.size()):
			cowboys[i].setup("Máy %d" % i, BOT_COLOR, 0, true, arena_rect)
		local_cowboy = cowboys[0]
	else:
		var me := str(Network.my_profile.get("name", "Bạn"))
		var other := str(Network.peer_profile.get("name", "Đối thủ"))
		var host_name := me if Network.is_host() else other
		var guest_name := other if Network.is_host() else me
		var guest_id := Network.peer_id if Network.is_host() else multiplayer.get_unique_id()
		cowboys[0].setup(host_name, HOST_COLOR, 1, false, arena_rect)
		cowboys[1].setup(guest_name, GUEST_COLOR, guest_id, false, arena_rect)
		local_cowboy = cowboys[0] if Network.is_host() else cowboys[1]

	for c in cowboys:
		c.lives_changed.connect(_refresh_scoreboard)
		c.eliminated.connect(_refresh_scoreboard)
		c.shot.connect(_spawn_bullet.bind(c))
		c.hurt.connect(_on_cowboy_hurt.bind(c))
		c.fired.connect(_on_cowboy_fired.bind(c))
	_refresh_scoreboard()


@rpc("authority", "call_local", "reliable")
func _start_round() -> void:
	running = true
	_spawn_timer = first_spawn_delay
	_show_info("Bắt đầu! Quăng dây vào đầu bò để điều khiển nó.")
	get_tree().create_timer(2.5).timeout.connect(func() -> void:
		if running and info_label.text.begins_with("Bắt đầu"):
			_show_info(""))


# ================================================================ vòng lặp
func _physics_process(delta: float) -> void:
	if running and _charging:
		_charge = minf(1.0, _charge + delta / local_cowboy.charge_time)

	if multiplayer.is_server(): # máy chủ phòng hoặc offline
		if running:
			_feed_local_input()
			for c in cowboys:
				c.simulate(delta)
			_simulate_bulls(delta)
			_simulate_bullets(delta)
			_check_end()
			if Network.is_online():
				_snapshot_timer -= delta
				if _snapshot_timer <= 0.0:
					_snapshot_timer = 1.0 / snapshot_rate
					_rpc_snapshot.rpc(_make_snapshot())
	else:
		if running:
			_rpc_input.rpc_id(1, _read_move(), _charging)
		for c in cowboys:
			c.client_update(delta)
		for b in _client_bulls.values():
			if is_instance_valid(b):
				b.client_update(delta)
		for b in _client_bullets.values():
			if is_instance_valid(b):
				b.client_update(delta)

	if multiplayer.is_server():
		_warnings = _collect_warnings() if running else []
	_show_warnings(_warnings if running else [])
	if power_panel != null:
		power_panel.visible = _charging
	if power_bar != null:
		power_bar.value = _charge
	_update_skill_hud()

	var mouse := get_global_mouse_position()
	for c in cowboys:
		c.update_visuals(delta, c == local_cowboy and _charging, _charge, mouse)
	if _charging and (local_cowboy.state != Cowboy.State.NORMAL or local_cowboy.rope != Cowboy.Rope.IDLE):
		_charging = false # bị húc / bị trói giữa lúc vận sức


func _simulate_bulls(delta: float) -> void:
	var bounds := arena_rect.grow(despawn_margin)
	for b in bulls_root.get_children():
		var bull := b as Bull
		if bull.is_queued_for_deletion():
			continue
		bull.simulate(delta)
		if bull.mode == Bull.Mode.RUN and not bounds.has_point(bull.global_position):
			bull.queue_free()
	# Bò đã báo trước: hết thời gian cảnh báo thì thả vào
	for i in range(_pending_spawns.size() - 1, -1, -1):
		_pending_spawns[i]["time"] -= delta
		if _pending_spawns[i]["time"] <= 0.0:
			_launch_bull(_pending_spawns[i]["pos"], _pending_spawns[i]["dir"])
			_pending_spawns.remove_at(i)
	_spawn_timer -= delta
	if _spawn_timer <= 0.0:
		_spawn_timer = spawn_interval * _rng.randf_range(0.7, 1.3)
		var alive := _pending_spawns.size()
		for b in bulls_root.get_children():
			if not b.is_queued_for_deletion():
				alive += 1
		if alive < max_bulls:
			_spawn_bull()


## Bò vào từ một trong 4 rìa sân, chạy thẳng vuông góc với rìa đó (song song trục x hoặc y).
## Bò chưa xuất hiện ngay mà được báo trước ở viền màn hình trong spawn_warning_time giây.
func _spawn_bull() -> void:
	var r := arena_rect
	var pos := Vector2.ZERO
	var dir := Vector2.ZERO
	match _rng.randi_range(0, 3):
		0:
			pos = Vector2(_rng.randf_range(r.position.x + 60.0, r.end.x - 60.0), r.position.y - spawn_margin)
			dir = Vector2.DOWN
		1:
			pos = Vector2(_rng.randf_range(r.position.x + 60.0, r.end.x - 60.0), r.end.y + spawn_margin)
			dir = Vector2.UP
		2:
			pos = Vector2(r.position.x - spawn_margin, _rng.randf_range(r.position.y + 60.0, r.end.y - 60.0))
			dir = Vector2.RIGHT
		_:
			pos = Vector2(r.end.x + spawn_margin, _rng.randf_range(r.position.y + 60.0, r.end.y - 60.0))
			dir = Vector2.LEFT
	_pending_spawns.append({"pos": pos, "dir": dir, "time": spawn_warning_time})


func _launch_bull(pos: Vector2, dir: Vector2) -> void:
	var bull: Bull = BULL_SCENE.instantiate()
	_next_bull_id += 1
	bull.bull_id = _next_bull_id
	bull.name = "Bull_%d" % _next_bull_id
	bulls_root.add_child(bull)
	bull.launch(pos, dir)


# ================================================================ đạn (skill 2)
## Máy chủ phòng / offline: cao bồi vừa bắn (tín hiệu Cowboy.shot).
func _spawn_bullet(from: Vector2, direction: Vector2, shooter: Cowboy) -> void:
	if bullets_root == null:
		return
	var bullet: Bullet = BULLET_SCENE.instantiate()
	_next_bullet_id += 1
	bullet.bullet_id = _next_bullet_id
	bullet.name = "Bullet_%d" % _next_bullet_id
	bullets_root.add_child(bullet)
	bullet.fire(from, direction, shooter)


func _simulate_bullets(delta: float) -> void:
	if bullets_root == null:
		return
	for b in bullets_root.get_children():
		var bullet := b as Bullet
		if bullet == null or bullet.is_queued_for_deletion():
			continue
		if not bullet.simulate(delta):
			bullet.queue_free()


# ================================================================ input
func _read_move() -> Vector2:
	return Input.get_vector("move_left", "move_right", "move_up", "move_down")


func _feed_local_input() -> void:
	if local_cowboy == null:
		return
	local_cowboy.input_dir = _read_move()
	local_cowboy.input_charging = _charging


func _unhandled_input(event: InputEvent) -> void:
	if not running or local_cowboy == null or local_cowboy.is_out():
		return
	if event.is_action_pressed("dash"):
		_send_command("dive")
	elif event.is_action_pressed("skill_grow"):
		_send_command("grow")
	elif event.is_action_pressed("skill_shoot"):
		_send_shoot(get_global_mouse_position())
	elif event.is_action_pressed("lasso"):
		if local_cowboy.state == Cowboy.State.TIED:
			_send_command("mash")
		elif local_cowboy.rope == Cowboy.Rope.HOLDING:
			_send_command("release")
		elif local_cowboy.rope == Cowboy.Rope.IDLE and local_cowboy.state == Cowboy.State.NORMAL:
			_charging = true
			_charge = 0.0
	elif event.is_action_released("lasso") and _charging:
		_charging = false
		_send_throw(get_global_mouse_position(), _charge)
	elif event.is_action_pressed("release_rope"):
		_send_command("release")


func _send_command(command: String) -> void:
	if multiplayer.is_server():
		_apply_command(local_cowboy, command)
	else:
		_rpc_command.rpc_id(1, command)


func _send_throw(aim: Vector2, power: float) -> void:
	if multiplayer.is_server():
		local_cowboy.throw_rope(aim, power)
	else:
		_rpc_throw.rpc_id(1, aim, power)


func _send_shoot(aim: Vector2) -> void:
	if multiplayer.is_server():
		local_cowboy.shoot(aim)
	else:
		_rpc_shoot.rpc_id(1, aim)


func _apply_command(cowboy: Cowboy, command: String) -> void:
	match command:
		"grow":
			cowboy.use_grow()
		"dive":
			cowboy.try_dive()
		"mash":
			cowboy.mash()
		"release":
			cowboy.release_rope()


func _cowboy_of_sender() -> Cowboy:
	var sender := multiplayer.get_remote_sender_id()
	for c in cowboys:
		if c.peer_id == sender and not c.is_bot:
			return c
	return null


@rpc("any_peer", "call_remote", "unreliable_ordered")
func _rpc_input(move: Vector2, charging: bool) -> void:
	var c := _cowboy_of_sender()
	if c != null:
		c.input_dir = move.limit_length(1.0)
		c.input_charging = charging


@rpc("any_peer", "call_remote", "reliable")
func _rpc_command(command: String) -> void:
	var c := _cowboy_of_sender()
	if c != null and running:
		_apply_command(c, command)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_throw(aim: Vector2, power: float) -> void:
	var c := _cowboy_of_sender()
	if c != null and running:
		c.throw_rope(aim, power)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_shoot(aim: Vector2) -> void:
	var c := _cowboy_of_sender()
	if c != null and running:
		c.shoot(aim)


# ================================================================ đồng bộ trạng thái
func _make_snapshot() -> Array:
	var cs := []
	for c in cowboys:
		cs.append(c.get_snapshot())
	var bs := []
	for b in bulls_root.get_children():
		var bull := b as Bull
		if not bull.is_queued_for_deletion():
			bs.append([bull.bull_id, bull.global_position, bull.rotation, bull.mode, bull.big])
	var shots := []
	if bullets_root != null:
		for b in bullets_root.get_children():
			var bullet := b as Bullet
			if bullet != null and not bullet.is_queued_for_deletion():
				shots.append([bullet.bullet_id, bullet.global_position, bullet.velocity])
	return [cs, bs, _warnings, shots]


@rpc("authority", "call_remote", "unreliable_ordered")
func _rpc_snapshot(data: Array) -> void:
	var cs: Array = data[0]
	_warnings = data[2]
	for i in mini(cowboys.size(), cs.size()):
		cowboys[i].apply_snapshot(cs[i])
	var seen := {}
	for entry in data[1]:
		var id: int = entry[0]
		seen[id] = true
		var bull: Bull = _client_bulls.get(id)
		if bull == null or not is_instance_valid(bull):
			bull = BULL_SCENE.instantiate()
			bull.bull_id = id
			bull.name = "Bull_%d" % id
			bulls_root.add_child(bull)
			_client_bulls[id] = bull
		bull.apply_snapshot(entry[1], entry[2], entry[3], entry[4] if entry.size() > 4 else false)
	for id in _client_bulls.keys():
		if not seen.has(id):
			var gone: Bull = _client_bulls[id]
			if is_instance_valid(gone):
				gone.queue_free()
			_client_bulls.erase(id)
	if data.size() > 3:
		_sync_client_bullets(data[3])


## Máy thành viên: tạo / xoá viên đạn theo snapshot; giữa hai snapshot đạn tự bay thẳng.
func _sync_client_bullets(list: Array) -> void:
	if bullets_root == null:
		return
	var seen := {}
	for entry in list:
		var id: int = entry[0]
		seen[id] = true
		var bullet: Bullet = _client_bullets.get(id)
		if bullet == null or not is_instance_valid(bullet):
			bullet = BULLET_SCENE.instantiate()
			bullet.bullet_id = id
			bullet.name = "Bullet_%d" % id
			bullets_root.add_child(bullet)
			_client_bullets[id] = bullet
		bullet.apply_snapshot(entry[1], entry[2])
	for id in _client_bullets.keys():
		if not seen.has(id):
			var gone: Bullet = _client_bullets[id]
			if is_instance_valid(gone):
				gone.queue_free()
			_client_bullets.erase(id)


# ================================================================ thắng / thua
func _check_end() -> void:
	if _ended:
		return
	var alive: Array[int] = []
	for i in cowboys.size():
		if not cowboys[i].is_out():
			alive.append(i)
	if not Network.is_online():
		if local_cowboy.is_out():
			_end_round(-1, "Bạn đã hết mạng.")
		elif alive.size() == 1:
			_end_round(0, "Bạn là cao bồi cuối cùng trụ lại!")
		return
	if alive.size() <= 1:
		var winner := alive[0] if alive.size() == 1 else -1
		var detail := ("%s là cao bồi cuối cùng trụ lại." % cowboys[winner].display_name) if winner >= 0 else "Cả hai cùng bị loại."
		_end_round.rpc(winner, detail)


@rpc("authority", "call_local", "reliable")
func _end_round(winner_index: int, detail: String) -> void:
	if _ended:
		return
	_ended = true
	running = false
	_charging = false
	_warnings = []
	var won := winner_index >= 0 and cowboys[winner_index] == local_cowboy
	result_panel.show_result("BẠN THẮNG!" if won else "BẠN THUA!", detail, won)


func _on_peer_left() -> void:
	if _leaving or _ended:
		return
	_leaving = true
	running = false
	_show_info("Đối thủ đã mất kết nối. Đang quay về phòng chờ...")
	await get_tree().create_timer(2.5).timeout
	if is_inside_tree():
		get_tree().change_scene_to_file(MENU_SCENE_PATH)


# ================================================================ HUD
func _refresh_scoreboard() -> void:
	for i in slots.size():
		if i >= cowboys.size():
			slots[i].visible = false
			continue
		var c := cowboys[i]
		slots[i].visible = true
		var tag := " (bạn)" if c == local_cowboy else ""
		slots[i].text = ("%s%s: BỊ LOẠI" % [c.display_name, tag]) if c.is_out() else ("%s%s: %d mạng" % [c.display_name, tag, c.lives])


## Rung màn hình chỉ trên máy của người bị húc (mỗi máy tự nhận ra cao bồi của mình mất mạng).
func _on_cowboy_hurt(eliminated: bool, cowboy: Cowboy) -> void:
	if cowboy == local_cowboy and camera != null:
		camera.shake(out_shake if eliminated else hit_shake)
	_hitstop(hitstop_time * (1.6 if eliminated else 1.0))


func _on_cowboy_fired(direction: Vector2, cowboy: Cowboy) -> void:
	if cowboy == local_cowboy and camera != null:
		camera.kick(-direction * shoot_kick)


## Dừng hình chớp nhoáng cho cú va chạm có lực. Mỗi máy tự dừng hình của mình;
## trên máy chủ phòng mô phỏng cũng chậm theo nên hai bên vẫn khớp nhau.
var _hitstop_token := 0
var _hitstop_end := 0.0
func _hitstop(seconds: float) -> void:
	if seconds <= 0.0:
		return
	var now := Time.get_ticks_usec() / 1000000.0
	if now + seconds <= _hitstop_end:
		return # đang dừng hình lâu hơn rồi
	_hitstop_end = now + seconds
	_hitstop_token += 1
	var token := _hitstop_token
	Engine.time_scale = hitstop_scale
	await get_tree().create_timer(seconds, true, false, true).timeout
	if token == _hitstop_token: # không có lần dừng hình mới nào chen vào
		Engine.time_scale = 1.0


func _exit_tree() -> void:
	Engine.time_scale = 1.0 # rời trận giữa lúc dừng hình


## Ô skill ở góc dưới trái: thời gian hồi của cao bồi máy này.
func _update_skill_hud() -> void:
	if local_cowboy == null:
		return
	var alive := running and not local_cowboy.is_out()
	var free_hands := alive and local_cowboy.state == Cowboy.State.NORMAL
	if skill_grow_slot != null:
		var holding := alive and local_cowboy.rope == Cowboy.Rope.HOLDING
		skill_grow_slot.set_state(local_cowboy.grow_cd, local_cowboy.grow_cooldown, holding)
	if skill_shoot_slot != null:
		skill_shoot_slot.set_state(local_cowboy.shoot_cd, local_cowboy.shoot_cooldown, free_hands)
	if skill_dash_slot != null:
		skill_dash_slot.set_state(local_cowboy.dash_cd, local_cowboy.dash_cooldown, free_hands)


func _show_info(text: String) -> void:
	info_label.text = text


# ================================================================ kiểm tra scene
## Báo một lần nếu game.tscn thiếu node mà code cần (thường do còn dùng game.tscn bản cũ).
func _check_scene_nodes() -> void:
	var missing := PackedStringArray()
	if warnings_root == null:
		missing.append("HUD/Warnings (Node2D, Access as Unique Name)")
	if power_panel == null:
		missing.append("HUD/PowerPanel (Access as Unique Name)")
	if power_bar == null:
		missing.append("HUD/PowerPanel/VBox/PowerBar (Range, Access as Unique Name)")
	if bullets_root == null:
		missing.append("Bullets (Node2D, con trực tiếp của Game)")
	if camera == null:
		missing.append("Camera (Camera2D gắn shake_camera.gd, con trực tiếp của Game)")
	if skill_grow_slot == null or skill_shoot_slot == null or skill_dash_slot == null:
		missing.append("HUD/SkillBar/SkillDash + SkillGrow + SkillShoot (skill_slot.tscn, Access as Unique Name)")
	if not missing.is_empty():
		push_error("game.tscn thiếu node: %s. Có thể game.tscn đang là bản cũ: hãy chép game.tscn mới (đóng tab game.tscn trong editor trước khi chép)." % ", ".join(missing))


# ================================================================ cảnh báo viền
## Máy chủ phòng / offline: bò sắp xuất hiện + bò đang chạy vào nhưng chưa vào hẳn trong sân.
func _collect_warnings() -> Array:
	var list := []
	for p in _pending_spawns:
		list.append([p["pos"], p["dir"]])
	var center := arena_rect.get_center()
	for b in bulls_root.get_children():
		var bull := b as Bull
		if bull == null or bull.is_queued_for_deletion() or bull.mode != Bull.Mode.RUN:
			continue
		if arena_rect.has_point(bull.head_position()):
			continue
		if (center - bull.global_position).dot(bull.velocity) <= 0.0:
			continue # đang chạy ra ngoài, không cần cảnh báo
		list.append([bull.global_position, bull.velocity.normalized()])
	return list


## Mọi máy: đặt dấu cảnh báo ở viền màn hình, gần chỗ bò sẽ chạy vào.
func _show_warnings(list: Array) -> void:
	if warnings_root == null:
		return
	while _warning_nodes.size() < list.size():
		var w := WARNING_SCENE.instantiate() as Node2D
		warnings_root.add_child(w)
		_warning_nodes.append(w)
	var view := get_viewport().get_visible_rect().size
	var to_screen := get_viewport().get_canvas_transform()
	for i in _warning_nodes.size():
		var w := _warning_nodes[i]
		w.visible = i < list.size()
		if not w.visible:
			continue
		var p: Vector2 = to_screen * (list[i][0] as Vector2)
		p.x = clampf(p.x, warning_inset, view.x - warning_inset)
		p.y = clampf(p.y, warning_top_inset, view.y - warning_bottom_inset)
		w.call("point", p, list[i][1])
