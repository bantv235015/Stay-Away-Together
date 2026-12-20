class_name GameAudio
extends RefCounted
## Âm lượng nhạc / hiệu ứng (bus "Music" và "SFX") + nhạc nền chạy xuyên suốt các scene.
## Không cần autoload: bus được tạo khi dùng lần đầu, âm lượng lưu ở user://settings.cfg.
##
## Nhạc: GameAudio.play_music("western") đọc res://music/western.ogg (hoặc .wav), tự lặp.

const SETTINGS_PATH := "user://settings.cfg"
const MUSIC_BUS := "Music"
const SFX_BUS := "SFX"
## Âm lượng mặc định (0..1) khi chưa có file cài đặt.
const DEFAULTS := {MUSIC_BUS: 0.55, SFX_BUS: 0.8}

static var _ready_done := false
static var _music: AudioStreamPlayer = null
static var _music_name := ""


static func ensure() -> void:
	if _ready_done:
		return
	_ready_done = true
	for bus in [MUSIC_BUS, SFX_BUS]:
		if AudioServer.get_bus_index(bus) == -1:
			AudioServer.add_bus()
			var i := AudioServer.bus_count - 1
			AudioServer.set_bus_name(i, bus)
			AudioServer.set_bus_send(i, "Master")
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS_PATH) # chưa có file thì dùng mặc định
	for bus in [MUSIC_BUS, SFX_BUS]:
		_apply(bus, float(cfg.get_value("audio", bus, DEFAULTS[bus])))


## 0..1
static func get_volume(bus: String) -> float:
	ensure()
	var i := AudioServer.get_bus_index(bus)
	if AudioServer.is_bus_mute(i):
		return 0.0
	return db_to_linear(AudioServer.get_bus_volume_db(i))


## 0..1, lưu lại ngay.
static func set_volume(bus: String, value: float) -> void:
	ensure()
	_apply(bus, value)
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS_PATH)
	cfg.set_value("audio", bus, clampf(value, 0.0, 1.0))
	cfg.save(SETTINGS_PATH)


static func _apply(bus: String, value: float) -> void:
	var i := AudioServer.get_bus_index(bus)
	value = clampf(value, 0.0, 1.0)
	AudioServer.set_bus_mute(i, value <= 0.001)
	AudioServer.set_bus_volume_db(i, linear_to_db(maxf(value, 0.001)))


## Phát nhạc nền lặp. Gọi lại cùng tên thì nhạc chạy tiếp, không bị phát lại từ đầu.
static func play_music(track: String) -> void:
	ensure()
	if _music != null and is_instance_valid(_music) and _music_name == track and _music.playing:
		return
	var stream: AudioStream = null
	for ext in ["ogg", "wav", "mp3"]:
		var path := "res://music/%s.%s" % [track, ext]
		if ResourceLoader.exists(path):
			stream = load(path)
			break
	if stream == null:
		push_warning("GameAudio: thiếu file res://music/%s.ogg" % track)
		return
	if stream is AudioStreamOggVorbis:
		(stream as AudioStreamOggVorbis).loop = true
	elif stream is AudioStreamMP3:
		(stream as AudioStreamMP3).loop = true
	elif stream is AudioStreamWAV:
		var wav := stream as AudioStreamWAV
		wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
		wav.loop_begin = 0
		wav.loop_end = int(wav.get_length() * wav.mix_rate)
	var tree := Engine.get_main_loop() as SceneTree
	if _music == null or not is_instance_valid(_music):
		_music = AudioStreamPlayer.new()
		_music.name = "MusicPlayer"
		_music.bus = MUSIC_BUS
		_music.process_mode = Node.PROCESS_MODE_ALWAYS
		tree.root.add_child.call_deferred(_music) # gốc cây: nhạc không tắt khi đổi scene
	_music.stream = stream
	_music_name = track
	if _music.is_inside_tree():
		_music.play()
	else:
		_music.ready.connect(_music.play, CONNECT_ONE_SHOT)
