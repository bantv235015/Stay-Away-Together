class_name ShakeCamera
extends Camera2D
## Camera cố định giữa sân, có rung màn hình. Gọi shake(0..1) để rung; nhiều lần cộng dồn.
## kick(vector): giật camera một cú theo hướng (vd. ngược hướng bắn) rồi trở lại như lò xo.

## Độ lệch tối đa khi rung mạnh nhất (pixel).
@export var max_offset := 22.0
## Góc xoay tối đa khi rung mạnh nhất (độ).
@export var max_roll := 1.2
## Tốc độ hết rung (mỗi giây giảm bao nhiêu "trauma").
@export var decay := 2.2
## Tốc độ camera trở về sau cú giật (càng lớn càng nhanh).
@export var kick_return := 14.0

var _trauma := 0.0
var _kick := Vector2.ZERO
var _t := 0.0
var _noise := FastNoiseLite.new()


func _ready() -> void:
	_noise.seed = randi()
	_noise.frequency = 0.9
	ignore_rotation = false


func shake(amount: float) -> void:
	_trauma = clampf(_trauma + amount, 0.0, 1.0)


func kick(amount: Vector2) -> void:
	_kick += amount


func _process(delta: float) -> void:
	_kick = _kick.lerp(Vector2.ZERO, clampf(kick_return * delta, 0.0, 1.0))
	if _kick.length() < 0.05:
		_kick = Vector2.ZERO
	if _trauma <= 0.0:
		offset = _kick
		rotation = 0.0
		return
	_t += delta * 60.0
	_trauma = maxf(0.0, _trauma - decay * delta)
	var k := _trauma * _trauma
	offset = _kick + Vector2(_noise.get_noise_2d(_t, 0.0), _noise.get_noise_2d(0.0, _t)) * max_offset * k
	rotation = deg_to_rad(max_roll) * k * _noise.get_noise_2d(_t, 100.0)
