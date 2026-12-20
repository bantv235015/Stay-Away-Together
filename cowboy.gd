class_name Cowboy
extends CharacterBody2D
## Cao bồi: người chơi thật hoặc máy (chỉ có ở chế độ offline).
##
## Mô phỏng (simulate) chỉ chạy trên máy chủ phòng / máy offline. Người chơi điều khiển
## bằng cách đặt input_dir, input_charging và gọi try_dive() (dash), throw_rope(), release_rope(),
## mash(), use_grow() (skill 1), shoot() (skill 2).
##
## Hiệu ứng (bóng mờ, máu, bụi, âm thanh) chạy trong update_visuals() trên MỌI máy: so trạng thái
## khung hình này với khung trước, nên máy chủ phòng và máy thành viên thấy / nghe giống nhau.
## update_visuals() chạy trên mọi máy để đổ trạng thái vào các node vẽ sẵn trong cowboy.tscn.

signal lives_changed
signal eliminated
## Skill 2: cao bồi vừa bắn. game.gd nghe tín hiệu này để tạo viên đạn.
signal shot(from: Vector2, direction: Vector2)
## Mọi máy: cao bồi vừa mất một mạng (game.gd rung màn hình nếu đó là cao bồi của máy này).
signal hurt(eliminated: bool)
## Mọi máy: cao bồi vừa bắn một phát (game.gd cho camera giật nếu đó là cao bồi của máy này).
signal fired(direction: Vector2)

enum State { NORMAL, DIVING, RECOVERING, TIED, OUT }
enum Rope { IDLE, FLYING, HOLDING, RETRACTING }

@export var move_speed := 260.0
## Đi chậm lại khi đang vận sức ném dây.
@export var charge_move_factor := 0.6
## Đi chậm lại khi đang giữ dây một con bò (bị bò kéo nặng).
@export_range(0.1, 1.0) var holding_move_factor := 0.45

@export_group("Dash (Space / Enter)")
@export var dive_distance := 220.0
@export var dive_time := 0.3
## Thời gian hồi chiêu dash (giây), tính từ lúc bắt đầu lướt.
@export var dash_cooldown := 1.2
## Khựng lại sau khi dash (không di chuyển được), giây.
@export var dash_recover_time := 0.25
## Thời gian đứng dậy sau khi bị bò húc / trúng đạn (không di chuyển được).
@export var recover_time := 0.7

@export_group("Dây thừng")
## Giữ chuột bao lâu thì đầy lực (giây).
@export var charge_time := 1.0
@export var min_throw := 120.0
@export var max_throw := 650.0
@export var rope_speed := 1600.0
## Bán kính thòng lọng: đầu bò / người trong bán kính này tại điểm xa nhất thì trúng.
@export var loop_radius := 26.0
## Bán kính quay tối thiểu khi giữ bò, để bò không đè lên người giữ.
@export var min_hold_radius := 90.0
## Độ dài dây tối đa khi giữ bò: người chạy xa hơn thì dây căng và kéo bò theo.
@export var max_hold_radius := 650.0
@export var mash_to_escape := 5

@export_group("Kỹ năng")
## Skill 1 – Phóng to bò (E / 0): thời gian hồi (giây). Chỉ dùng được khi đang giữ bò.
@export var grow_cooldown := 8.0
## Skill 2 – Bắn súng (Space / Enter): thời gian hồi (giây).
@export var shoot_cooldown := 4.0
## Súng hiện trên tay bao lâu sau mỗi phát bắn (giây).
@export var gun_show_time := 0.45
## Đạn xuất hiện cách tâm cao bồi bao xa (đầu nòng súng).
@export var muzzle_distance := 62.0

@export_group("Hiệu ứng")
## Màu bóng mờ khi dash (Trời chạng vạng).
@export var dash_ghost_color := Color(0.31, 0.373, 0.561, 0.65)
## Bao lâu tạo một bóng mờ khi dash (giây).
@export var dash_ghost_interval := 0.03
## Lóe trắng bao lâu ngay lúc trúng đòn (giây).
@export var hit_flash_time := 0.08
## Tốc độ nhấp nháy khi bất tử (số lần mỗi giây).
@export var blink_rate := 12.0
## Độ trong suốt thấp nhất lúc nhấp nháy.
@export_range(0.0, 1.0) var blink_min_alpha := 0.2

@export_group("Mạng")
@export var max_lives := 3
## Bất tử tạm thời sau khi bị húc (giây).
@export var invulnerable_time := 2.0

@export_group("Máy (offline)")
@export var bot_speed_factor := 0.75
## Máy bị trói thì tự thoát sau khoảng thời gian này.
@export var bot_tied_time := 2.5
## Xác suất mỗi khung hình máy phi người khi bò sắp húc.
@export var bot_dive_chance := 0.08

var display_name := "Cao bồi"
## Peer điều khiển cao bồi này (1 = chủ phòng). 0 = máy.
var peer_id := 0
var is_bot := false
var arena_rect := Rect2()

var old_direction_x = 0
var lives := 3
var state: int = State.NORMAL
var rope: int = Rope.IDLE
var rope_tip := Vector2.ZERO
var held_bull: Bull = null
var mash_count := 0
var facing := Vector2.RIGHT
var invulnerable := 0.0
var input_dir := Vector2.ZERO
var input_charging := false
var moving = false
## Thời gian hồi còn lại của hai skill (giây). Máy thành viên nhận qua snapshot.
var grow_cd := 0.0
var dash_cd := 0.0
var shoot_cd := 0.0
## Súng đang hiện (giây còn lại) và hướng súng (radian).
var gun_timer := 0.0
var gun_angle := 0.0

var _state_timer := 0.0
var _dive_velocity := Vector2.ZERO
var _rope_target := Vector2.ZERO
var _bot_target := Vector2.ZERO
var _bot_timer := 0.0
var _net_pos := Vector2.ZERO
var _net_moving = false
var _net_diving = false
var _has_net := false
var _blink := 0.0
var _ghost_timer := 0.0
var _flash := 0.0
# Trạng thái khung hình trước, để nhận ra sự kiện (dash, bắn, móc bò, bị húc...)
var _fx_ready := false
var _fx_state := 0
var _fx_rope := 0
var _fx_lives := 0
var _fx_gun := 0.0

@onready var collision: CollisionShape2D = $CollisionShape2D
@onready var hurtbox: Area2D = $Hurtbox
@onready var hurtbox_shape: CollisionShape2D = $Hurtbox/CollisionShape2D
@onready var rope_line: Line2D = $Rope
@onready var loop: Line2D = $Loop
@onready var charge_bar: Range = $ChargeBar
@onready var tied_mark: Node2D = $TiedMark
@onready var tied_label: Label = $TiedLabel
@onready var name_label: Label = $NameLabel
@onready var animation_sprite: AnimatedSprite2D = $AnimatedSprite2D
@onready var gun: Node2D = get_node_or_null("Gun")
@onready var muzzle_flash: CanvasItem = get_node_or_null("Gun/Flash")

func _ready() -> void:
	add_to_group("cowboys")
	motion_mode = CharacterBody2D.MOTION_MODE_FLOATING
	_net_pos = global_position
	_bot_target = global_position


func setup(p_name: String, color: Color, p_peer_id: int, bot: bool, arena: Rect2) -> void:
	display_name = p_name
	peer_id = p_peer_id
	is_bot = bot
	arena_rect = arena
	lives = max_lives
	name_label.text = p_name


## Bán kính thân (đã tính scale của node) – dùng cho va chạm với đạn.
func body_radius() -> float:
	return (collision.shape as CircleShape2D).radius * absf(global_scale.x)


func hurt_radius() -> float:
	return (hurtbox_shape.shape as CircleShape2D).radius


func throw_distance(power: float) -> float:
	return lerpf(min_throw, max_throw, clampf(power, 0.0, 1.0))


func is_out() -> bool:
	return state == State.OUT


# ================================================================ mô phỏng (máy chủ phòng / offline)
func simulate(delta: float) -> void:
	if state == State.OUT:
		return
	invulnerable = maxf(0.0, invulnerable - delta)
	grow_cd = maxf(0.0, grow_cd - delta)
	dash_cd = maxf(0.0, dash_cd - delta)
	shoot_cd = maxf(0.0, shoot_cd - delta)
	_tick_state(delta)
	if is_bot and state == State.NORMAL:
		input_dir = _bot_think(delta)
	match state:
		State.NORMAL:
			var spd := move_speed * (bot_speed_factor if is_bot else 1.0)
			if input_charging:
				spd *= charge_move_factor
			if rope == Rope.HOLDING:
				spd *= holding_move_factor
			velocity = input_dir * spd
			if (velocity.x != 0): old_direction_x = velocity.x
			if input_dir != Vector2.ZERO:
				facing = input_dir.normalized()
			if (velocity != Vector2.ZERO): 
				animation_sprite.flip_h = old_direction_x < 0
				animation_sprite.play("walk")
				moving = true
			else: 
				animation_sprite.play("idle")
				moving = false
		State.DIVING:
			velocity = _dive_velocity
			animation_sprite.play("run")
			moving = true
		_:
			velocity = Vector2.ZERO
			animation_sprite.play("idle")
			moving = false
	move_and_slide()
	_tick_rope(delta)


func _tick_state(delta: float) -> void:
	match state:
		State.DIVING:
			_state_timer -= delta
			if _state_timer <= 0.0:
				state = State.RECOVERING
				_state_timer = dash_recover_time
		State.RECOVERING:
			_state_timer -= delta
			if _state_timer <= 0.0:
				state = State.NORMAL
		State.TIED:
			if is_bot:
				_state_timer -= delta
				if _state_timer <= 0.0:
					_untie()


## Space / Enter: dash (lướt) theo hướng đang quay mặt.
func try_dive() -> void:
	if state != State.NORMAL or dash_cd > 0.0:
		return
	dash_cd = dash_cooldown
	state = State.DIVING
	_state_timer = dive_time
	_dive_velocity = facing * dive_distance / dive_time


## Skill 1: đang giữ bò thì phóng to con bò đó. Trả về true nếu dùng được (mới tính thời gian hồi).
func use_grow() -> bool:
	if state == State.OUT or state == State.TIED or grow_cd > 0.0:
		return false
	if rope != Rope.HOLDING or not is_instance_valid(held_bull) or held_bull.holder != self:
		return false
	if not held_bull.enlarge():
		return false # bò này đã to sẵn
	grow_cd = grow_cooldown
	return true


## Skill 2: rút súng bắn về phía aim (vị trí chuột). Trả về true nếu bắn được.
func shoot(aim: Vector2) -> bool:
	if state != State.NORMAL or shoot_cd > 0.0:
		return false
	var dir := aim - global_position
	dir = dir.normalized() if dir.length() > 1.0 else facing
	shoot_cd = shoot_cooldown
	gun_timer = gun_show_time
	gun_angle = dir.angle()
	if dir.x != 0.0:
		old_direction_x = dir.x
	shot.emit(global_position + dir * muzzle_distance, dir)
	return true


## Thả chuột: thòng lọng bay về phía aim, quãng đường tuỳ lực (0..1).
func throw_rope(aim: Vector2, power: float) -> void:
	if state != State.NORMAL or rope != Rope.IDLE:
		return
	var dir := aim - global_position
	dir = dir.normalized() if dir.length() > 1.0 else facing
	_rope_target = global_position + dir * throw_distance(power)
	rope_tip = global_position
	rope = Rope.FLYING


func release_rope() -> void:
	if rope != Rope.HOLDING:
		return
	if is_instance_valid(held_bull):
		held_bull.release()
	held_bull = null
	rope = Rope.RETRACTING


## Bị trói: mỗi lần click chuột trái đếm một lần.
func mash() -> void:
	if state != State.TIED:
		return
	mash_count += 1
	if mash_count >= mash_to_escape:
		_untie()


func tie() -> void:
	if state == State.OUT:
		return
	_drop_rope()
	state = State.TIED
	mash_count = 0
	_state_timer = bot_tied_time
	velocity = Vector2.ZERO


func _untie() -> void:
	state = State.NORMAL
	mash_count = 0


## Bị bò húc. Trả về true nếu mất mạng.
func take_hit() -> bool:
	if state == State.OUT or invulnerable > 0.0:
		return false
	lives -= 1
	_drop_rope()
	if lives <= 0:
		_eliminate()
	else:
		invulnerable = invulnerable_time
		state = State.RECOVERING # bị húc ngã, phải đứng dậy
		_state_timer = recover_time
		mash_count = 0
	lives_changed.emit()
	return true


func _eliminate() -> void:
	lives = 0
	state = State.OUT
	_drop_rope()
	rope = Rope.IDLE
	gun_timer = 0.0
	collision.set_deferred("disabled", true)
	hurtbox.set_deferred("monitorable", false)
	eliminated.emit()


func _drop_rope() -> void:
	if rope == Rope.HOLDING:
		release_rope()
	elif rope == Rope.FLYING:
		rope = Rope.RETRACTING


func _tick_rope(delta: float) -> void:
	match rope:
		Rope.FLYING:
			rope_tip = rope_tip.move_toward(_rope_target, rope_speed * delta)
			if rope_tip == _rope_target:
				_resolve_rope()
		Rope.HOLDING:
			if is_instance_valid(held_bull) and held_bull.holder == self:
				rope_tip = held_bull.head_position()
			else:
				held_bull = null
				rope = Rope.RETRACTING
		Rope.RETRACTING:
			rope_tip = rope_tip.move_toward(global_position, rope_speed * 1.5 * delta)
			if rope_tip.distance_to(global_position) < 6.0:
				rope = Rope.IDLE


## Thòng lọng tới điểm xa nhất: chỉ kiểm tra trúng tại đây.
func _resolve_rope() -> void:
	var best: Bull = null
	var best_d := INF
	for node in get_tree().get_nodes_in_group("bulls"):
		var bull := node as Bull
		if bull == null or not bull.can_be_caught():
			continue
		var d := bull.head_position().distance_to(rope_tip)
		if d <= loop_radius + bull.head_radius() and d < best_d:
			best = bull
			best_d = d
	if best != null:
		held_bull = best
		best.capture(self)
		rope = Rope.HOLDING
		return
	for node in get_tree().get_nodes_in_group("cowboys"):
		var other := node as Cowboy
		if other == null or other == self or other.is_out():
			continue
		if other.global_position.distance_to(rope_tip) <= loop_radius + other.hurt_radius():
			other.tie()
			break
	rope = Rope.RETRACTING


# ================================================================ AI của máy
func _bot_think(delta: float) -> Vector2:
	# Né bò đang lao về phía mình: chạy vuông góc với hướng bò
	var threat: Bull = null
	var threat_d := 320.0
	for node in get_tree().get_nodes_in_group("bulls"):
		var bull := node as Bull
		if bull == null or bull.velocity.length() < 1.0:
			continue
		var rel := global_position - bull.global_position
		var d := rel.length()
		if d < threat_d and bull.velocity.normalized().dot(rel / maxf(d, 1.0)) > 0.6:
			threat = bull
			threat_d = d
	if threat != null:
		var away := threat.velocity.orthogonal().normalized()
		if away.dot(global_position - threat.global_position) < 0.0:
			away = -away
		facing = away
		if threat_d < 150.0 and randf() < bot_dive_chance:
			try_dive()
		return away
	# Không có nguy hiểm: lang thang tới điểm ngẫu nhiên trong sân
	_bot_timer -= delta
	if _bot_timer <= 0.0 or global_position.distance_to(_bot_target) < 24.0:
		var area := arena_rect.grow(-80.0)
		_bot_target = Vector2(randf_range(area.position.x, area.end.x), randf_range(area.position.y, area.end.y))
		_bot_timer = randf_range(1.5, 3.0)
	return (_bot_target - global_position).normalized()


# ================================================================ đồng bộ mạng
func get_snapshot() -> Array:
	return [global_position, facing, state, rope, rope_tip, lives, invulnerable > 0.0, mash_count, moving,
			grow_cd, shoot_cd, gun_timer, gun_angle, dash_cd]


func apply_snapshot(s: Array) -> void:
	_net_pos = s[0]
	if not _has_net:
		global_position = _net_pos
		_has_net = true
	facing = s[1]
	if (facing.x != 0): old_direction_x = facing.x
	var new_state: int = s[2]
	rope = s[3]
	rope_tip = s[4]
	var new_lives: int = s[5]
	invulnerable = 1.0 if s[6] else 0.0
	mash_count = s[7]
	var was_out := state == State.OUT
	state = new_state
	if new_lives != lives:
		lives = new_lives
		lives_changed.emit()
	if state == State.OUT and not was_out:
		eliminated.emit()
	_net_moving = s[8]
	_net_diving = s[2] == State.DIVING
	if s.size() >= 13:
		grow_cd = s[9]
		shoot_cd = s[10]
		if s[11] > 0.0 and (gun_timer <= 0.0 or not is_equal_approx(gun_angle, s[12])):
			gun_timer = s[11] # phát bắn mới
		gun_angle = s[12]
	if s.size() >= 14:
		dash_cd = s[13]

func client_update(delta: float) -> void:
	if _has_net:
		global_position = global_position.lerp(_net_pos, clampf(20.0 * delta, 0.0, 1.0)) 
	if _net_moving:
		animation_sprite.flip_h = old_direction_x < 0
		if _net_diving:
			animation_sprite.play("run")
		else: animation_sprite.play("walk")
	else:
		animation_sprite.flip_h = old_direction_x < 0
		animation_sprite.play("idle")
		
# ================================================================ hiển thị (mọi máy)
## show_charge: đây là cao bồi của máy này và người chơi đang giữ chuột vận sức.
## (Không hiển thị điểm rơi của dây: người chơi tự căn theo thanh lực.)
func update_visuals(delta: float, show_charge: bool, charge: float, _mouse: Vector2) -> void:
	_detect_events()
	if state == State.OUT:
		visible = false
		return
	var target_scale := Vector2.ONE
	if state == State.DIVING:
		animation_sprite.play("run")
		target_scale = Vector2(1.35, 0.75)
	elif state == State.RECOVERING:
		target_scale = Vector2(0.8, 0.8)
	_blink += delta

	var has_rope := rope != Rope.IDLE
	rope_line.visible = has_rope
	loop.visible = has_rope
	if has_rope:
		rope_line.points = PackedVector2Array([global_position, rope_tip])
		loop.global_position = rope_tip

	charge_bar.visible = show_charge
	if show_charge:
		charge_bar.value = charge

	_update_gun(delta)
	_update_dash_ghosts(delta)
	_update_blink()

	var tied := state == State.TIED
	tied_mark.visible = tied
	tied_label.visible = tied
	if tied:
		tied_label.text = "Bị trói!" if is_bot else "Click chuột trái %d/%d" % [mash_count, mash_to_escape]


## Súng (node Gun trong cowboy.tscn) hiện ra một lúc sau mỗi phát bắn, chĩa về hướng bắn.
func _update_gun(delta: float) -> void:
	if gun == null:
		return
	gun_timer = maxf(0.0, gun_timer - delta)
	gun.visible = gun_timer > 0.0
	if not gun.visible:
		return
	var left := cos(gun_angle) < 0.0
	gun.rotation = gun_angle
	gun.scale.y = -1.0 if left else 1.0 # không bị lộn ngược khi bắn sang trái
	animation_sprite.flip_h = left
	if muzzle_flash != null:
		muzzle_flash.visible = gun_timer > gun_show_time - 0.08


## So với khung hình trước để phát hiệu ứng + âm thanh đúng lúc sự kiện xảy ra.
func _detect_events() -> void:
	if not _fx_ready:
		_fx_ready = true
		_fx_state = state
		_fx_rope = rope
		_fx_lives = lives
		_fx_gun = gun_timer
		return
	var feet := global_position + Vector2(0, 40)
	if state == State.DIVING and _fx_state != State.DIVING:
		Vfx.burst(Vfx.DUST, feet, facing)
		Sfx.play("dash", global_position)
		_ghost_timer = 0.0
	if state == State.TIED and _fx_state != State.TIED:
		Sfx.play("tie", global_position)
	elif _fx_state == State.TIED and state == State.NORMAL:
		Sfx.play("untie", global_position)
	if rope == Rope.FLYING and _fx_rope != Rope.FLYING:
		Sfx.play("lasso_throw", global_position)
	if rope == Rope.HOLDING and _fx_rope != Rope.HOLDING:
		Vfx.burst(Vfx.DUST, rope_tip)
		Sfx.play("lasso_catch", rope_tip)
	if gun_timer > _fx_gun + 0.01: # phát bắn mới
		var dir := Vector2.from_angle(gun_angle)
		Vfx.burst(Vfx.SPARK, global_position + dir * muzzle_distance, -dir)
		Sfx.play("shoot", global_position)
		fired.emit(dir)
	if lives < _fx_lives:
		var out := lives <= 0
		var blood := Vfx.burst(Vfx.BLOOD, global_position)
		if out and blood != null:
			blood.scale = Vector2(1.5, 1.5)
		Sfx.play("eliminated" if out else "hit", global_position)
		_flash = hit_flash_time
		hurt.emit(out)
	_fx_state = state
	_fx_rope = rope
	_fx_lives = lives


## Dash: để lại một dải bóng mờ phía sau.
func _update_dash_ghosts(delta: float) -> void:
	_fx_gun = gun_timer
	if state != State.DIVING:
		return
	_ghost_timer -= delta
	if _ghost_timer <= 0.0:
		_ghost_timer = dash_ghost_interval
		Vfx.ghost(animation_sprite, dash_ghost_color, 0.28)


## Bất tử sau khi bị húc: lóe trắng một nhịp, rồi nhấp nháy (độ mờ lên xuống) tới khi hết bất tử.
func _update_blink() -> void:
	# self_modulate > 1 làm mọi điểm ảnh sáng hết cỡ → hình trắng đặc
	_flash = maxf(0.0, _flash - get_process_delta_time())
	animation_sprite.self_modulate = Color(8, 8, 8) if _flash > 0.0 else Color.WHITE
	if invulnerable > 0.0:
		var wave := 0.5 + 0.5 * cos(_blink * TAU * blink_rate)
		animation_sprite.modulate.a = lerpf(blink_min_alpha, 1.0, wave)
	else:
		animation_sprite.modulate.a = 1.0


# ================================================================ phím điều khiển
## Tạo Input Map nếu project chưa khai báo.
static func ensure_input_actions() -> void:
	var keys := {
		"move_left": [KEY_A, KEY_LEFT], "move_right": [KEY_D, KEY_RIGHT],
		"move_up": [KEY_W, KEY_UP], "move_down": [KEY_S, KEY_DOWN],
		"dash": [KEY_SPACE, KEY_ENTER, KEY_KP_ENTER],
		"skill_grow": [KEY_E, KEY_0, KEY_KP_0],
		"skill_shoot": [KEY_R],
	}
	for action in keys:
		if InputMap.has_action(action):
			continue
		InputMap.add_action(action)
		for key in keys[action]:
			var ev := InputEventKey.new()
			ev.physical_keycode = key
			InputMap.action_add_event(action, ev)
	var buttons := {"lasso": MOUSE_BUTTON_LEFT, "release_rope": MOUSE_BUTTON_RIGHT}
	for action in buttons:
		if InputMap.has_action(action):
			continue
		InputMap.add_action(action)
		var mb := InputEventMouseButton.new()
		mb.button_index = buttons[action]
		InputMap.action_add_event(action, mb)
