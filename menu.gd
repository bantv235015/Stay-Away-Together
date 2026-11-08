extends Control
## Menu chính kiêm phòng chờ (lobby).
## Script này chỉ lo giao diện; mọi việc kết nối nằm trong autoload Network.

const COLOR_LEFT := Color("ffb547")  # chủ phòng – nhìn bên trái
const COLOR_RIGHT := Color("3fd6c6") # thành viên – nhìn bên phải
const COLOR_EMPTY := Color(1, 1, 1, 0.12)
const STATUS_COLORS := [
	Color(0.85, 0.85, 0.85), # INFO
	Color(1.0, 0.9, 0.4),    # WAIT
	Color(0.45, 1.0, 0.5),   # OK
	Color(1.0, 0.45, 0.45),  # ERROR
]

var name_input: LineEdit
var my_card: Dictionary
var peer_card: Dictionary
var room_row: HBoxContainer
var room_code_label: Label
var idle_box: VBoxContainer
var join_input: LineEdit
var lobby_box: HBoxContainer
var start_btn: Button
var ready_btn: Button
var status_label: Label


func _ready() -> void:
	if Network.is_offline():
		Network.leave_room(false)
	_build_ui()
	Network.status_changed.connect(_on_status_changed)
	Network.lobby_changed.connect(_refresh)
	if Network.has_peer():
		if Network.is_host():
			Network.set_status("Ván mới: chờ đồng đội bấm Sẵn sàng rồi bấm Bắt đầu.")
		else:
			Network.set_status("Ván mới: bấm Sẵn sàng khi bạn muốn chơi tiếp.")
	_on_status_changed(Network.last_status, Network.last_level)
	_refresh()


# ================================================================ dựng giao diện
func _build_ui() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)

	var bg := ColorRect.new()
	bg.color = Color("141a2e")
	add_child(bg)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)

	var center := CenterContainer.new()
	add_child(center)
	center.set_anchors_preset(Control.PRESET_FULL_RECT)

	var panel := PanelContainer.new()
	center.add_child(panel)

	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 28)
	panel.add_child(margin)

	var vbox := VBoxContainer.new()
	vbox.custom_minimum_size = Vector2(620, 0)
	vbox.add_theme_constant_override("separation", 14)
	margin.add_child(vbox)

	var title := Label.new()
	title.text = "Stay Away Together"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 42)
	vbox.add_child(title)

	var subtitle := Label.new()
	subtitle.text = "Hai người, một nhân vật, mỗi người chỉ thấy một nửa thế giới"
	subtitle.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	subtitle.modulate = Color(1, 1, 1, 0.65)
	vbox.add_child(subtitle)

	# --- tên người chơi
	var name_row := HBoxContainer.new()
	name_row.add_theme_constant_override("separation", 10)
	vbox.add_child(name_row)
	var name_label := Label.new()
	name_label.text = "Tên của bạn:"
	name_row.add_child(name_label)
	name_input = LineEdit.new()
	name_input.max_length = 20
	name_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_input.text = Network.my_profile.get("name", "")
	name_input.text_submitted.connect(func(t: String): Network.set_profile_name(t); name_input.release_focus())
	name_input.focus_exited.connect(func(): Network.set_profile_name(name_input.text))
	name_row.add_child(name_input)

	# --- hai thẻ profile
	var cards := HBoxContainer.new()
	cards.add_theme_constant_override("separation", 16)
	vbox.add_child(cards)
	my_card = _make_card(cards, "Bạn")
	peer_card = _make_card(cards, "Đồng đội")

	# --- mã phòng (khi đang online)
	room_row = HBoxContainer.new()
	room_row.alignment = BoxContainer.ALIGNMENT_CENTER
	room_row.add_theme_constant_override("separation", 12)
	vbox.add_child(room_row)
	var room_caption := Label.new()
	room_caption.text = "Mã phòng:"
	room_row.add_child(room_caption)
	room_code_label = Label.new()
	room_code_label.add_theme_font_size_override("font_size", 32)
	room_row.add_child(room_code_label)
	var copy_btn := _make_button(room_row, "Sao chép")
	copy_btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	copy_btn.pressed.connect(func():
		DisplayServer.clipboard_set(Network.room_id)
		Network.set_status("Đã sao chép mã phòng [%s]." % Network.room_id))

	# --- chưa vào phòng: vào phòng / tạo phòng / offline
	idle_box = VBoxContainer.new()
	idle_box.add_theme_constant_override("separation", 10)
	vbox.add_child(idle_box)

	var join_row := HBoxContainer.new()
	join_row.add_theme_constant_override("separation", 10)
	idle_box.add_child(join_row)
	join_input = LineEdit.new()
	join_input.placeholder_text = "Nhập mã phòng của bạn bè"
	join_input.max_length = 12
	join_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	join_input.text_changed.connect(_on_join_text_changed)
	join_input.text_submitted.connect(func(_t: String): _on_join_pressed())
	join_row.add_child(join_input)
	var join_btn := _make_button(join_row, "Vào phòng")
	join_btn.pressed.connect(_on_join_pressed)

	var idle_buttons := HBoxContainer.new()
	idle_buttons.add_theme_constant_override("separation", 10)
	idle_box.add_child(idle_buttons)
	var host_btn := _make_button(idle_buttons, "Tạo phòng")
	host_btn.pressed.connect(func():
		Network.set_profile_name(name_input.text)
		Network.host_room())
	var offline_btn := _make_button(idle_buttons, "Chơi offline")
	offline_btn.pressed.connect(func():
		Network.set_profile_name(name_input.text)
		Network.start_offline())

	# --- đang trong phòng: bắt đầu / sẵn sàng / rời phòng
	lobby_box = HBoxContainer.new()
	lobby_box.add_theme_constant_override("separation", 10)
	vbox.add_child(lobby_box)
	start_btn = _make_button(lobby_box, "Bắt đầu")
	start_btn.pressed.connect(Network.start_game)
	ready_btn = _make_button(lobby_box, "Sẵn sàng")
	ready_btn.toggle_mode = true
	ready_btn.toggled.connect(Network.set_ready)
	var leave_btn := _make_button(lobby_box, "Rời phòng")
	leave_btn.pressed.connect(func(): Network.leave_room())

	status_label = Label.new()
	status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	vbox.add_child(status_label)

	var hint := Label.new()
	hint.text = "Offline: hai người chung bàn phím (WASD và phím mũi tên).\nOnline: mỗi người dùng WASD hoặc phím mũi tên trên máy của mình."
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.modulate = Color(1, 1, 1, 0.5)
	hint.add_theme_font_size_override("font_size", 13)
	vbox.add_child(hint)


func _make_button(parent: Node, text: String) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(0, 40)
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.focus_mode = Control.FOCUS_NONE
	parent.add_child(b)
	return b


func _make_card(parent: Node, caption_text: String) -> Dictionary:
	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(panel)

	var m := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		m.add_theme_constant_override("margin_" + side, 12)
	panel.add_child(m)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	m.add_child(row)

	var avatar := ColorRect.new()
	avatar.custom_minimum_size = Vector2(64, 64)
	avatar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(avatar)
	var initial := Label.new()
	initial.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	initial.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	initial.add_theme_font_size_override("font_size", 30)
	initial.add_theme_color_override("font_color", Color("141a2e"))
	avatar.add_child(initial)
	initial.set_anchors_preset(Control.PRESET_FULL_RECT)

	var info := VBoxContainer.new()
	info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(info)
	var caption := Label.new()
	caption.text = caption_text
	caption.modulate = Color(1, 1, 1, 0.55)
	caption.add_theme_font_size_override("font_size", 13)
	info.add_child(caption)
	var name_label := Label.new()
	name_label.add_theme_font_size_override("font_size", 20)
	name_label.clip_text = true
	info.add_child(name_label)
	var role_label := Label.new()
	role_label.add_theme_font_size_override("font_size", 13)
	info.add_child(role_label)
	var ready_label := Label.new()
	ready_label.add_theme_font_size_override("font_size", 13)
	info.add_child(ready_label)

	return {"avatar": avatar, "initial": initial, "name": name_label, "role": role_label, "ready": ready_label}


# ================================================================ cập nhật theo trạng thái mạng
func _refresh() -> void:
	var online := Network.is_online()
	var host := Network.is_host()
	var client := Network.is_client()
	var has_peer := Network.has_peer()

	idle_box.visible = not online
	room_row.visible = online
	lobby_box.visible = online
	room_code_label.text = Network.room_id

	start_btn.visible = host
	start_btn.disabled = not (has_peer and Network.guest_ready)
	ready_btn.visible = client
	ready_btn.disabled = not has_peer
	ready_btn.set_pressed_no_signal(Network.guest_ready)
	ready_btn.text = "Huỷ sẵn sàng" if Network.guest_ready else "Sẵn sàng"

	if not name_input.has_focus():
		name_input.text = Network.my_profile.get("name", "")

	# thẻ của mình
	var my_role := "Chưa vào phòng"
	if host:
		my_role = "Chủ phòng · nhìn bên TRÁI"
	elif client:
		my_role = "Thành viên · nhìn bên PHẢI"
	var my_ready := "Đã sẵn sàng" if client and Network.guest_ready else ""
	_fill_card(my_card, Network.my_profile.get("name", ""), my_role,
		COLOR_RIGHT if client else COLOR_LEFT, my_ready)

	# thẻ đồng đội
	if has_peer:
		var peer_name := str(Network.peer_profile.get("name", "Đang tải..."))
		if host:
			_fill_card(peer_card, peer_name, "Thành viên · nhìn bên PHẢI", COLOR_RIGHT,
				"Đã sẵn sàng" if Network.guest_ready else "Chưa sẵn sàng")
		else:
			_fill_card(peer_card, peer_name, "Chủ phòng · nhìn bên TRÁI", COLOR_LEFT, "")
	elif host:
		_fill_card(peer_card, "Đang chờ người chơi...", "Gửi mã phòng cho bạn bè", COLOR_EMPTY, "")
	elif client:
		_fill_card(peer_card, "Đang kết nối...", "", COLOR_EMPTY, "")
	else:
		_fill_card(peer_card, "Trống", "Đồng đội sẽ hiện ở đây", COLOR_EMPTY, "")


func _fill_card(card: Dictionary, player_name: String, role: String, color: Color, ready_text: String) -> void:
	var empty := color == COLOR_EMPTY
	card["avatar"].color = color
	card["initial"].text = "?" if empty else player_name.left(1).to_upper()
	card["name"].text = player_name
	card["name"].modulate = Color(1, 1, 1, 0.5) if empty else Color.WHITE
	card["role"].text = role
	card["ready"].text = ready_text
	card["ready"].modulate = Color(0.45, 1.0, 0.5) if ready_text == "Đã sẵn sàng" else Color(1, 1, 1, 0.6)


func _on_status_changed(text: String, level: int) -> void:
	status_label.text = text
	status_label.modulate = STATUS_COLORS[clampi(level, 0, STATUS_COLORS.size() - 1)]


func _on_join_text_changed(text: String) -> void:
	var upper := text.to_upper()
	if upper != text:
		var caret := join_input.caret_column
		join_input.text = upper
		join_input.caret_column = caret


func _on_join_pressed() -> void:
	Network.set_profile_name(name_input.text)
	Network.join_room(join_input.text)
