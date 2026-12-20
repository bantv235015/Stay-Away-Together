extends Control
## Menu chính kiêm phòng chờ (lobby).
## Toàn bộ giao diện được dựng trong menu.tscn bằng trình kéo thả của Godot;
## script này chỉ nối tín hiệu nút bấm với Network và đổ dữ liệu vào các node.
##
## Mở game là máy tự tạo phòng, ID phòng hiện ngay trên màn hình.
## Play: một mình → chơi offline; chủ phòng có đồng đội → bắt đầu; thành viên → sẵn sàng.
## Join: nhập ID của bạn bè để vào phòng họ; khi đang là thành viên thì nút thành Leave.

const SceneCheck := preload("res://scene_check.gd")
const COLOR_LEFT := Color("e4572e")  # chủ phòng – cao bồi đỏ
const COLOR_RIGHT := Color("2bb3a3") # thành viên – cao bồi xanh
const COLOR_EMPTY := Color(0, 0, 0, 0)
const STATUS_COLORS := [
	Color(0.35, 0.35, 0.35), # INFO
	Color(0.62, 0.45, 0.0),  # WAIT
	Color(0.1, 0.55, 0.2),   # OK
	Color(0.8, 0.15, 0.15),  # ERROR
]

@onready var host_card: PlayerCard = %HostCard
@onready var guest_card: PlayerCard = %GuestCard
@onready var id_button: Button = %IdButton
@onready var play_button: Button = %PlayButton
@onready var code_input: LineEdit = %CodeInput
@onready var join_button: Button = %JoinButton
@onready var status_label: Label = %StatusLabel
# Thanh âm lượng (VolumePanel trong menu.tscn). Lấy kiểu "or_null" để menu.tscn bản cũ vẫn chạy.
@onready var music_slider: Range = get_node_or_null("%MusicSlider")
@onready var sfx_slider: Range = get_node_or_null("%SfxSlider")
var _sfx_preview_at := 0


func _ready() -> void:
	Network.status_changed.connect(_on_status_changed)
	Network.lobby_changed.connect(_refresh)
	id_button.pressed.connect(_on_id_pressed)
	play_button.pressed.connect(_on_play_pressed)
	join_button.pressed.connect(_on_join_pressed)
	code_input.text_submitted.connect(func(_t: String) -> void: _on_join_pressed())
	code_input.text_changed.connect(_on_code_changed)
	host_card.name_changed.connect(Network.set_profile_name)
	guest_card.name_changed.connect(Network.set_profile_name)
	_setup_volume()

	if not Network.is_online():
		# vừa mở game, vừa chơi offline xong, hoặc vừa mất kết nối → mở phòng của mình
		Network.host_own_room()
	elif Network.has_peer():
		if Network.is_host():
			Network.set_status("Ván mới: chờ đồng đội bấm Ready rồi bấm Play.")
		else:
			Network.set_status("Ván mới: bấm Ready khi bạn muốn chơi tiếp.")
	_on_status_changed(Network.last_status, Network.last_level)
	_refresh()
	#_check_scenes()


## Đối chiếu các .tscn với code (scene_check.gd). Chỉ chạy một lần mỗi lần mở game.
#static var _scenes_checked := false
#func _check_scenes() -> void:
	#if _scenes_checked:
		#return
	#_scenes_checked = true
	#var problems: PackedStringArray = SceneCheck.run()
	#if problems.is_empty():
		#return
	#for p in problems:
		#push_error("[Kiểm tra scene] " + p)
	#Network.set_status("Scene và code chưa khớp (%d lỗi), xem cửa sổ Output. Lỗi đầu tiên: %s" % [problems.size(), problems[0]], 3)


## Nhạc nền + hai thanh âm lượng (giá trị lưu ở user://settings.cfg, xem game_audio.gd).
func _setup_volume() -> void:
	GameAudio.play_music("western")
	if music_slider != null:
		music_slider.set_value_no_signal(GameAudio.get_volume(GameAudio.MUSIC_BUS))
		music_slider.value_changed.connect(func(v: float) -> void: GameAudio.set_volume(GameAudio.MUSIC_BUS, v))
	if sfx_slider != null:
		sfx_slider.set_value_no_signal(GameAudio.get_volume(GameAudio.SFX_BUS))
		sfx_slider.value_changed.connect(_on_sfx_volume_changed)


func _on_sfx_volume_changed(v: float) -> void:
	GameAudio.set_volume(GameAudio.SFX_BUS, v)
	if Time.get_ticks_msec() - _sfx_preview_at > 120: # nghe thử, không phát dồn dập khi kéo
		_sfx_preview_at = Time.get_ticks_msec()
		Sfx.play("click")


func _refresh() -> void:
	var client := Network.is_client()
	var has_peer := Network.has_peer()
	var me := str(Network.my_profile.get("name", ""))
	var peer := str(Network.peer_profile.get("name", "..."))

	id_button.text = "ID: " + (Network.room_id if Network.room_id != "" else "....")

	# Nút Play đổi vai trò theo trạng thái phòng
	if client:
		play_button.text = "Cancel" if Network.guest_ready else "Ready"
		play_button.disabled = not has_peer
	elif has_peer:
		play_button.text = "Play" if Network.guest_ready else "Waiting..."
		play_button.disabled = not Network.guest_ready
	else:
		play_button.text = "Play"
		play_button.disabled = false

	join_button.text = "Leave" if client else "Join"
	code_input.editable = not client
	if client:
		code_input.text = Network.room_id

	# Thẻ trái luôn là chủ phòng (cao bồi đỏ), thẻ phải là thành viên (cao bồi xanh)
	if client:
		host_card.set_player(peer if has_peer else "Đang kết nối...", "Chủ phòng · cao bồi đỏ", "",
			COLOR_LEFT if has_peer else COLOR_EMPTY, false)
		guest_card.set_player(me, "Bạn · cao bồi xanh",
			"Đã sẵn sàng" if Network.guest_ready else "Chưa sẵn sàng", COLOR_RIGHT, true)
	else:
		host_card.set_player(me, "Bạn · chủ phòng · cao bồi đỏ", "", COLOR_LEFT, true)
		if has_peer:
			guest_card.set_player(peer, "Thành viên · cao bồi xanh",
				"Đã sẵn sàng" if Network.guest_ready else "Chưa sẵn sàng", COLOR_RIGHT, false)
		else:
			guest_card.set_player("...", "Đang chờ người chơi thứ hai...", "", COLOR_EMPTY, false)


func _on_play_pressed() -> void:
	Sfx.play("click")
	if Network.is_client():
		Network.set_ready(not Network.guest_ready)
	elif Network.has_peer():
		Network.start_game()
	else:
		Network.start_offline()


func _on_join_pressed() -> void:
	Sfx.play("click")
	if Network.is_client():
		Network.leave_room(false)
		Network.host_own_room()
		Network.set_status("Đã rời phòng, quay về phòng của bạn.")
	else:
		Network.join_room(code_input.text)


func _on_id_pressed() -> void:
	Sfx.play("click")
	if Network.room_id == "":
		return
	DisplayServer.clipboard_set(Network.room_id)
	Network.set_status("Đã sao chép ID [%s]. Gửi cho bạn bè để họ Join." % Network.room_id)


func _on_code_changed(text: String) -> void:
	var upper := text.to_upper()
	if upper != text:
		var caret := code_input.caret_column
		code_input.text = upper
		code_input.caret_column = caret


func _on_status_changed(text: String, level: int) -> void:
	status_label.text = text
	status_label.add_theme_color_override("font_color", STATUS_COLORS[clampi(level, 0, STATUS_COLORS.size() - 1)])
