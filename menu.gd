extends Control
## Menu chính kiêm phòng chờ (lobby).
## Toàn bộ giao diện được dựng trong menu.tscn bằng trình kéo thả của Godot;
## script này chỉ nối tín hiệu nút bấm với Network và đổ dữ liệu vào các node.
##
## Mở game là máy tự tạo phòng, ID phòng hiện ngay trên màn hình.
## Play: một mình → chơi offline; chủ phòng có đồng đội → bắt đầu; thành viên → sẵn sàng.
## Join: nhập ID của bạn bè để vào phòng họ; khi đang là thành viên thì nút thành Leave.

const COLOR_LEFT := Color("ffb547")  # chủ phòng – nhìn bên trái
const COLOR_RIGHT := Color("3fd6c6") # thành viên – nhìn bên phải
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

	# Thẻ trái luôn là chủ phòng (nhìn bên trái), thẻ phải là thành viên (nhìn bên phải)
	if client:
		host_card.set_player(peer if has_peer else "Đang kết nối...", "Chủ phòng · nhìn bên trái", "",
			COLOR_LEFT if has_peer else COLOR_EMPTY, false)
		guest_card.set_player(me, "Bạn · nhìn bên phải",
			"Đã sẵn sàng" if Network.guest_ready else "Chưa sẵn sàng", COLOR_RIGHT, true)
	else:
		host_card.set_player(me, "Bạn · chủ phòng · nhìn bên trái", "", COLOR_LEFT, true)
		if has_peer:
			guest_card.set_player(peer, "Thành viên · nhìn bên phải",
				"Đã sẵn sàng" if Network.guest_ready else "Chưa sẵn sàng", COLOR_RIGHT, false)
		else:
			guest_card.set_player("Name", "Đang chờ người chơi thứ hai...", "", COLOR_EMPTY, false)


func _on_play_pressed() -> void:
	if Network.is_client():
		Network.set_ready(not Network.guest_ready)
	elif Network.has_peer():
		Network.start_game()
	else:
		Network.start_offline()


func _on_join_pressed() -> void:
	if Network.is_client():
		Network.leave_room(false)
		Network.host_own_room()
		Network.set_status("Đã rời phòng, quay về phòng của bạn.")
	else:
		Network.join_room(code_input.text)


func _on_id_pressed() -> void:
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
