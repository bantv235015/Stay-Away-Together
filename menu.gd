extends Control

# Đường dẫn tới màn hình game của bạn (Sửa lại nếu bạn để trong thư mục con)
const GAME_SCENE_PATH = "res://game.tscn"

const BROKER_URL = "wss://broker.emqx.io:8084/mqtt"
const STUN_SERVER = "stun:stun.l.google.com:19302"

# Dùng biến static để giữ kết nối không bị giải phóng khi chuyển Scene sang game.tscn
static var active_rtc_mp: WebRTCMultiplayerPeer
static var active_peer_conn: WebRTCPeerConnection
static var active_enet: ENetMultiplayerPeer

var ws := WebSocketPeer.new()

var is_host: bool = false
var room_id: String = ""
var ws_active: bool = false
var mqtt_connected: bool = false
var remote_desc_ready: bool = false
var pending_ice: Array[Dictionary] = []

var sub_topic: String = ""
var pub_topic: String = ""

var room_input: LineEdit
var host_btn: Button
var join_btn: Button
var status_label: Label

func _ready() -> void:
	_build_ui()
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)

func _build_ui() -> void:
	# Căn giữa màn hình Menu
	set_anchors_preset(Control.PRESET_FULL_RECT)
	
	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(center)
	
	var panel := PanelContainer.new()
	center.add_child(panel)
	
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 20)
	margin.add_theme_constant_override("margin_right", 20)
	margin.add_theme_constant_override("margin_top", 20)
	margin.add_theme_constant_override("margin_bottom", 20)
	panel.add_child(margin)
	
	var vbox := VBoxContainer.new()
	vbox.custom_minimum_size = Vector2(300, 0)
	vbox.add_theme_constant_override("separation", 12)
	margin.add_child(vbox)
	
	var title := Label.new()
	title.text = "MENU KẾT NỐI P2P (2 NGƯỜI 1 NHÂN VẬT)"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vbox.add_child(title)
	
	room_input = LineEdit.new()
	room_input.placeholder_text = "Nhập mã phòng..."
	room_input.text = "phong123"
	vbox.add_child(room_input)
	
	var hbox := HBoxContainer.new()
	hbox.add_theme_constant_override("separation", 10)
	vbox.add_child(hbox)
	
	host_btn = Button.new()
	host_btn.text = "Tạo phòng (Host)"
	host_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	host_btn.focus_mode = Control.FOCUS_NONE
	host_btn.pressed.connect(func(): _start_p2p(true))
	hbox.add_child(host_btn)
	
	join_btn = Button.new()
	join_btn.text = "Vào phòng (Join)"
	join_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	join_btn.focus_mode = Control.FOCUS_NONE
	join_btn.pressed.connect(func(): _start_p2p(false))
	hbox.add_child(join_btn)
	
	status_label = Label.new()
	status_label.text = "Nhập mã phòng và bấm Tạo hoặc Vào phòng"
	status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status_label.modulate = Color(0.8, 0.8, 0.8)
	vbox.add_child(status_label)

func _start_p2p(host_mode: bool) -> void:
	room_id = room_input.text.strip_edges()
	if room_id.is_empty():
		status_label.text = "Lỗi: Vui lòng nhập mã phòng!"
		status_label.modulate = Color(1, 0.4, 0.4)
		return
	
	room_input.release_focus()
	room_input.editable = false
	host_btn.disabled = true
	join_btn.disabled = true
	is_host = host_mode

	var has_webrtc := OS.has_feature("web") or ClassDB.class_exists("WebRTCLibPeerConnection")
	if not has_webrtc:
		_start_local_enet_fallback(host_mode)
		return

	active_peer_conn = WebRTCPeerConnection.new()
	active_peer_conn.initialize({ "iceServers": [{ "urls": [STUN_SERVER] }] })

	if is_host:
		sub_topic = "godot_shared_p2p/" + room_id + "/to_host"
		pub_topic = "godot_shared_p2p/" + room_id + "/to_client"
		status_label.text = "Đang tạo phòng WebRTC [" + room_id + "]..."
	else:
		sub_topic = "godot_shared_p2p/" + room_id + "/to_client"
		pub_topic = "godot_shared_p2p/" + room_id + "/to_host"
		status_label.text = "Đang tìm phòng WebRTC [" + room_id + "]..."
	status_label.modulate = Color(1, 0.9, 0.4)

	var my_id := 1 if is_host else 2
	var target_id := 2 if is_host else 1
	active_rtc_mp = WebRTCMultiplayerPeer.new()
	active_rtc_mp.create_mesh(my_id)
	multiplayer.multiplayer_peer = active_rtc_mp

	active_peer_conn.session_description_created.connect(_on_sdp_created)
	active_peer_conn.ice_candidate_created.connect(_on_ice_created)
	active_rtc_mp.add_peer(active_peer_conn, target_id)

	ws.supported_protocols = PackedStringArray(["mqtt"])
	ws.connect_to_url(BROKER_URL)
	ws_active = true

func _start_local_enet_fallback(host_mode: bool) -> void:
	active_enet = ENetMultiplayerPeer.new()
	var port: int = 10000 + (absi(room_id.hash()) % 40000)
	if host_mode:
		var err := active_enet.create_server(port, 1)
		if err != OK:
			status_label.text = "Lỗi tạo cổng Local (" + str(err) + "). Hãy đổi mã phòng khác!"
			status_label.modulate = Color(1, 0.4, 0.4)
			return
		status_label.text = "Chế độ Test Editor (Localhost).\nĐã mở phòng [" + room_id + "], đợi cửa sổ 2 bấm Join..."
	else:
		active_enet.create_client("127.0.0.1", port)
		status_label.text = "Đang nối vào phòng Local [" + room_id + "]..."
	status_label.modulate = Color(1, 0.9, 0.4)
	multiplayer.multiplayer_peer = active_enet

# --- KHI KẾT NỐI THÀNH CÔNG -> TỰ ĐỘNG CHUYỂN SANG GAME.TSCN ---
func _on_peer_connected(id: int) -> void:
	status_label.text = "Đã kết nối với ID " + str(id) + "! Đang vào game..."
	status_label.modulate = Color(0.4, 1.0, 0.4)
	
	if ws_active:
		ws.close()
		ws_active = false
		
	# Ngắt kết nối signal của menu trước khi chuyển scene
	if multiplayer.peer_connected.is_connected(_on_peer_connected):
		multiplayer.peer_connected.disconnect(_on_peer_connected)
	if multiplayer.peer_disconnected.is_connected(_on_peer_disconnected):
		multiplayer.peer_disconnected.disconnect(_on_peer_disconnected)
		
	# Chuyển sang màn hình game.tscn (dùng call_deferred để an toàn trong callback mạng)
	get_tree().call_deferred("change_scene_to_file", GAME_SCENE_PATH)

func _on_peer_disconnected(id: int) -> void:
	status_label.text = "Người chơi " + str(id) + " đã thoát!"
	status_label.modulate = Color(1, 0.4, 0.4)

func _process(_delta: float) -> void:
	if not ws_active:
		return
	ws.poll()
	var state := ws.get_ready_state()
	
	if state == WebSocketPeer.STATE_OPEN:
		if not mqtt_connected:
			_send_mqtt_connect()
			mqtt_connected = true
			
		while ws.get_available_packet_count() > 0:
			_handle_mqtt_packet(ws.get_packet())

func _on_sdp_created(type: String, sdp: String) -> void:
	active_peer_conn.set_local_description(type, sdp)
	_publish_signal({ "type": "sdp", "sdp_type": type, "sdp": sdp })

func _on_ice_created(media: String, index: int, ice_name: String) -> void:
	_publish_signal({ "type": "ice", "media": media, "index": index, "name": ice_name })

func _on_signal_received(data: Dictionary) -> void:
	var msg_type: String = String(data.get("type", ""))
	if msg_type == "join_request" and is_host:
		status_label.text = "Người chơi 2 đang vào, đang đồng bộ P2P..."
		active_peer_conn.create_offer()
	elif msg_type == "sdp":
		active_peer_conn.set_remote_description(String(data["sdp_type"]), String(data["sdp"]))
		remote_desc_ready = true
		for ice in pending_ice:
			active_peer_conn.add_ice_candidate(String(ice["media"]), int(ice["index"]), String(ice["name"]))
		pending_ice.clear()
	#elif msg_type == "ice":
		#if remote_desc_ready:
			#active_peer_conn.add_ice_candidate(String(data["media"]), int(ice["index"]), String(data["name"]))
		#else:
			#pending_ice.append(data)

func _send_mqtt_connect() -> void:
	var client_id := ("gd_" + str(randi())).to_utf8_buffer()
	var payload := PackedByteArray([0x00, 0x04])
	payload.append_array("MQTT".to_utf8_buffer())
	payload.append_array(PackedByteArray([0x04, 0x02, 0x02, 0x58, 0x00, client_id.size()]))
	payload.append_array(client_id)
	
	var packet := PackedByteArray([0x10])
	packet.append_array(_encode_mqtt_len(payload.size()))
	packet.append_array(payload)
	ws.send(packet)

func _subscribe_mqtt(topic: String) -> void:
	var t_buf := topic.to_utf8_buffer()
	var payload := PackedByteArray([0x00, 0x01, (t_buf.size() >> 8) & 0xFF, t_buf.size() & 0xFF])
	payload.append_array(t_buf)
	payload.append(0x00)
	
	var packet := PackedByteArray([0x82])
	packet.append_array(_encode_mqtt_len(payload.size()))
	packet.append_array(payload)
	ws.send(packet)

func _publish_signal(dict_data: Dictionary) -> void:
	var t_buf := pub_topic.to_utf8_buffer()
	var msg_buf := JSON.stringify(dict_data).to_utf8_buffer()
	var payload := PackedByteArray([(t_buf.size() >> 8) & 0xFF, t_buf.size() & 0xFF])
	payload.append_array(t_buf)
	payload.append_array(msg_buf)
	
	var packet := PackedByteArray([0x30])
	packet.append_array(_encode_mqtt_len(payload.size()))
	packet.append_array(payload)
	ws.send(packet)

func _handle_mqtt_packet(packet: PackedByteArray) -> void:
	if packet.is_empty():
		return
	var packet_type := packet[0] & 0xF0
	if packet_type == 0x20:
		_subscribe_mqtt(sub_topic)
		if is_host:
			status_label.text = "Đã mở phòng [" + room_id + "].\nĐang đợi người chơi 2 bấm Join..."
		else:
			status_label.text = "Đang gửi yêu cầu ghép nối tới Host..."
			_publish_signal({ "type": "join_request" })
	elif packet_type == 0x30:
		var idx := 1
		while (packet[idx] & 128) != 0:
			idx += 1
		idx += 1
		var topic_len := (packet[idx] << 8) | packet[idx + 1]
		var msg_start := idx + 2 + topic_len
		var json_str := packet.slice(msg_start).get_string_from_utf8()
		var parsed = JSON.parse_string(json_str)
		if typeof(parsed) == TYPE_DICTIONARY:
			_on_signal_received(parsed)

func _encode_mqtt_len(length: int) -> PackedByteArray:
	var out := PackedByteArray()
	var rem := length
	while true:
		var b := rem & 127
		rem >>= 7
		if rem > 0:
			b |= 128
		out.append(b)
		if rem <= 0:
			break
	return out
