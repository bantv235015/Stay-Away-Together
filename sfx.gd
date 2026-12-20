class_name Sfx
extends RefCounted
## Phát âm thanh ngắn: Sfx.play("shoot", vị_trí). Không cần autoload.
## File lấy từ res://sounds/<tên>.wav. Thay âm thanh: chép file .wav/.ogg cùng tên đè lên.
## Có vị trí → AudioStreamPlayer2D (âm thanh lệch trái/phải theo chỗ xảy ra),
## không có vị trí → AudioStreamPlayer thường (dùng cho giao diện).

## Âm lượng riêng từng tiếng (dB). Tên không có ở đây dùng 0 dB.
const VOLUME := {
	"dash": -4.0, "shoot": -2.0, "lasso_throw": -6.0, "lasso_catch": -3.0,
	"tie": -3.0, "untie": -6.0, "hit": 0.0, "eliminated": -3.0, "grow": -3.0,
	"bull_snort": -9.0, "win": -3.0, "lose": -3.0, "click": -8.0, "bullet_hit": -4.0,
}
## Tiếng hay lặp lại được đổi cao độ ngẫu nhiên ±8% cho đỡ nhàm.
const PITCH_JITTER := 0.08
## Cộng thêm vào mọi tiếng (dB). Âm lượng người chơi chỉnh nằm ở bus "SFX" (GameAudio).
static var master_db := 0.0

static var _missing := {}


static func play(sound: String, at: Variant = null, pitch := 1.0) -> void:
	GameAudio.ensure()
	var stream := _stream(sound)
	if stream == null:
		return
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null or tree.current_scene == null:
		return
	var player: Node
	if at is Vector2:
		var p2 := AudioStreamPlayer2D.new()
		p2.max_distance = 5000.0
		p2.attenuation = 0.4
		p2.panning_strength = 0.6
		p2.stream = stream
		p2.bus = GameAudio.SFX_BUS
		p2.volume_db = VOLUME.get(sound, 0.0) + master_db
		p2.pitch_scale = pitch * randf_range(1.0 - PITCH_JITTER, 1.0 + PITCH_JITTER)
		tree.current_scene.add_child(p2)
		p2.global_position = at
		p2.play()
		player = p2
	else:
		var p := AudioStreamPlayer.new()
		p.stream = stream
		p.bus = GameAudio.SFX_BUS
		p.volume_db = VOLUME.get(sound, 0.0) + master_db
		p.pitch_scale = pitch
		tree.root.add_child(p) # gốc cây: không bị cắt khi đổi scene
		p.play()
		player = p
	# Tự xoá khi phát xong (tính theo độ dài, không chờ tín hiệu finished: có driver âm thanh không phát nó)
	var length := stream.get_length() / maxf(player.get("pitch_scale"), 0.01)
	tree.create_timer(length + 0.1, true, false, true).timeout.connect(player.queue_free)


static func _stream(sound: String) -> AudioStream:
	if _missing.has(sound):
		return null
	for ext in ["ogg", "wav"]:
		var path := "res://sounds/%s.%s" % [sound, ext]
		if ResourceLoader.exists(path):
			return load(path) # Godot tự giữ bộ nhớ đệm cho tài nguyên đang dùng
	_missing[sound] = true # chỉ cảnh báo một lần
	push_warning("Sfx: thiếu file res://sounds/%s.wav" % sound)
	return null
