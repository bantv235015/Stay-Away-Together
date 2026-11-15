extends Node
## Autoload "Network" – toàn bộ bắt tay P2P và giao tiếp online của Stay Away Together.
##
## Cách kết nối:
##   • WebRTC P2P. Kênh signaling (trao đổi SDP/ICE) đi qua một broker MQTT công cộng
##     bằng WebSocket. Cần bản export web, hoặc plugin webrtc-native trên desktop.
##   • Máy không hỗ trợ WebRTC: tự chuyển sang ENet qua localhost để test 2 cửa sổ
##     trên cùng một máy trong editor.
##
## Đăng ký: Project Settings → Globals → Autoload, Path = res://network.gd, Node Name = Network.
## Vì là autoload nên kết nối không bị mất khi đổi scene (thay cho các biến static cũ).

signal status_changed(text: String, level: int)
signal lobby_changed
signal peer_left
signal client_entered_game

enum Mode { NONE, OFFLINE, HOST, CLIENT }
enum Level { INFO, WAIT, OK, ERROR }

const GAME_SCENE_PATH := "res://game.tscn"

const BROKER_URL := "wss://broker.emqx.io:8084/mqtt"
const TOPIC_PREFIX := "stay_away_together/"
const ROOM_CODE_CHARS := "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
const ROOM_CODE_LENGTH := 6
const JOIN_RETRY_SEC := 3.0
const JOIN_TIMEOUT_SEC := 20.0
const MQTT_PING_SEC := 30.0

# STUN để lấy địa chỉ public, TURN để relay khi 2 bên không thể kết nối trực tiếp
# (NAT đối xứng, mạng công ty/4G chặn UDP...). Thiếu TURN là lý do phổ biến nhất
# khiến P2P chạy được trên cùng Wi-Fi nhưng fail khi test qua mạng khác nhau.
const ICE_SERVERS := {
	"iceServers": [
		{
			"urls": [
				"stun:stun.l.google.com:19302",
				"stun:stun1.l.google.com:19302",
				"stun:stun2.l.google.com:19302",
				"stun:stun.cloudflare.com:3478"
			]
		},
		{
			"urls": [
				"turn:openrelay.metered.ca:80",
				"turn:openrelay.metered.ca:443",
				"turn:openrelay.metered.ca:443?transport=tcp"
			],
			"username": "openrelayproject",
			"credential": "openrelayproject"
		}
	]
}

# ---------------------------------------------------------------- trạng thái công khai
var mode: Mode = Mode.NONE
var room_id := ""
## Peer id của đồng đội (chủ phòng luôn là 1). 0 = chưa có ai.
var peer_id := 0
var my_profile := {"name": ""}
var peer_profile := {}
## Thành viên đã bấm Sẵn sàng chưa (cùng ý nghĩa trên cả hai máy).
var guest_ready := false
## Chủ phòng: thành viên đã tải xong màn hình Game chưa.
var client_in_game := false
## ID phòng riêng của máy này, giữ nguyên suốt một lần mở game.
var my_room_code := ""
var last_status := "Gửi ID cho bạn bè, hoặc nhập ID của họ rồi bấm Join."
var last_level: int = Level.INFO

# ---------------------------------------------------------------- nội bộ
var _rtc_mp: WebRTCMultiplayerPeer
var _peer_conn: WebRTCPeerConnection
var _ws := WebSocketPeer.new()
var _ws_active := false
var _mqtt_connected := false
var _subscribed := false
var _remote_desc_ready := false
var _offer_sent := false
var _pending_ice: Array[Dictionary] = []
var _sub_topic := ""
var _pub_topic := ""
var _join_retry := 0.0
var _ping_timer := 0.0
var _join_elapsed := 0.0


func _ready() -> void:
	randomize()
	my_profile["name"] = "Player %d" % randi_range(100, 999)
	my_room_code = generate_room_code()
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.server_disconnected.connect(_on_server_disconnected)
	multiplayer.connection_failed.connect(_on_connection_failed)


# ================================================================ API cho menu / game
func is_online() -> bool:
	return mode == Mode.HOST or mode == Mode.CLIENT

func is_offline() -> bool:
	return mode == Mode.OFFLINE

func is_host() -> bool:
	return mode == Mode.HOST

func is_client() -> bool:
	return mode == Mode.CLIENT

func has_peer() -> bool:
	return is_online() and peer_id != 0


func set_status(text: String, level: int = Level.INFO) -> void:
	last_status = text
	last_level = level
	status_changed.emit(text, level)


func generate_room_code() -> String:
	var code := ""
	for i in ROOM_CODE_LENGTH:
		code += ROOM_CODE_CHARS[randi() % ROOM_CODE_CHARS.length()]
	return code


## Tạo phòng mới (hoặc mở lại phòng với mã cũ khi truyền code).
func host_room(code: String = "") -> void:
	leave_room(false)
	room_id = code if code != "" else generate_room_code()
	mode = Mode.HOST
	_start_connection()
	lobby_changed.emit()


## Mở (lại) phòng riêng của máy này với ID cố định.
func host_own_room() -> void:
	host_room(my_room_code)


func join_room(code: String) -> void:
	code = code.strip_edges().to_upper()
	if code.is_empty():
		set_status("Hãy nhập ID phòng của bạn bè.", Level.ERROR)
		return
	if code == my_room_code:
		set_status("Đây là ID phòng của chính bạn. Hãy nhập ID của bạn bè.", Level.ERROR)
		return
	leave_room(false)
	room_id = code
	mode = Mode.CLIENT
	_join_elapsed = 0.0
	_start_connection()
	lobby_changed.emit()


func start_offline() -> void:
	leave_room(false)
	mode = Mode.OFFLINE
	_go_to_game()


func leave_room(notify: bool = true) -> void:
	var was_online := is_online()
	mode = Mode.NONE # đặt trước để các callback ngắt kết nối phía dưới bị bỏ qua
	_close_signaling()
	var mp := multiplayer.multiplayer_peer
	if mp != null and not (mp is OfflineMultiplayerPeer):
		mp.close()
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	if _peer_conn != null:
		_peer_conn.close()
	_rtc_mp = null
	_peer_conn = null
	room_id = ""
	peer_id = 0
	peer_profile = {}
	guest_ready = false
	client_in_game = false
	if notify:
		if was_online:
			set_status("Đã rời phòng.", Level.INFO)
		lobby_changed.emit()


func set_profile_name(new_name: String) -> void:
	new_name = new_name.strip_edges().left(20)
	if new_name.is_empty() or new_name == my_profile.get("name", ""):
		return
	my_profile["name"] = new_name
	if has_peer():
		_rpc_profile.rpc_id(peer_id, my_profile)
	lobby_changed.emit()


## Thành viên bấm / bỏ Sẵn sàng.
func set_ready(is_ready: bool) -> void:
	if not is_client() or not has_peer():
		return
	guest_ready = is_ready
	_rpc_ready.rpc_id(1, is_ready)
	lobby_changed.emit()


## Chủ phòng bấm Bắt đầu.
func start_game() -> void:
	if not is_host() or not has_peer() or not guest_ready:
		return
	_rpc_start_game.rpc()


## Thành viên gọi khi màn hình Game đã tải xong.
func notify_entered_game() -> void:
	if is_client() and has_peer():
		_rpc_client_entered_game.rpc_id(1)


# ================================================================ RPC (cùng đường dẫn /root/Network trên 2 máy)
@rpc("any_peer", "call_remote", "reliable")
func _rpc_profile(profile: Dictionary) -> void:
	peer_profile = {"name": str(profile.get("name", "???")).left(20)}
	lobby_changed.emit()


@rpc("any_peer", "call_remote", "reliable")
func _rpc_ready(is_ready: bool) -> void:
	if not is_host():
		return
	guest_ready = is_ready
	lobby_changed.emit()


@rpc("authority", "call_local", "reliable")
func _rpc_start_game() -> void:
	guest_ready = false
	client_in_game = false
	set_status("Trận đấu đang diễn ra...", Level.OK)
	_go_to_game()


@rpc("any_peer", "call_remote", "reliable")
func _rpc_client_entered_game() -> void:
	if not is_host():
		return
	client_in_game = true
	client_entered_game.emit()


func _go_to_game() -> void:
	get_tree().call_deferred("change_scene_to_file", GAME_SCENE_PATH)


# ================================================================ thiết lập kết nối
func _start_connection() -> void:
	var has_webrtc := OS.has_feature("web") or ClassDB.class_exists("WebRTCLibPeerConnection")
	if has_webrtc:
		_start_webrtc()
	else:
		_start_local_enet()


func _start_webrtc() -> void:
	_peer_conn = WebRTCPeerConnection.new()
	var err := _peer_conn.initialize(ICE_SERVERS)
	if err != OK:
		_fail("Không khởi tạo được WebRTC (lỗi %d)." % err)
		return

	var host := is_host()
	_sub_topic = TOPIC_PREFIX + room_id + ("/to_host" if host else "/to_client")
	_pub_topic = TOPIC_PREFIX + room_id + ("/to_client" if host else "/to_host")

	_rtc_mp = WebRTCMultiplayerPeer.new()
	_rtc_mp.create_mesh(1 if host else 2)
	multiplayer.multiplayer_peer = _rtc_mp

	_peer_conn.session_description_created.connect(_on_sdp_created)
	_peer_conn.ice_candidate_created.connect(_on_ice_created)
	_rtc_mp.add_peer(_peer_conn, 2 if host else 1)

	_remote_desc_ready = false
	_offer_sent = false
	_pending_ice.clear()
	_join_retry = 0.0
	_open_broker()
	if host:
		set_status("Đang mở phòng [%s]..." % room_id, Level.WAIT)
	else:
		set_status("Đang tìm phòng [%s]..." % room_id, Level.WAIT)


func _start_local_enet() -> void:
	var enet := ENetMultiplayerPeer.new()
	var port: int = 10000 + (absi(room_id.hash()) % 40000)
	if is_host():
		var err := enet.create_server(port, 1)
		if err != OK:
			_fail("Không mở được cổng local %d (lỗi %d). Hãy tạo phòng khác." % [port, err])
			return
		set_status("Chế độ test local (máy này không có WebRTC). Cửa sổ thứ hai nhập ID [%s] để vào phòng." % room_id, Level.INFO)
	else:
		var err := enet.create_client("127.0.0.1", port)
		if err != OK:
			_fail("Không nối được phòng local [%s] (lỗi %d)." % [room_id, err])
			return
		set_status("Đang nối vào phòng local [%s]..." % room_id, Level.WAIT)
	multiplayer.multiplayer_peer = enet


func _fail(message: String) -> void:
	leave_room(false)
	set_status(message, Level.ERROR)
	lobby_changed.emit()


# ================================================================ sự kiện kết nối
func _on_peer_connected(id: int) -> void:
	if not is_online():
		return
	if peer_id != 0 and id != peer_id:
		return # phòng chỉ có 2 người
	peer_id = id
	_close_signaling()
	set_status("Đã kết nối với đồng đội!", Level.OK)
	_rpc_profile.rpc_id(id, my_profile)
	lobby_changed.emit()


func _on_peer_disconnected(id: int) -> void:
	if not is_online() or id != peer_id:
		return
	peer_id = 0
	peer_left.emit()
	if is_host():
		call_deferred("_reopen_room", room_id)
	else:
		call_deferred("_host_gone")


func _on_server_disconnected() -> void:
	# ENet: máy thành viên mất kết nối tới chủ phòng
	if not is_client() or peer_id == 0:
		return
	peer_id = 0
	peer_left.emit()
	call_deferred("_host_gone")


func _on_connection_failed() -> void:
	if is_client():
		call_deferred("_join_failed", "Không vào được phòng [%s]. Kiểm tra lại ID phòng." % room_id)


## Vào phòng thất bại → quay về phòng riêng của mình.
func _join_failed(message: String) -> void:
	leave_room(false)
	host_own_room()
	set_status(message, Level.ERROR)


func _reopen_room(code: String) -> void:
	host_room(code)
	set_status("Đồng đội đã rời phòng. Phòng [%s] vẫn mở, đang chờ người mới..." % code, Level.WAIT)


func _host_gone() -> void:
	leave_room(false)
	host_own_room()
	set_status("Chủ phòng đã đóng phòng hoặc mất kết nối. Bạn đã quay về phòng của mình.", Level.ERROR)


# ================================================================ signaling qua MQTT
func _open_broker() -> void:
	_ws = WebSocketPeer.new()
	_ws.supported_protocols = PackedStringArray(["mqtt"])
	_mqtt_connected = false
	_subscribed = false
	var err := _ws.connect_to_url(BROKER_URL)
	_ws_active = err == OK
	if err != OK:
		_fail("Không kết nối được máy chủ ghép phòng (lỗi %d)." % err)


func _close_signaling() -> void:
	if _ws_active:
		_ws.close()
	_ws_active = false
	_mqtt_connected = false
	_subscribed = false


func _process(delta: float) -> void:
	if is_client() and peer_id == 0:
		_join_elapsed += delta
		if _join_elapsed > JOIN_TIMEOUT_SEC:
			_join_failed("Không tìm thấy phòng [%s]. Kiểm tra lại ID hoặc nhờ chủ phòng mở lại game." % room_id)
			return
	if not _ws_active:
		return
	_ws.poll()
	match _ws.get_ready_state():
		WebSocketPeer.STATE_OPEN:
			if not _mqtt_connected:
				_send_mqtt_connect()
				_mqtt_connected = true
			while _ws_active and _ws.get_available_packet_count() > 0:
				_handle_mqtt_packet(_ws.get_packet())
			_ping_timer += delta
			if _ping_timer >= MQTT_PING_SEC:
				_ping_timer = 0.0
				_ws.send(PackedByteArray([0xC0, 0x00])) # PINGREQ giữ kết nối broker
			# Thành viên gửi lại yêu cầu vào phòng định kỳ phòng khi chủ phòng mở sau
			if is_client() and _subscribed and not _remote_desc_ready:
				_join_retry -= delta
				if _join_retry <= 0.0:
					_join_retry = JOIN_RETRY_SEC
					_publish_signal({"type": "join_request"})
		WebSocketPeer.STATE_CLOSED:
			# Broker rớt giữa chừng (timeout, mất mạng...) → nối lại nếu vẫn đang ghép nối
			if is_online() and peer_id == 0:
				_open_broker()
			else:
				_ws_active = false


func _on_sdp_created(type: String, sdp: String) -> void:
	_peer_conn.set_local_description(type, sdp)
	_publish_signal({"type": "sdp", "sdp_type": type, "sdp": sdp})


func _on_ice_created(media: String, index: int, ice_name: String) -> void:
	_publish_signal({"type": "ice", "media": media, "index": index, "name": ice_name})


func _on_signal_received(data: Dictionary) -> void:
	match String(data.get("type", "")):
		"join_request":
			if is_host() and not _offer_sent and peer_id == 0:
				_offer_sent = true
				set_status("Có người chơi đang vào phòng, đang thiết lập P2P...", Level.WAIT)
				_peer_conn.create_offer()
		"sdp":
			if _remote_desc_ready:
				return # bỏ qua bản gửi trùng
			_peer_conn.set_remote_description(String(data["sdp_type"]), String(data["sdp"]))
			_remote_desc_ready = true
			if is_client():
				set_status("Đã tìm thấy phòng [%s], đang kết nối P2P..." % room_id, Level.WAIT)
			for ice in _pending_ice:
				_peer_conn.add_ice_candidate(String(ice["media"]), int(ice["index"]), String(ice["name"]))
			_pending_ice.clear()
		"ice":
			if _remote_desc_ready:
				_peer_conn.add_ice_candidate(String(data["media"]), int(data["index"]), String(data["name"]))
			else:
				_pending_ice.append(data)


func _send_mqtt_connect() -> void:
	var client_id := ("gd_" + str(randi())).to_utf8_buffer()
	var payload := PackedByteArray([0x00, 0x04])
	payload.append_array("MQTT".to_utf8_buffer())
	payload.append_array(PackedByteArray([0x04, 0x02, 0x02, 0x58, 0x00, client_id.size()]))
	payload.append_array(client_id)

	var packet := PackedByteArray([0x10])
	packet.append_array(_encode_mqtt_len(payload.size()))
	packet.append_array(payload)
	_ws.send(packet)


func _subscribe_mqtt(topic: String) -> void:
	var t_buf := topic.to_utf8_buffer()
	var payload := PackedByteArray([0x00, 0x01, (t_buf.size() >> 8) & 0xFF, t_buf.size() & 0xFF])
	payload.append_array(t_buf)
	payload.append(0x00)

	var packet := PackedByteArray([0x82])
	packet.append_array(_encode_mqtt_len(payload.size()))
	packet.append_array(payload)
	_ws.send(packet)


func _publish_signal(dict_data: Dictionary) -> void:
	if not _ws_active or _ws.get_ready_state() != WebSocketPeer.STATE_OPEN:
		return
	var t_buf := _pub_topic.to_utf8_buffer()
	var msg_buf := JSON.stringify(dict_data).to_utf8_buffer()
	var payload := PackedByteArray([(t_buf.size() >> 8) & 0xFF, t_buf.size() & 0xFF])
	payload.append_array(t_buf)
	payload.append_array(msg_buf)

	var packet := PackedByteArray([0x30])
	packet.append_array(_encode_mqtt_len(payload.size()))
	packet.append_array(payload)
	_ws.send(packet)


func _handle_mqtt_packet(packet: PackedByteArray) -> void:
	if packet.is_empty():
		return
	var packet_type := packet[0] & 0xF0
	if packet_type == 0x20: # CONNACK
		_subscribe_mqtt(_sub_topic)
		_subscribed = true
		if is_host():
			set_status("Gửi ID [%s] cho bạn bè, hoặc bấm Play để chơi offline." % room_id, Level.INFO)
		else:
			set_status("Đang gửi yêu cầu vào phòng [%s]..." % room_id, Level.WAIT)
			_join_retry = 0.0 # gửi join_request ngay ở khung hình kế tiếp
	elif packet_type == 0x30: # PUBLISH
		var idx := 1
		while idx < packet.size() and (packet[idx] & 128) != 0:
			idx += 1
		idx += 1
		if idx + 1 >= packet.size():
			return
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
