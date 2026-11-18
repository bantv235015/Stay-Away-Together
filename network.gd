extends Node
## Autoload "Network" – toàn bộ bắt tay P2P và giao tiếp online của Stay Away Together.
##
## Kênh ghép phòng (signaling): broker MQTT công cộng qua WebSocket. Hai máy chỉ dùng nó để
## trao đổi thông tin bắt tay theo ID phòng, sau đó dữ liệu game đi thẳng giữa hai máy.
##
## Đường truyền game (tự chọn):
##   • WebRTC – khi CẢ HAI máy có WebRTC (bản Web, hoặc desktop đã cài plugin "WebRTC plugin"
##     /webrtc-native từ AssetLib). Xuyên NAT tốt nhất nhờ STUN, và TURN nếu có cấu hình.
##   • ENet qua Internet – khi một trong hai máy không có WebRTC. Chủ phòng mở cổng UDP
##     ENET_PORT, tự xin router mở cổng bằng UPnP, lấy IP public rồi gửi địa chỉ cho thành viên
##     qua kênh ghép phòng. Router không hỗ trợ UPnP thì cần mở cổng UDP thủ công (port forwarding).
##
## Đăng ký: Project Settings → Globals → Autoload, Path = res://network.gd, Node Name = Network.

signal status_changed(text: String, level: int)
signal lobby_changed
signal peer_left
signal client_entered_game

enum Mode { NONE, OFFLINE, HOST, CLIENT }
enum Level { INFO, WAIT, OK, ERROR }

const GAME_SCENE_PATH := "res://game.tscn"

## Broker MQTT dùng để ghép phòng. Hai máy phải dùng cùng một broker.
## (Có thể đổi khi test bằng biến môi trường SAT_BROKER_URL.)
const BROKER_URL := "wss://broker.emqx.io:8084/mqtt"
const TOPIC_PREFIX := "stay_away_together/v2/"
const ROOM_CODE_CHARS := "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
const ROOM_CODE_LENGTH := 6
## Thành viên gửi lại yêu cầu vào phòng mỗi khoảng này cho tới khi chủ phòng trả lời.
const JOIN_RETRY_SEC := 3.0
## Thành viên bỏ cuộc nếu sau khoảng này vẫn chưa kết nối được.
const JOIN_TIMEOUT_SEC := 40.0
## Chủ phòng huỷ một lần bắt tay dang dở sau khoảng này để người khác vào được.
const HANDSHAKE_TIMEOUT_SEC := 20.0
const MQTT_PING_SEC := 30.0

## Cổng UDP chủ phòng mở khi dùng ENet (thử thêm vài cổng kế tiếp nếu bị chiếm).
const ENET_PORT := 24680
const ENET_PORT_TRIES := 5
## Thời gian thử mỗi địa chỉ của chủ phòng trước khi chuyển sang địa chỉ kế tiếp.
const ENET_ATTEMPT_SEC := 5.0
## Dùng khi router không hỗ trợ UPnP: hỏi IP public qua HTTP (để chơi được nếu đã mở cổng thủ công).
const PUBLIC_IP_URL := "https://api.ipify.org"

# STUN để lấy địa chỉ public, TURN để relay khi hai bên không thể nối thẳng (NAT đối xứng,
# mạng 4G / công ty chặn UDP...). TURN miễn phí của openrelay có thể ngừng bất cứ lúc nào:
# nên đăng ký một TURN miễn phí (vd. metered.ca) rồi thay username/credential bên dưới.
const ICE_SERVERS := {
	"iceServers": [
		{
			"urls": [
				"stun:stun.l.google.com:19302",
				"stun:stun1.l.google.com:19302",
				"stun:stun.cloudflare.com:3478",
			]
		},
		{
			"urls": [
				"turn:openrelay.metered.ca:80",
				"turn:openrelay.metered.ca:443",
				"turn:openrelay.metered.ca:443?transport=tcp",
			],
			"username": "openrelayproject",
			"credential": "openrelayproject",
		},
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

# ---------------------------------------------------------------- nội bộ: signaling MQTT
var _broker_url := BROKER_URL
var _ws := WebSocketPeer.new()
var _ws_active := false
var _mqtt_connected := false
var _subscribed := false
var _rx := PackedByteArray() # bộ đệm: một khung WebSocket có thể chứa nhiều / nửa gói MQTT
var _sub_topic := ""
var _pub_topic := ""
var _ping_timer := 0.0

# ---------------------------------------------------------------- nội bộ: bắt tay
## Mã phiên của lần vào phòng hiện tại (thành viên tạo, chủ phòng khoá theo).
var _session := ""
## Tin đã gửi trong phiên này, để gửi lại khi bên kia chưa nhận được.
var _sent_cache: Array[Dictionary] = []
var _handshake_timer := 0.0
var _join_retry := 0.0
var _join_elapsed := 0.0
var _transport := "" # "webrtc" | "enet"

# WebRTC
var _rtc_mp: WebRTCMultiplayerPeer
var _peer_conn: WebRTCPeerConnection
var _remote_desc_ready := false
var _pending_ice: Array[Dictionary] = []

# ENet
var _enet: ENetMultiplayerPeer
var _enet_port := 0
var _enet_ready := false     # chủ phòng: đã có danh sách địa chỉ để gửi
var _enet_addresses: Array[String] = []
var _enet_reply_pending := false
var _enet_try_list: Array[String] = []
var _enet_try_index := -1
var _enet_try_timer := 0.0
var _upnp_thread: Thread
var _upnp: UPNP
var _upnp_port := 0
var _ip_request: HTTPRequest


func _ready() -> void:
	randomize()
	var env_broker := OS.get_environment("SAT_BROKER_URL")
	if env_broker != "":
		_broker_url = env_broker
	my_profile["name"] = "Player %d" % randi_range(100, 999)
	my_room_code = generate_room_code()
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.server_disconnected.connect(_on_server_disconnected)
	multiplayer.connection_failed.connect(_on_connection_failed)


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST or what == NOTIFICATION_PREDELETE:
		_remove_port_mapping()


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

## Máy này có WebRTC không (bản Web, hoặc desktop đã cài plugin webrtc-native).
func has_webrtc() -> bool:
	return OS.has_feature("web") or ClassDB.class_exists("WebRTCLibPeerConnection")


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
	_open_signaling()
	set_status("Đang mở phòng [%s]..." % room_id, Level.WAIT)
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
	_session = "%08x%08x" % [randi(), randi()]
	_join_elapsed = 0.0
	_join_retry = 0.0
	_open_signaling()
	set_status("Đang tìm phòng [%s]..." % room_id, Level.WAIT)
	lobby_changed.emit()


func start_offline() -> void:
	leave_room(false)
	mode = Mode.OFFLINE
	_go_to_game()


func leave_room(notify: bool = true) -> void:
	var was_online := is_online()
	mode = Mode.NONE # đặt trước để các callback ngắt kết nối phía dưới bị bỏ qua
	_close_signaling()
	_reset_transport()
	_remove_port_mapping()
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


# ================================================================ vòng lặp
func _process(delta: float) -> void:
	_poll_upnp()
	if is_client() and peer_id == 0 and room_id != "":
		_join_elapsed += delta
		if _join_elapsed > JOIN_TIMEOUT_SEC:
			_join_failed("Không kết nối được tới phòng [%s]. Kiểm tra lại ID, hoặc xem hướng dẫn kết nối trong README." % room_id)
			return
		_tick_enet_attempt(delta)
	if is_host() and peer_id == 0 and _session != "":
		_handshake_timer += delta
		if _handshake_timer > HANDSHAKE_TIMEOUT_SEC:
			_reset_host_handshake("Lần kết nối vừa rồi không thành công. Phòng [%s] vẫn mở, đang chờ người chơi..." % room_id)
	_poll_signaling(delta)


# ================================================================ bắt tay (dùng chung cho 2 đường truyền)
func _on_signal_received(data: Dictionary) -> void:
	var type := String(data.get("type", ""))
	var session := String(data.get("session", ""))
	if is_host():
		_host_handle(type, session, data)
	elif is_client():
		if session != _session:
			return # tin của phiên khác / người khác
		_client_handle(type, data)


func _host_handle(type: String, session: String, data: Dictionary) -> void:
	if type != "join_request" and session != _session:
		return
	match type:
		"join_request":
			if peer_id != 0:
				return # phòng đã đủ người
			if _session != "" and session != _session:
				return # đang bắt tay với người khác
			if session == _session:
				_resend_cache() # thành viên chưa nhận được: gửi lại toàn bộ
				return
			_session = session
			_handshake_timer = 0.0
			_sent_cache.clear()
			var guest_webrtc := bool(data.get("webrtc", false))
			if guest_webrtc and has_webrtc():
				_transport = "webrtc"
				set_status("Có người chơi đang vào phòng, đang thiết lập kết nối P2P...", Level.WAIT)
				_setup_webrtc(true)
				_peer_conn.create_offer()
			else:
				_transport = "enet"
				set_status("Có người chơi đang vào phòng, đang mở cổng kết nối...", Level.WAIT)
				_start_enet_server()
				_enet_reply_pending = true
				_try_send_enet_info()
		"sdp", "ice":
			_handle_webrtc_signal(type, data)


func _client_handle(type: String, data: Dictionary) -> void:
	match type:
		"sdp":
			if _transport == "":
				_transport = "webrtc"
				_setup_webrtc(false)
			elif _remote_desc_ready:
				_resend_cache() # chủ phòng gửi lại offer: có thể answer của mình bị mất
				return
			set_status("Đã tìm thấy phòng [%s], đang kết nối P2P (WebRTC)..." % room_id, Level.WAIT)
			_handle_webrtc_signal(type, data)
		"ice":
			if _transport == "webrtc":
				_handle_webrtc_signal(type, data)
			else:
				_pending_ice.append(data) # tới trước offer
		"enet_info":
			if _transport != "":
				return
			_transport = "enet"
			_start_enet_client(data.get("addresses", []), int(data.get("port", 0)))


## Gửi tin trong phiên hiện tại và lưu lại để có thể gửi lại.
func _send_session(data: Dictionary) -> void:
	data["session"] = _session
	_sent_cache.append(data)
	_publish_signal(data)


func _resend_cache() -> void:
	for data in _sent_cache:
		_publish_signal(data)


## Chủ phòng huỷ lần bắt tay dang dở, sẵn sàng cho người khác.
func _reset_host_handshake(message: String) -> void:
	_session = ""
	_sent_cache.clear()
	_handshake_timer = 0.0
	if _transport == "webrtc":
		_reset_webrtc()
	_transport = ""
	_enet_reply_pending = false
	set_status(message, Level.WAIT)


func _reset_transport() -> void:
	_reset_webrtc()
	if _enet != null:
		_enet.close()
	_enet = null
	_enet_ready = false
	_enet_addresses.clear()
	_enet_reply_pending = false
	_enet_try_list.clear()
	_enet_try_index = -1
	var mp := multiplayer.multiplayer_peer
	if mp != null and not (mp is OfflineMultiplayerPeer):
		mp.close()
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	_session = ""
	_sent_cache.clear()
	_transport = ""
	_handshake_timer = 0.0
	if _ip_request != null:
		_ip_request.queue_free()
		_ip_request = null


# ================================================================ WebRTC
func _setup_webrtc(as_host: bool) -> void:
	var early_ice := _pending_ice.duplicate() # ICE tới trước offer: giữ lại
	_reset_webrtc()
	_pending_ice.assign(early_ice)
	_peer_conn = WebRTCPeerConnection.new()
	var err := _peer_conn.initialize(ICE_SERVERS)
	if err != OK:
		_fail("Không khởi tạo được WebRTC (lỗi %d)." % err)
		return
	_peer_conn.session_description_created.connect(_on_sdp_created)
	_peer_conn.ice_candidate_created.connect(_on_ice_created)
	_rtc_mp = WebRTCMultiplayerPeer.new()
	_rtc_mp.create_mesh(1 if as_host else 2)
	_rtc_mp.add_peer(_peer_conn, 2 if as_host else 1)
	multiplayer.multiplayer_peer = _rtc_mp
	_remote_desc_ready = false


func _reset_webrtc() -> void:
	if _peer_conn != null:
		_peer_conn.close()
	if _rtc_mp != null:
		_rtc_mp.close()
		if multiplayer.multiplayer_peer == _rtc_mp:
			multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	_peer_conn = null
	_rtc_mp = null
	_remote_desc_ready = false
	_pending_ice.clear()


func _on_sdp_created(type: String, sdp: String) -> void:
	if _peer_conn == null:
		return
	_peer_conn.set_local_description(type, sdp)
	_send_session({"type": "sdp", "sdp_type": type, "sdp": sdp})


func _on_ice_created(media: String, index: int, ice_name: String) -> void:
	_send_session({"type": "ice", "media": media, "index": index, "name": ice_name})


func _handle_webrtc_signal(type: String, data: Dictionary) -> void:
	if _peer_conn == null:
		return
	if type == "sdp":
		if _remote_desc_ready:
			return
		_peer_conn.set_remote_description(String(data["sdp_type"]), String(data["sdp"]))
		_remote_desc_ready = true
		for ice in _pending_ice:
			_peer_conn.add_ice_candidate(String(ice["media"]), int(ice["index"]), String(ice["name"]))
		_pending_ice.clear()
	elif type == "ice":
		if _remote_desc_ready:
			_peer_conn.add_ice_candidate(String(data["media"]), int(data["index"]), String(data["name"]))
		else:
			_pending_ice.append(data)


# ================================================================ ENet qua Internet
## Chủ phòng: mở cổng UDP, xin router mở cổng (UPnP), gom các địa chỉ để gửi cho thành viên.
## Chỉ chạy khi có người xin vào phòng bằng ENet (không mở cổng khi chẳng có ai vào).
func _start_enet_server() -> void:
	if _enet != null:
		return
	_enet = ENetMultiplayerPeer.new()
	var err := ERR_CANT_CREATE
	for i in ENET_PORT_TRIES:
		_enet_port = ENET_PORT + i
		err = _enet.create_server(_enet_port, 1)
		if err == OK:
			break
	if err != OK:
		_fail("Không mở được cổng UDP %d–%d trên máy này (lỗi %d)." % [ENET_PORT, ENET_PORT + ENET_PORT_TRIES - 1, err])
		return
	multiplayer.multiplayer_peer = _enet
	_enet_ready = false
	_enet_addresses.clear()
	_upnp_port = _enet_port
	if _upnp_thread != null:
		_finish_old_upnp_thread()
	_upnp_thread = Thread.new()
	_upnp_thread.start(_upnp_worker.bind(_enet_port))


## Chạy trên luồng phụ vì UPnP chờ router trả lời vài giây.
func _upnp_worker(port: int) -> Dictionary:
	var upnp := UPNP.new()
	var result := {"upnp": upnp, "mapped": false, "external_ip": "", "error": ""}
	var err := upnp.discover(2000, 2, "InternetGatewayDevice")
	if err != UPNP.UPNP_RESULT_SUCCESS:
		result["error"] = "không tìm thấy router hỗ trợ UPnP (mã %d)" % err
		return result
	var gateway := upnp.get_gateway()
	if gateway == null or not gateway.is_valid_gateway():
		result["error"] = "router không cho phép UPnP"
		return result
	var map_err := upnp.add_port_mapping(port, port, "Stay Away Together", "UDP", 0)
	result["mapped"] = map_err == UPNP.UPNP_RESULT_SUCCESS
	if not result["mapped"]:
		result["error"] = "router từ chối mở cổng (mã %d)" % map_err
	result["external_ip"] = upnp.query_external_address()
	return result


## Luồng UPnP của phòng cũ vẫn đang chạy: chờ nó xong và dọn cổng nó đã mở.
func _finish_old_upnp_thread() -> void:
	var old: Dictionary = _upnp_thread.wait_to_finish()
	_upnp_thread = null
	if old.get("mapped", false):
		(old["upnp"] as UPNP).delete_port_mapping(_upnp_port, "UDP")


func _poll_upnp() -> void:
	if _upnp_thread == null or _upnp_thread.is_alive():
		return
	var result: Dictionary = _upnp_thread.wait_to_finish()
	_upnp_thread = null
	if not is_host() or _enet == null:
		# phòng đã đóng trong lúc chờ UPnP
		if result["mapped"]:
			(result["upnp"] as UPNP).delete_port_mapping(_upnp_port, "UDP")
		return
	if result["mapped"]:
		_upnp = result["upnp"]
	var ip: String = result["external_ip"]
	if ip != "" and _is_public_ipv4(ip):
		_finish_enet_addresses(ip, "")
	elif ip != "":
		# IP "public" của router vẫn là IP nội bộ → nhà mạng dùng CGNAT, người ngoài không vào được
		_finish_enet_addresses("", "Nhà mạng của bạn dùng CGNAT (IP router %s) nên máy ngoài mạng không vào được bằng ENet. Hãy cài plugin WebRTC cho cả hai máy." % ip)
	else:
		# Không có UPnP: hỏi IP public qua HTTP, cần mở cổng thủ công trên router
		_request_public_ip(String(result["error"]))


func _request_public_ip(upnp_error: String) -> void:
	_ip_request = HTTPRequest.new()
	_ip_request.timeout = 5.0
	add_child(_ip_request)
	_ip_request.request_completed.connect(func(_r: int, code: int, _h: PackedStringArray, body: PackedByteArray) -> void:
		var ip := body.get_string_from_utf8().strip_edges() if code == 200 else ""
		if _ip_request != null:
			_ip_request.queue_free()
			_ip_request = null
		var hint := "Không tự mở được cổng (%s). Người ở mạng khác chỉ vào được nếu bạn mở cổng UDP %d trên router tới máy này, hoặc cả hai máy cài plugin WebRTC." % [upnp_error, _enet_port]
		_finish_enet_addresses(ip if _is_public_ipv4(ip) else "", hint))
	if _ip_request.request(PUBLIC_IP_URL) != OK:
		_ip_request.queue_free()
		_ip_request = null
		_finish_enet_addresses("", "Không tự mở được cổng (%s) và không lấy được IP public." % upnp_error)


func _finish_enet_addresses(public_ip: String, warning: String) -> void:
	if not is_host() or _enet == null:
		return
	_enet_addresses.clear()
	if public_ip != "":
		_enet_addresses.append(public_ip)
	for ip in _local_ipv4_addresses():
		_enet_addresses.append(ip)
	_enet_addresses.append("127.0.0.1") # hai cửa sổ trên cùng một máy
	_enet_ready = true
	if peer_id == 0 and warning != "":
		set_status("Người chơi đang vào phòng. Lưu ý: %s" % warning, Level.WAIT)
	_try_send_enet_info()


func _try_send_enet_info() -> void:
	if not _enet_reply_pending or not _enet_ready:
		return
	_enet_reply_pending = false
	_send_session({"type": "enet_info", "addresses": _enet_addresses, "port": _enet_port})


## Thành viên: thử lần lượt các địa chỉ của chủ phòng (ưu tiên địa chỉ cùng mạng LAN).
func _start_enet_client(addresses: Array, port: int) -> void:
	if port <= 0 or addresses.is_empty():
		_join_failed("Chủ phòng không gửi được địa chỉ kết nối.")
		return
	var mine := _local_ipv4_addresses()
	var same_lan: Array[String] = []
	var others: Array[String] = []
	for a in addresses:
		var ip := String(a)
		if ip == "127.0.0.1":
			continue
		var lan := false
		for m in mine:
			if _same_subnet24(ip, m):
				lan = true
		if lan:
			same_lan.append(ip)
		else:
			others.append(ip)
	_enet_try_list = same_lan + others
	_enet_try_list.append("127.0.0.1")
	_enet_port = port
	_enet_try_index = -1
	_try_next_enet_address()


func _try_next_enet_address() -> void:
	if not is_client() or peer_id != 0:
		return
	var previous := _enet
	_enet_try_index += 1
	if _enet_try_index >= _enet_try_list.size():
		_join_failed("Không nối được tới máy chủ phòng [%s]. Chủ phòng cần mở cổng UDP %d trên router, hoặc cả hai máy cài plugin WebRTC." % [room_id, _enet_port])
		return
	var ip := _enet_try_list[_enet_try_index]
	_enet = ENetMultiplayerPeer.new()
	var err := _enet.create_client(ip, _enet_port)
	if err != OK:
		_try_next_enet_address()
		return
	# Gắn peer mới trước rồi mới đóng peer cũ, để tín hiệu thất bại của lần thử cũ
	# không bị tính nhầm cho lần thử mới.
	multiplayer.multiplayer_peer = _enet
	if previous != null:
		previous.close()
	_enet_try_timer = 0.0
	set_status("Đang nối tới chủ phòng %s:%d (%d/%d)..." % [ip, _enet_port, _enet_try_index + 1, _enet_try_list.size()], Level.WAIT)


func _tick_enet_attempt(delta: float) -> void:
	if _transport != "enet" or _enet_try_index < 0:
		return
	_enet_try_timer += delta
	if _enet_try_timer > ENET_ATTEMPT_SEC:
		_try_next_enet_address()


func _remove_port_mapping() -> void:
	if _upnp != null and _upnp_port > 0:
		_upnp.delete_port_mapping(_upnp_port, "UDP")
	_upnp = null


func _local_ipv4_addresses() -> Array[String]:
	var out: Array[String] = []
	for ip in IP.get_local_addresses():
		if ip.count(".") == 3 and not ip.begins_with("127.") and not ip.begins_with("169.254."):
			out.append(ip)
	return out


func _is_public_ipv4(ip: String) -> bool:
	var parts := ip.split(".")
	if parts.size() != 4:
		return false
	var a := parts[0].to_int()
	var b := parts[1].to_int()
	if a == 10 or a == 127 or a == 0 or a >= 224:
		return false
	if a == 172 and b >= 16 and b <= 31:
		return false
	if a == 192 and b == 168:
		return false
	if a == 100 and b >= 64 and b <= 127: # CGNAT
		return false
	if a == 169 and b == 254:
		return false
	return true


func _same_subnet24(a: String, b: String) -> bool:
	var pa := a.split(".")
	var pb := b.split(".")
	return pa.size() == 4 and pb.size() == 4 and pa[0] == pb[0] and pa[1] == pb[1] and pa[2] == pb[2]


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
	var via := "WebRTC" if _transport == "webrtc" else "ENet"
	set_status("Đã kết nối với đồng đội! (%s)" % via, Level.OK)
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
	# ENet: địa chỉ này không nối được → thử địa chỉ kế tiếp của chủ phòng
	if is_client() and _transport == "enet" and peer_id == 0:
		call_deferred("_try_next_enet_address")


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
func _open_signaling() -> void:
	var host := is_host()
	_sub_topic = TOPIC_PREFIX + room_id + ("/to_host" if host else "/to_client")
	_pub_topic = TOPIC_PREFIX + room_id + ("/to_client" if host else "/to_host")
	_open_broker()


func _open_broker() -> void:
	_ws = WebSocketPeer.new()
	_ws.supported_protocols = PackedStringArray(["mqtt"])
	_mqtt_connected = false
	_subscribed = false
	_rx.clear()
	var err := _ws.connect_to_url(_broker_url)
	_ws_active = err == OK
	if err != OK:
		_fail("Không kết nối được máy chủ ghép phòng (lỗi %d)." % err)


func _close_signaling() -> void:
	if _ws_active:
		_ws.close()
	_ws_active = false
	_mqtt_connected = false
	_subscribed = false
	_rx.clear()


func _poll_signaling(delta: float) -> void:
	if not _ws_active:
		return
	_ws.poll()
	match _ws.get_ready_state():
		WebSocketPeer.STATE_OPEN:
			if not _mqtt_connected:
				_send_mqtt_connect()
				_mqtt_connected = true
			while _ws_active and _ws.get_available_packet_count() > 0:
				_rx.append_array(_ws.get_packet())
				_drain_mqtt_buffer()
			_ping_timer += delta
			if _ping_timer >= MQTT_PING_SEC:
				_ping_timer = 0.0
				_ws.send(PackedByteArray([0xC0, 0x00])) # PINGREQ giữ kết nối broker
			# Thành viên gửi lại yêu cầu vào phòng cho tới khi chủ phòng trả lời
			if is_client() and _subscribed and peer_id == 0:
				_join_retry -= delta
				if _join_retry <= 0.0:
					_join_retry = JOIN_RETRY_SEC
					_publish_signal({"type": "join_request", "session": _session, "webrtc": has_webrtc()})
		WebSocketPeer.STATE_CLOSED:
			# Broker rớt giữa chừng (timeout, mất mạng...) → nối lại nếu vẫn đang chờ ghép
			if is_online() and peer_id == 0:
				_open_broker()
			else:
				_ws_active = false


## Tách từng gói MQTT hoàn chỉnh ra khỏi bộ đệm (một khung WebSocket có thể chứa
## nhiều gói, hoặc một gói bị chia ra nhiều khung).
func _drain_mqtt_buffer() -> void:
	while _rx.size() >= 2:
		var multiplier := 1
		var length := 0
		var idx := 1
		var complete_len := false
		while idx < _rx.size() and idx <= 4:
			var byte := _rx[idx]
			length += (byte & 127) * multiplier
			multiplier *= 128
			idx += 1
			if (byte & 128) == 0:
				complete_len = true
				break
		if not complete_len:
			return # chưa đủ byte độ dài
		var total := idx + length
		if _rx.size() < total:
			return # gói chưa về đủ
		var packet := _rx.slice(0, total)
		_rx = _rx.slice(total)
		_handle_mqtt_packet(packet, idx)
		if not _ws_active:
			return


func _handle_mqtt_packet(packet: PackedByteArray, header_len: int) -> void:
	var packet_type := packet[0] & 0xF0
	if packet_type == 0x20: # CONNACK
		_subscribe_mqtt(_sub_topic)
		_subscribed = true
		if is_host():
			set_status("Gửi ID [%s] cho bạn bè, hoặc bấm Play để chơi offline." % room_id, Level.INFO)
		else:
			set_status("Đang gửi yêu cầu vào phòng [%s]..." % room_id, Level.WAIT)
			_join_retry = 0.0 # gửi join_request ngay
	elif packet_type == 0x30: # PUBLISH
		var qos := (packet[0] >> 1) & 0x03
		var idx := header_len
		if idx + 1 >= packet.size():
			return
		var topic_len := (packet[idx] << 8) | packet[idx + 1]
		idx += 2 + topic_len
		if qos > 0:
			idx += 2 # bỏ qua packet id
		var parsed = JSON.parse_string(packet.slice(idx).get_string_from_utf8())
		if typeof(parsed) == TYPE_DICTIONARY:
			_on_signal_received(parsed)


func _send_mqtt_connect() -> void:
	var client_id := ("sat_%08x" % randi()).to_utf8_buffer()
	var payload := PackedByteArray([0x00, 0x04])
	payload.append_array("MQTT".to_utf8_buffer())
	# MQTT 3.1.1, clean session, keep-alive 60 giây
	payload.append_array(PackedByteArray([0x04, 0x02, 0x00, 0x3C, 0x00, client_id.size()]))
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
	if not _ws_active or _ws.get_ready_state() != WebSocketPeer.STATE_OPEN or not _subscribed:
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
