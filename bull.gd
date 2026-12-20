class_name Bull
extends Area2D
## Bò tót. Hình vẽ trong bull.tscn quay mặt sang +x; node quay theo hướng chạy.
##
## RUN : chạy thẳng với vận tốc không đổi (khi mới vào sân luôn song song trục x hoặc y).
## HELD: bị thòng lọng móc vào đầu → chạy vòng tròn quanh người giữ dây, tốc độ dài giữ nguyên.
##       Người giữ dây di chuyển thì bò KHÔNG bị dịch theo: mỗi khung hình độ dài dây
##       được tính lại bằng khoảng cách thật, quỹ đạo đổi tâm và bán kính theo.
##       Chỉ khi dây căng tới max_hold_radius (cowboy.gd) thì bò mới bị kéo theo.
## Khi người giữ thả dây: bò lao đi theo hướng tiếp tuyến của vòng tròn tại điểm đó.
##
## Chỉ máy chủ phòng (hoặc máy offline) gọi simulate(); máy thành viên chỉ nhận vị trí.

enum Mode { RUN, HELD }

@export var speed := 500.0
## Sau khi được thả, bò không húc người vừa thả trong khoảng thời gian này (giây).
@export var release_grace := 0.6
## Skill 1 (Phóng to bò): bò bị phóng to bao nhiêu lần. Giữ nguyên tới khi bò chạy khỏi sân và biến mất.
@export var grow_scale := 1.5
## Thời gian hiệu ứng phóng to (giây). Bò đứng khựng lại trong lúc này rồi mới chạy tiếp.
@export var grow_time := 0.45
## Số bóng mờ nở ra trong lúc phóng to.
@export var grow_ghosts := 3
## Màu bóng mờ khi phóng to (Cát sáng).
@export var grow_ghost_color := Color(0.933, 0.839, 0.639, 0.7)

var bull_id := 0
var mode: int = Mode.RUN
var velocity := Vector2.ZERO
var holder: Cowboy = null
## Đã bị phóng to bằng skill 1 (đồng bộ qua mạng).
var big := false

var _angle := 0.0
var _radius := 100.0
var _spin := 1.0
var _grace_cowboy: Cowboy = null
var _grace := 0.0
var _net_pos := Vector2.ZERO
var _net_rot := 0.0
var _has_net := false
## Máy chủ: bò còn đứng khựng bao lâu (giây).
var _grow_pause := 0.0
## Mọi máy: tiến độ hiệu ứng phóng to (-1 = không chạy).
var _grow_t := -1.0
var _was_big := false
var _ghosts_done := 0
var _snort_done := false

@onready var head: Area2D = $Head
@onready var head_shape: CollisionShape2D = $Head/CollisionShape2D
@onready var held_ring: Line2D = $HeldRing
## Bụi tung sau chân khi bò chạy (tuỳ chọn: không có node này thì bỏ qua).
@onready var dust_trail: CPUParticles2D = get_node_or_null("DustTrail")
var _last_pos := Vector2.INF


func _ready() -> void:
	add_to_group("bulls")
	monitoring = multiplayer.is_server() # chỉ máy chủ phòng kiểm tra húc


func launch(start_position: Vector2, direction: Vector2) -> void:
	global_position = start_position
	velocity = direction.normalized() * speed
	rotation = velocity.angle()


func head_position() -> Vector2:
	return head.global_position


func head_radius() -> float:
	return (head_shape.shape as CircleShape2D).radius * absf(scale.x)


## Skill 1: phóng to bò. Trả về false nếu bò đã to sẵn.
func enlarge() -> bool:
	if big:
		return false
	big = true
	_grow_pause = grow_time
	return true


## Mọi máy: hiệu ứng phóng to khi big vừa chuyển sang true (máy thành viên nhận qua snapshot).
## Kích thước nảy quá đà một chút rồi về đúng grow_scale; vài bóng mờ nở ra quanh bò.
func _process(delta: float) -> void:
	if not _snort_done and is_inside_tree():
		_snort_done = true
		Sfx.play("bull_snort", global_position)
	if big and not _was_big:
		_grow_t = 0.0
		_ghosts_done = 0
		Sfx.play("grow", global_position)
		Vfx.burst(Vfx.DUST, global_position)
	_was_big = big
	if _grow_t < 0.0:
		scale = Vector2.ONE * (grow_scale if big else 1.0)
		return
	_grow_t += delta
	var u := clampf(_grow_t / grow_time, 0.0, 1.0)
	scale = Vector2.ONE * lerpf(1.0, grow_scale, _ease_out_back(u))
	# bóng mờ: chụp hình bò ở kích thước hiện tại rồi cho nở to và mờ dần
	while _ghosts_done < grow_ghosts and u >= float(_ghosts_done) / grow_ghosts:
		_ghosts_done += 1
		Vfx.ghost(self, grow_ghost_color, 0.4, 1.35)
	if u >= 1.0:
		_grow_t = -1.0
		scale = Vector2.ONE * grow_scale


## Mọi máy: chỉ tung bụi khi bò thật sự đang chạy (đứng khựng lúc phóng to thì ngưng).
## Chạy theo nhịp vật lý vì vị trí bò chỉ đổi trong nhịp vật lý (game.gd).
func _physics_process(_delta: float) -> void:
	_update_dust_trail()


func _update_dust_trail() -> void:
	if dust_trail == null:
		return
	var moving := _last_pos != Vector2.INF and global_position.distance_to(_last_pos) > 0.5
	_last_pos = global_position
	dust_trail.emitting = moving and _grow_t < 0.0


static func _ease_out_back(x: float) -> float:
	const C1 := 2.6 # độ nảy quá đà
	const C3 := C1 + 1.0
	return 1.0 + C3 * pow(x - 1.0, 3) + C1 * pow(x - 1.0, 2)


## Độ dài dây hiện tại khi đang bị giữ.
func rope_length() -> float:
	return _radius


func can_be_caught() -> bool:
	return mode == Mode.RUN


## Thòng lọng của cowboy móc trúng đầu bò.
func capture(cowboy: Cowboy) -> void:
	holder = cowboy
	mode = Mode.HELD
	var r := global_position - cowboy.global_position
	_radius = maxf(r.length(), cowboy.min_hold_radius * scale.x)
	_angle = r.angle()
	# Quay cùng chiều với hướng bò đang chạy để chuyển động liền mạch
	var tangent := Vector2.from_angle(_angle + PI * 0.5)
	_spin = 1.0 if velocity.dot(tangent) >= 0.0 else -1.0
	held_ring.visible = true


## Người giữ thả dây: velocity lúc này đã là vận tốc tiếp tuyến → bò lao thẳng theo hướng đó.
func release() -> void:
	if mode != Mode.HELD:
		return
	mode = Mode.RUN
	_grace_cowboy = holder
	_grace = release_grace
	holder = null
	held_ring.visible = false


func simulate(delta: float) -> void:
	_grace = maxf(0.0, _grace - delta)
	if _grow_pause > 0.0:
		# Vừa phóng to: đứng khựng một nhịp (không chạy, không quay vòng), vẫn húc người chạm vào
		_grow_pause -= delta
		_check_hits()
		return
	if mode == Mode.HELD and (not is_instance_valid(holder) or holder.held_bull != self):
		release()
	if mode == Mode.HELD:
		var center := holder.global_position
		var r := global_position - center
		# Dây dài lại theo khoảng cách thật: người di chuyển không kéo bò theo,
		# chỉ đổi tâm và bán kính vòng quay (trong giới hạn min/max của dây).
		# Bò to thì bán kính quay tối thiểu cũng lớn theo để thân bò không đè lên người giữ
		var min_r := holder.min_hold_radius * scale.x
		_radius = clampf(r.length(), min_r, maxf(min_r, holder.max_hold_radius))
		_angle = r.angle() + _spin * speed / _radius * delta
		global_position = center + Vector2.from_angle(_angle) * _radius
		velocity = Vector2.from_angle(_angle + _spin * PI * 0.5) * speed
	else:
		global_position += velocity * delta
	rotation = velocity.angle()
	_check_hits()


func _check_hits() -> void:
	for body in get_overlapping_bodies():
		var cowboy := body as Cowboy
		if cowboy == null: # or cowboy == holder:
			continue
		#if cowboy == _grace_cowboy and _grace > 0.0:
			#continue
		cowboy.take_hit()

# ================================================================ máy thành viên
func apply_snapshot(pos: Vector2, rot: float, snapshot_mode: int, snapshot_big := false) -> void:
	_net_pos = pos
	_net_rot = rot
	mode = snapshot_mode
	big = snapshot_big
	held_ring.visible = mode == Mode.HELD
	if not _has_net:
		global_position = pos
		rotation = rot
		_has_net = true


func client_update(delta: float) -> void:
	var w := clampf(20.0 * delta, 0.0, 1.0)
	global_position = global_position.lerp(_net_pos, w)
	rotation = lerp_angle(rotation, _net_rot, w)
