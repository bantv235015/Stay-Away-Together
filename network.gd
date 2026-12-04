extends Node
## Autoload "Network" – toàn bộ bắt tay P2P và giao tiếp online của Stay Away Together.
##
## Cách hai máy tìm thấy nhau (chạy song song, cách nào xong trước dùng cách đó):
##   1. LAN (chỉ bản desktop): người vào phòng hỏi "ai đang mở phòng ABC?" bằng UDP broadcast
##      và gửi tới 127.0.0.1 → chủ phòng trả lời ngay → nối ENet thẳng. Hai cửa sổ trên cùng
##      một máy hoặc cùng mạng Wi-Fi nối được trong vài chục mili-giây, không cần Internet.
##   2. Internet: hai máy cùng nối tới NHIỀU broker MQTT công cộng (WebSocket) một lúc để
##      trao đổi thông tin bắt tay theo ID phòng. Tin nào tới trước dùng trước; một broker chết
##      hay chậm không làm hỏng việc vào phòng.
##
## Đường truyền dữ liệu game:
##   • "lan"    – ENet trong mạng nội bộ (desktop ↔ desktop).
##   • "webrtc" – P2P qua Internet khi CẢ HAI máy có WebRTC (bản Web, hoặc desktop đã cài
##                plugin "WebRTC plugin" / webrtc-native từ AssetLib).
##   • "relay"  – dự phòng cuối cùng: dữ liệu game đi qua chính các broker MQTT. Chậm hơn
##                P2P một chút nhưng luôn nối được (NAT khó, mạng 4G/công ty, desktop chưa có
##                plugin WebRTC, trình duyệt...). Tự bật nếu WebRTC không nối được sau vài giây.
##
## Đăng ký: Project Settings → Globals → Autoload, Path = res://network.gd, Node Name = Network.

signal status_changed(text: String, level: int)
signal lobby_changed
signal peer_left
signal client_entered_game

enum Mode { NONE, OFFLINE, HOST, CLIENT }
enum Level { INFO, WAIT, OK, ERROR }

const GAME_SCENE_PATH := "res://game.tscn"

## Các broker MQTT qua WebSocket bảo mật. Hai máy nối tới tất cả cùng lúc.
## Có thể thay bằng broker riêng của bạn; khi test có thể ghi đè bằng biến môi trường
## SAT_BROKERS="ws://127.0.0.1:9001,ws://..." (chỉ bản desktop).
const BROKERS := [
	{"url": "wss://broker.emqx.io:8084/mqtt"},
	{"url": "wss://broker.hivemq.com:8884/mqtt"},
	{"url": "wss://test.mosquitto.org:8081/mqtt"},
	{"url": "wss://public.cloud.shiftr.io", "user": "public", "pass": "public"}, # cổng 443
]
const TOPIC_PREFIX := "stay_away_together/v3/"
const ROOM_CODE_CHARS := "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
const ROOM_CODE_LENGTH := 6

## Người vào phòng gửi lại yêu cầu mỗi khoảng này cho tới khi kết nối xong.
const JOIN_RETRY_SEC := 1.5
## Bỏ cuộc nếu sau khoảng này vẫn không tìm thấy phòng.
const JOIN_TIMEOUT_SEC := 30.0
## Chủ phòng đang bắt tay dở với một người mà quá khoảng này chưa xong → nhận người mới hơn.
const PREEMPT_AFTER_SEC := 3.0
## Chủ phòng bỏ một lần bắt tay không thành sau khoảng này.
const HANDSHAKE_TIMEOUT_SEC := 25.0
## WebRTC chưa nối được sau khoảng này → chuyển sang relay.
const WEBRTC_TIMEOUT_SEC := 6.0
## Đã trao đổi SDP mà quá khoảng này không nhận được ICE candidate nào → bên kia bị chặn UDP
## (mạng công ty, 4G...), P2P chắc chắn hỏng → chuyển relay ngay, khỏi chờ WEBRTC_TIMEOUT_SEC.
const NO_ICE_SEC := 3.0

## LAN: cổng UDP tìm phòng (mỗi cửa sổ game giữ một cổng trong dải này) và cổng ENet.
const LAN_PORT := 24690
const LAN_PORT_COUNT := 8
const ENET_PORT := 24680
const ENET_PORT_TRIES := 5
## Người vào phòng chờ trả lời LAN trong khoảng này trước khi hỏi qua Internet.
const LAN_GRACE_SEC := 0.3
## Nối ENet LAN không xong sau khoảng này → quay sang đường Internet.
const LAN_CONNECT_TIMEOUT_SEC := 2.5

# STUN để tìm địa chỉ public cho WebRTC. Muốn P2P xuyên được NAT khó thì thêm máy chủ TURN của
# bạn (vd. đăng ký miễn phí ở metered.ca) vào TURN_SERVERS; không có TURN thì relay sẽ lo phần đó.
const STUN_SERVERS := ["stun:stun.l.google.com:19302", "stun:stun1.l.google.com:19302", "stun:stun.cloudflare.com:3478"]
const TURN_SERVERS: Array = [
	# {"urls": ["turn:global.relay.metered.ca:80"], "username": "...", "credential": "..."},
]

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
var _broker_cfgs: Array = []
var _brokers: Array = []          # Broker
var _sig_in := ""                 # topic nhận tin bắt tay
var _sig_out := ""                # topic gửi tin bắt tay
var _relay_in := ""               # topic nhận dữ liệu relay
var _relay_out := ""
var _seen_mids := {}

var _session := ""                # mã phiên của lần vào phòng hiện tại
var _transport := ""              # "" | "lan" | "webrtc" | "relay"
var _sent_cache: Array[Dictionary] = []
var _last_resend_ms := 0
var _handshake_t := 0.0           # chủ phòng: thời gian của lần bắt tay hiện tại
var _join_t := 0.0                # người vào phòng: thời gian từ lúc bấm Join
var _join_retry := 0.0
var _accepted := false            # người vào phòng: chủ phòng đã trả lời
var _broker_warned := false

# LAN
var _lan: PacketPeerUDP
var _lan_retry := 0.0
var _lan_t := 0.0
var _lan_port_used := 0
var _enet: ENetMultiplayerPeer

# WebRTC
var _rtc_mp: WebRTCMultiplayerPeer
var _peer_conn: WebRTCPeerConnection
var _remote_desc_ready := false
var _remote_desc_t := 0.0
var _remote_ice := 0
var _pending_ice: Array[Dictionary] = []
var _relay_asked := false

# Relay
var _relay: RelayPeer


func _ready() -> void:
	randomize()
	_broker_cfgs = BROKERS.duplicate(true)
	var env := OS.get_environment("SAT_BROKERS") if not OS.has_feature("web") else ""
	if env != "":
		_broker_cfgs.clear()
		for u in env.split(",", false):
			_broker_cfgs.append({"url": u.strip_edges()})
	my_profile["name"] = "Player %d" % randi_range(100, 999)
	my_room_code = generate_room_code()
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.server_disconnected.connect(_on_server_disconnected)
	multiplayer.connection_failed.connect(_on_connection_failed)


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		leave_room(false) # báo cho bên kia biết ngay thay vì để họ chờ hết giờ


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

## Máy này dùng được LAN (UDP + ENet) không. Trình duyệt thì không.
func has_lan() -> bool:
	return not OS.has_feature("web") and OS.get_environment("SAT_NO_LAN") == ""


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
	_sig_in = TOPIC_PREFIX + room_id + "/h"
	_open_signaling([_sig_in, TOPIC_PREFIX + room_id + "/r/+/h"])
	_lan_host_open()
	_broker_warned = false
	set_status("Gửi ID [%s] cho bạn bè, hoặc bấm Play để chơi offline." % room_id, Level.INFO)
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
	_join_t = 0.0
	_join_retry = 0.0
	_accepted = false
	_sig_out = TOPIC_PREFIX + room_id + "/h"
	_relay_out = TOPIC_PREFIX + room_id + "/r/" + _session + "/h"
	_relay_in = TOPIC_PREFIX + room_id + "/r/" + _session + "/c"
	_open_signaling([TOPIC_PREFIX + room_id + "/c/" + _session, _relay_in])
	_lan_client_open()
	set_status("Đang tìm phòng [%s]..." % room_id, Level.WAIT)
	lobby_changed.emit()


func start_offline() -> void:
	leave_room(false)
	mode = Mode.OFFLINE
	_go_to_game()


func leave_room(notify: bool = true) -> void:
	var was_online := is_online()
	mode = Mode.NONE # đặt trước để các callback ngắt kết nối phía dưới bị bỏ qua
	_reset_transport()
	_close_signaling()
	_lan_close()
	room_id = ""
	peer_id = 0
	peer_profile = {}
	guest_ready = false
	client_in_game = false
	_session = ""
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
	for b in _brokers.duplicate():
		b.poll(delta)
	_lan_poll(delta)
	if not is_online() or peer_id != 0:
		return
	if is_client():
		_client_tick(delta)
	elif is_host():
		_host_tick(delta)


func _client_tick(delta: float) -> void:
	_join_t += delta
	if _join_t > JOIN_TIMEOUT_SEC:
		if _accepted:
			_join_failed("Đã tìm thấy phòng [%s] nhưng không nối được. Hãy thử Join lại." % room_id)
		else:
			_join_failed("Không tìm thấy phòng [%s]. Kiểm tra lại ID và chắc chắn chủ phòng đang mở game." % room_id)
		return
	# LAN nối không xong → bỏ, quay sang Internet
	if _transport == "lan":
		_lan_t += delta
		if _lan_t > LAN_CONNECT_TIMEOUT_SEC:
			_reset_transport()
			set_status("Không nối được qua mạng LAN, đang thử qua Internet...", Level.WAIT)
		return
	# Gửi yêu cầu vào phòng qua Internet (sau một nhịp ngắn để LAN kịp trả lời)
	if _join_t < LAN_GRACE_SEC and has_lan():
		return
	_join_retry -= delta
	if _join_retry <= 0.0:
		_join_retry = JOIN_RETRY_SEC
		_send_join_request()
	# WebRTC hỏng hẳn, hoặc chủ phòng không gửi được ICE nào → xin chuyển sang relay ngay
	if _transport == "webrtc" and _peer_conn != null and not _relay_asked:
		if _remote_desc_ready:
			_remote_desc_t += delta
		if _webrtc_hopeless():
			_relay_asked = true
			_send_signal({"type": "want_relay"})
	_warn_if_no_broker()


func _host_tick(delta: float) -> void:
	if _session == "":
		_warn_if_no_broker()
		return
	_handshake_t += delta
	if _transport == "webrtc":
		if _remote_desc_ready:
			_remote_desc_t += delta
		if _webrtc_hopeless() or _handshake_t > WEBRTC_TIMEOUT_SEC:
			_switch_to_relay()
	elif _handshake_t > HANDSHAKE_TIMEOUT_SEC:
		_reset_host_handshake("Lần kết nối vừa rồi không thành công. Phòng [%s] vẫn mở, đang chờ người chơi..." % room_id)


func _warn_if_no_broker() -> void:
	if _broker_warned or _ready_brokers().size() > 0:
		return
	var t := _join_t if is_client() else _handshake_t
	if is_host():
		for b in _brokers:
			t = maxf(t, b.age)
	if t < 8.0:
		return
	_broker_warned = true
	if is_host() and has_lan():
		set_status("Phòng [%s] mở, nhưng chưa nối được máy chủ ghép phòng nên hiện chỉ chơi được trong mạng LAN. Kiểm tra Internet." % room_id, Level.WAIT)
	elif is_host():
		set_status("Phòng [%s] mở, nhưng chưa nối được máy chủ ghép phòng, vẫn đang thử... Kiểm tra Internet." % room_id, Level.WAIT)
	else:
		set_status("Chưa nối được máy chủ ghép phòng, vẫn đang thử... Kiểm tra Internet.", Level.WAIT)


# ================================================================ bắt tay qua Internet
func _send_join_request() -> void:
	_publish_json(_sig_out, {"type": "join_request", "session": _session,
		"webrtc": has_webrtc(), "mid": _new_mid()})


## Gửi tin của phiên hiện tại và lưu lại để gửi lại khi bên kia chưa nhận được.
func _send_signal(data: Dictionary) -> void:
	data["session"] = _session
	data["mid"] = _new_mid()
	_sent_cache.append(data)
	_publish_json(_sig_out, data)


func _resend_cache() -> void:
	var now := Time.get_ticks_msec()
	if now - _last_resend_ms < 1200:
		return
	_last_resend_ms = now
	for data in _sent_cache:
		_publish_json(_sig_out, data)


func _on_signal_received(data: Dictionary) -> void:
	var mid := String(data.get("mid", ""))
	if mid != "":
		if _seen_mids.has(mid):
			return # cùng một tin tới từ nhiều broker
		_seen_mids[mid] = true
		if _seen_mids.size() > 600:
			_seen_mids.clear()
			_seen_mids[mid] = true
	var type := String(data.get("type", ""))
	var session := String(data.get("session", ""))
	if is_host():
		_host_handle(type, session, data)
	elif is_client() and session == _session:
		_client_handle(type, data)


func _host_handle(type: String, session: String, data: Dictionary) -> void:
	if peer_id != 0:
		return # phòng đã đủ người
	if type == "join_request":
		if session == _session:
			if _transport == "lan" and _handshake_t > LAN_CONNECT_TIMEOUT_SEC:
				_reset_host_handshake("") # LAN không nối được, làm lại qua Internet
			else:
				_resend_cache() # người vào phòng chưa nhận đủ: gửi lại
				return
		elif _session != "":
			if _handshake_t < PREEMPT_AFTER_SEC:
				return # đang bắt tay dở với người khác, còn mới
			_reset_host_handshake("") # lần bắt tay cũ bị kẹt: nhường cho người mới
		_begin_host_handshake(session, bool(data.get("webrtc", false)))
		return
	if session != _session:
		return
	match type:
		"sdp", "ice":
			_handle_webrtc_signal(type, data)
		"want_relay":
			if _transport == "webrtc":
				_switch_to_relay()


func _begin_host_handshake(session: String, guest_webrtc: bool) -> void:
	_session = session
	_handshake_t = 0.0
	_sent_cache.clear()
	_sig_out = TOPIC_PREFIX + room_id + "/c/" + session
	_relay_in = TOPIC_PREFIX + room_id + "/r/" + session + "/h"
	_relay_out = TOPIC_PREFIX + room_id + "/r/" + session + "/c"
	if guest_webrtc and has_webrtc():
		_transport = "webrtc"
		_send_signal({"type": "accept", "transport": "webrtc"})
		set_status("Có người chơi đang vào phòng, đang thiết lập kết nối P2P...", Level.WAIT)
		_setup_webrtc(true)
		_peer_conn.create_offer()
	else:
		_transport = "relay"
		_send_signal({"type": "accept", "transport": "relay"})
		set_status("Có người chơi đang vào phòng, đang kết nối...", Level.WAIT)
		_start_relay(true)


func _client_handle(type: String, data: Dictionary) -> void:
	if peer_id != 0:
		return
	match type:
		"accept":
			if _accepted:
				return
			_accepted = true
			if String(data.get("transport", "")) == "relay":
				_start_relay_client()
			elif _transport == "":
				_transport = "webrtc"
				_setup_webrtc(false)
				set_status("Đã tìm thấy phòng [%s], đang kết nối P2P..." % room_id, Level.WAIT)
		"sdp":
			_accepted = true
			if _transport == "relay":
				return
			if _transport != "webrtc":
				_transport = "webrtc"
				_setup_webrtc(false)
			elif _remote_desc_ready:
				_resend_cache() # chủ phòng gửi lại offer: có thể answer của mình bị mất
				return
			_handle_webrtc_signal(type, data)
		"ice":
			if _transport == "webrtc":
				_handle_webrtc_signal(type, data)
			elif _transport == "":
				_pending_ice.append(data) # tới trước offer
		"relay":
			_accepted = true
			_start_relay_client()


func _start_relay_client() -> void:
	if _transport == "relay":
		return
	_reset_transport_keep_session()
	_transport = "relay"
	set_status("Đã tìm thấy phòng [%s], đang kết nối qua máy chủ trung gian..." % room_id, Level.WAIT)
	_start_relay(false)


func _switch_to_relay() -> void:
	_reset_transport_keep_session()
	_transport = "relay"
	_handshake_t = 0.0
	_send_signal({"type": "relay"})
	set_status("Không nối P2P được, đang kết nối qua máy chủ trung gian...", Level.WAIT)
	_start_relay(true)


## Chủ phòng huỷ lần bắt tay dang dở, sẵn sàng cho người khác.
func _reset_host_handshake(message: String) -> void:
	_reset_transport()
	_session = ""
	_sent_cache.clear()
	_handshake_t = 0.0
	if message != "":
		set_status(message, Level.WAIT)


func _reset_transport() -> void:
	_reset_transport_keep_session()
	_transport = ""
	_sent_cache.clear()


## Đóng đường truyền hiện tại nhưng giữ phiên bắt tay (dùng khi đổi WebRTC → relay).
func _reset_transport_keep_session() -> void:
	_reset_webrtc()
	if _relay != null:
		_relay.close()
		_relay = null
	if _enet != null:
		_enet.close()
		_enet = null
	var mp := multiplayer.multiplayer_peer
	if mp != null and not (mp is OfflineMultiplayerPeer):
		mp.close()
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	_lan_t = 0.0
	_relay_asked = false


# ================================================================ WebRTC
## P2P chắc chắn không nối được: kết nối báo hỏng, hoặc đã có SDP của bên kia mà mãi không có ICE.
func _webrtc_hopeless() -> bool:
	if _peer_conn == null:
		return false
	if _peer_conn.get_connection_state() == WebRTCPeerConnection.STATE_FAILED:
		return true
	return _remote_desc_ready and _remote_ice == 0 and _remote_desc_t > NO_ICE_SEC


func _setup_webrtc(as_host: bool) -> void:
	var early_ice := _pending_ice.duplicate() # ICE tới trước offer: giữ lại
	_reset_webrtc()
	_pending_ice.assign(early_ice)
	_peer_conn = WebRTCPeerConnection.new()
	var ice: Array = [{"urls": STUN_SERVERS}]
	ice.append_array(TURN_SERVERS)
	var err := _peer_conn.initialize({"iceServers": ice})
	if err != OK:
		_peer_conn = null
		if as_host:
			_switch_to_relay()
		else:
			_send_signal({"type": "want_relay"})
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
	_remote_desc_t = 0.0
	_remote_ice = 0
	_pending_ice.clear()


func _on_sdp_created(type: String, sdp: String) -> void:
	if _peer_conn == null:
		return
	_peer_conn.set_local_description(type, sdp)
	_send_signal({"type": "sdp", "sdp_type": type, "sdp": sdp})


func _on_ice_created(media: String, index: int, ice_name: String) -> void:
	if _peer_conn == null:
		return
	_send_signal({"type": "ice", "media": media, "index": index, "name": ice_name})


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
		_remote_ice += 1
		if _remote_desc_ready:
			_peer_conn.add_ice_candidate(String(data["media"]), int(data["index"]), String(data["name"]))
		else:
			_pending_ice.append(data)


# ================================================================ Relay qua broker
func _start_relay(as_host: bool) -> void:
	_relay = RelayPeer.new(as_host, _relay_send)
	multiplayer.multiplayer_peer = _relay


func _relay_send(frame: PackedByteArray) -> void:
	# gửi qua 2 broker nhanh nhất (tin trùng bị loại ở phía nhận)
	var ready := _ready_brokers()
	ready.sort_custom(func(a, b): return a.connect_ms < b.connect_ms)
	for i in mini(2, ready.size()):
		ready[i].publish(_relay_out, frame)


# ================================================================ LAN (desktop)
## Chủ phòng: giữ một cổng UDP trong dải LAN_PORT.. để trả lời câu hỏi "ai đang mở phòng X?".
func _lan_host_open() -> void:
	_lan_close()
	if not has_lan():
		return
	_lan = PacketPeerUDP.new()
	for i in LAN_PORT_COUNT:
		if _lan.bind(LAN_PORT + i, "0.0.0.0") == OK:
			return
	_lan = null # cả dải cổng đều bận (quá nhiều cửa sổ): bỏ qua LAN


## Người vào phòng: mở cổng UDP ngẫu nhiên để hỏi và nhận trả lời.
func _lan_client_open() -> void:
	_lan_close()
	if not has_lan():
		return
	_lan = PacketPeerUDP.new()
	_lan.set_broadcast_enabled(true)
	if _lan.bind(0, "0.0.0.0") != OK:
		_lan = null
	_lan_retry = 0.0


func _lan_close() -> void:
	if _lan != null:
		_lan.close()
	_lan = null


func _lan_poll(delta: float) -> void:
	if _lan == null:
		return
	while _lan != null and _lan.get_available_packet_count() > 0:
		var pkt := _lan.get_packet()
		var ip := _lan.get_packet_ip()
		var port := _lan.get_packet_port()
		var data = JSON.parse_string(pkt.get_string_from_utf8())
		if typeof(data) == TYPE_DICTIONARY and String(data.get("room", "")) == room_id:
			if is_host():
				_lan_on_query(data, ip, port)
			elif is_client():
				_lan_on_answer(data, ip)
	# người vào phòng: hỏi lặp lại cho tới khi có đường truyền
	if _lan != null and is_client() and peer_id == 0 and _transport == "" and not _accepted:
		_lan_retry -= delta
		if _lan_retry <= 0.0:
			_lan_retry = 0.25 if _join_t < 2.0 else 1.0
			_lan_send_queries()


func _lan_send_queries() -> void:
	var msg := JSON.stringify({"t": "q", "room": room_id, "session": _session}).to_utf8_buffer()
	var targets: Array[String] = ["127.0.0.1", "255.255.255.255"]
	for ip in IP.get_local_addresses():
		var p := ip.split(".")
		if p.size() == 4 and not ip.begins_with("127.") and not ip.begins_with("169.254."):
			targets.append("%s.%s.%s.255" % [p[0], p[1], p[2]])
	for ip in targets:
		for i in LAN_PORT_COUNT:
			_lan.set_dest_address(ip, LAN_PORT + i)
			_lan.put_packet(msg)


func _lan_on_query(data: Dictionary, ip: String, port: int) -> void:
	if String(data.get("t", "")) != "q" or peer_id != 0:
		return
	var session := String(data.get("session", ""))
	if session == "":
		return
	if _session != session:
		if _session != "" and _handshake_t < PREEMPT_AFTER_SEC:
			return # đang bắt tay với người khác
		if _session != "":
			_reset_host_handshake("")
		_session = session
		_handshake_t = 0.0
		_transport = "lan"
		_enet = ENetMultiplayerPeer.new()
		var err := ERR_CANT_CREATE
		var used := 0
		for i in ENET_PORT_TRIES:
			used = ENET_PORT + i
			err = _enet.create_server(used, 1)
			if err == OK:
				break
		if err != OK:
			_enet = null
			_reset_host_handshake("")
			return
		multiplayer.multiplayer_peer = _enet
		_lan_port_used = used
		set_status("Có người chơi trong mạng LAN đang vào phòng...", Level.WAIT)
	if _transport != "lan":
		return
	_lan.set_dest_address(ip, port)
	_lan.put_packet(JSON.stringify({"t": "a", "room": room_id, "session": session, "port": _lan_port_used}).to_utf8_buffer())



func _lan_on_answer(data: Dictionary, ip: String) -> void:
	if String(data.get("t", "")) != "a" or String(data.get("session", "")) != _session:
		return
	if _transport != "" or peer_id != 0:
		return
	if ip.begins_with("::ffff:"):
		ip = ip.substr(7)
	_enet = ENetMultiplayerPeer.new()
	if _enet.create_client(ip, int(data.get("port", 0))) != OK:
		_enet = null
		return
	_transport = "lan"
	_lan_t = 0.0
	multiplayer.multiplayer_peer = _enet
	set_status("Đã tìm thấy phòng [%s] trong mạng LAN, đang kết nối..." % room_id, Level.WAIT)


# ================================================================ sự kiện kết nối
func _on_peer_connected(id: int) -> void:
	if not is_online():
		return
	if peer_id != 0 and id != peer_id:
		return # phòng chỉ có 2 người
	peer_id = id
	_lan_close()
	if _transport != "relay":
		_close_signaling() # relay vẫn cần broker để chuyển dữ liệu
	var via: String = {"lan": "mạng LAN", "webrtc": "P2P", "relay": "máy chủ trung gian"}.get(_transport, _transport)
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
	if not is_client() or peer_id == 0:
		return
	peer_id = 0
	peer_left.emit()
	call_deferred("_host_gone")


func _on_connection_failed() -> void:
	# ENet LAN không nối được → quay sang đường Internet ngay
	if is_client() and _transport == "lan" and peer_id == 0:
		call_deferred("_reset_transport")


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


# ================================================================ nhiều broker MQTT
func _open_signaling(topics: PackedStringArray) -> void:
	_close_signaling()
	for cfg in _broker_cfgs:
		var b := Broker.new(cfg, _on_broker_message, _on_broker_ready)
		_brokers.append(b)
		b.start(topics)


func _close_signaling() -> void:
	for b in _brokers:
		b.stop()
	_brokers.clear()
	_seen_mids.clear()


func _ready_brokers() -> Array:
	return _brokers.filter(func(b): return b.mqtt_ok)


func _on_broker_ready(b) -> void:
	# broker vừa nối xong: người vào phòng gửi yêu cầu ngay qua broker này, không chờ nhịp lặp
	if is_client() and peer_id == 0 and _transport != "lan" and (_join_t >= LAN_GRACE_SEC or not has_lan()):
		b.publish(_sig_out, JSON.stringify({"type": "join_request", "session": _session,
			"webrtc": has_webrtc(), "mid": _new_mid()}).to_utf8_buffer())


func _on_broker_message(topic: String, payload: PackedByteArray) -> void:
	if topic == _relay_in:
		if _relay != null:
			_relay.receive(payload)
		return
	if topic.contains("/r/"):
		return # relay của phiên khác
	var parsed = JSON.parse_string(payload.get_string_from_utf8())
	if typeof(parsed) == TYPE_DICTIONARY:
		_on_signal_received(parsed)


func _publish_json(topic: String, data: Dictionary) -> void:
	var bytes := JSON.stringify(data).to_utf8_buffer()
	for b in _ready_brokers():
		b.publish(topic, bytes)


func _new_mid() -> String:
	return "%08x%04x" % [randi(), randi() & 0xffff]


# ================================================================================================
## Một kết nối MQTT 3.1.1 qua WebSocket, tự nối lại khi rớt.
class Broker extends RefCounted:
	const KEEPALIVE := 30
	const PING_SEC := 10.0
	const DEAD_SEC := 25.0

	var url := ""
	var user := ""
	var password := ""
	var mqtt_ok := false
	var connect_ms := 999999       # thời gian nối tới khi nhận CONNACK (xếp hạng broker)
	var age := 0.0                 # tổng thời gian đã thử
	var _ws: WebSocketPeer
	var _active := false
	var _sent_connect := false
	var _rx := PackedByteArray()
	var _topics := PackedStringArray()
	var _started := 0
	var _retry_in := 0.0
	var _backoff := 1.0
	var _idle := 0.0
	var _ping_in := PING_SEC
	var _on_message: Callable
	var _on_ready: Callable

	func _init(cfg: Dictionary, on_message: Callable, on_ready: Callable) -> void:
		url = String(cfg.get("url", ""))
		user = String(cfg.get("user", ""))
		password = String(cfg.get("pass", ""))
		_on_message = on_message
		_on_ready = on_ready

	func start(topics: PackedStringArray) -> void:
		_topics = topics
		_active = true
		_open()

	func stop() -> void:
		_active = false
		if _ws != null:
			if mqtt_ok:
				_send(0xE0, PackedByteArray()) # DISCONNECT
			_ws.close()
		_ws = null
		mqtt_ok = false

	func _open() -> void:
		_ws = WebSocketPeer.new()
		_ws.supported_protocols = PackedStringArray(["mqtt"])
		mqtt_ok = false
		_sent_connect = false
		_rx.clear()
		_idle = 0.0
		_ping_in = PING_SEC
		_started = Time.get_ticks_msec()
		if _ws.connect_to_url(url) != OK:
			_ws = null
			_retry_in = _backoff

	func _drop() -> void:
		if _ws != null:
			_ws.close()
		_ws = null
		mqtt_ok = false
		_retry_in = _backoff
		_backoff = minf(_backoff * 2.0, 8.0)

	func poll(delta: float) -> void:
		if not _active:
			return
		age += delta
		if _ws == null:
			_retry_in -= delta
			if _retry_in <= 0.0:
				_open()
			return
		_ws.poll()
		match _ws.get_ready_state():
			WebSocketPeer.STATE_OPEN:
				if not _sent_connect:
					_sent_connect = true
					_send_connect()
				while _ws != null and _ws.get_available_packet_count() > 0:
					_rx.append_array(_ws.get_packet())
					_idle = 0.0
				_drain()
				if _ws == null or not _active:
					return
				_idle += delta
				_ping_in -= delta
				if mqtt_ok and _ping_in <= 0.0:
					_ping_in = PING_SEC
					_send(0xC0, PackedByteArray()) # PINGREQ
				if _idle > DEAD_SEC or (not mqtt_ok and _idle > 10.0):
					_drop() # kết nối "chết ngầm": nối lại
			WebSocketPeer.STATE_CLOSING:
				mqtt_ok = false
			WebSocketPeer.STATE_CONNECTING:
				_idle += delta
				if _idle > 10.0:
					_drop() # bắt tay TLS/WebSocket treo
			WebSocketPeer.STATE_CLOSED:
				_drop()

	func subscribe(topics: PackedStringArray) -> void:
		if not mqtt_ok or topics.is_empty():
			return
		var payload := PackedByteArray([0x00, 0x01])
		for t in topics:
			payload.append_array(_str(t))
			payload.append(0x00)
		_send(0x82, payload)

	func publish(topic: String, data: PackedByteArray) -> void:
		if not mqtt_ok or _ws == null:
			return
		var payload := _str(topic)
		payload.append_array(data)
		_send(0x30, payload)

	func _send_connect() -> void:
		var flags := 0x02 # clean session
		if user != "":
			flags |= 0x80
		if password != "":
			flags |= 0x40
		var payload := _str("MQTT")
		payload.append_array(PackedByteArray([0x04, flags, 0x00, KEEPALIVE]))
		payload.append_array(_str("sat_%08x%04x" % [randi(), randi() & 0xffff]))
		if user != "":
			payload.append_array(_str(user))
		if password != "":
			payload.append_array(_str(password))
		_send(0x10, payload)

	func _send(header: int, payload: PackedByteArray) -> void:
		if _ws == null or _ws.get_ready_state() != WebSocketPeer.STATE_OPEN:
			return # đang đóng / đã đóng: bỏ qua, broker sẽ tự nối lại
		var packet := PackedByteArray([header])
		var rem := payload.size()
		while true:
			var b := rem & 127
			rem >>= 7
			if rem > 0:
				b |= 128
			packet.append(b)
			if rem <= 0:
				break
		packet.append_array(payload)
		_ws.send(packet)

	func _str(s: String) -> PackedByteArray:
		var b := s.to_utf8_buffer()
		var out := PackedByteArray([(b.size() >> 8) & 0xFF, b.size() & 0xFF])
		out.append_array(b)
		return out

	## Tách từng gói MQTT hoàn chỉnh khỏi bộ đệm (một khung WebSocket có thể chứa nhiều gói,
	## hoặc một gói bị chia ra nhiều khung).
	func _drain() -> void:
		while _ws != null and _rx.size() >= 2:
			var mult := 1
			var length := 0
			var idx := 1
			var ok := false
			while idx < _rx.size() and idx <= 4:
				var byte := _rx[idx]
				length += (byte & 127) * mult
				mult *= 128
				idx += 1
				if (byte & 128) == 0:
					ok = true
					break
			if not ok:
				return
			var total := idx + length
			if _rx.size() < total:
				return
			var packet := _rx.slice(0, total)
			_rx = _rx.slice(total)
			var kind := packet[0] & 0xF0
			if kind == 0x20: # CONNACK
				if packet.size() >= 4 and packet[3] != 0:
					_drop() # broker từ chối (sai tài khoản...): thử lại sau
					return
				mqtt_ok = true
				_backoff = 1.0
				connect_ms = Time.get_ticks_msec() - _started
				subscribe(_topics)
				_on_ready.call(self)
			elif kind == 0x30: # PUBLISH
				var qos := (packet[0] >> 1) & 0x03
				if idx + 1 >= packet.size():
					continue
				var tlen := (packet[idx] << 8) | packet[idx + 1]
				var topic := packet.slice(idx + 2, idx + 2 + tlen).get_string_from_utf8()
				var p := idx + 2 + tlen + (2 if qos > 0 else 0)
				_on_message.call(topic, packet.slice(p))
				if not _active:
					return


# ================================================================================================
## MultiplayerPeer chuyển dữ liệu game qua broker MQTT (dùng khi không nối P2P được).
## Gói tin được gom lại và gửi ~30 lần/giây; có số thứ tự để loại tin trùng và giữ đúng thứ tự.
class RelayPeer extends MultiplayerPeerExtension:
	const FLUSH_MS := 33
	const HELLO_MS := 250
	const KEEPALIVE_MS := 1000
	const TIMEOUT_MS := 8000
	const GAP_WAIT_MS := 400

	var _uid := 1
	var _other := 2
	var _send: Callable
	var _status := MultiplayerPeer.CONNECTION_CONNECTING
	var _target := 0
	var _mode := MultiplayerPeer.TRANSFER_MODE_RELIABLE
	var _channel := 0
	var _refuse := false
	var _inbox: Array = []         # [data, channel, mode]
	var _outbox: Array = []
	var _out_seq := 0
	var _in_next := -1
	var _hold := {}                # seq -> [ms, entries]
	var _heard := false
	var _announce := false
	var _gone := false
	var _last_rx := 0
	var _last_tx := 0

	func _init(server: bool, send: Callable) -> void:
		_uid = 1 if server else 2
		_other = 2 if server else 1
		_send = send
		if server:
			_status = MultiplayerPeer.CONNECTION_CONNECTED

	## Network gọi khi broker nhận được một khung dữ liệu relay.
	func receive(frame: PackedByteArray) -> void:
		if frame.size() < 8 or frame[0] != 0x53:
			return
		var buf := StreamPeerBuffer.new()
		buf.data_array = frame
		buf.seek(1)
		var flags := buf.get_u8()
		var seq := buf.get_u32()
		var n := buf.get_u16()
		if flags & 1:
			_gone = true # bên kia chủ động ngắt
			return
		var entries: Array = []
		for i in n:
			var ch := buf.get_u8()
			var md := buf.get_u8()
			var size := buf.get_u32()
			var got: Array = buf.get_data(size)
			if got[0] != OK:
				return
			entries.append([got[1], ch, md])
		_last_rx = Time.get_ticks_msec()
		if not _heard:
			_heard = true
			_announce = true
			_in_next = seq
		if seq < _in_next or _hold.has(seq):
			return # tin trùng (tới từ broker thứ hai)
		_hold[seq] = [_last_rx, entries]
		_deliver()

	func _deliver() -> void:
		while true:
			if _hold.has(_in_next):
				_inbox.append_array(_hold[_in_next][1])
				_hold.erase(_in_next)
				_in_next += 1
				continue
			if _hold.is_empty():
				return
			# có khoảng trống quá lâu (cả hai broker đều làm rơi) → bỏ qua chỗ trống
			var oldest: int = _hold.keys().min()
			if Time.get_ticks_msec() - _hold[oldest][0] < GAP_WAIT_MS:
				return
			_in_next = oldest

	func _flush(force: bool, flags: int = 0) -> void:
		var now := Time.get_ticks_msec()
		var due := now - _last_tx
		if not force:
			if _outbox.is_empty():
				if due < (KEEPALIVE_MS if _heard else HELLO_MS):
					return
			elif due < FLUSH_MS:
				return
		_out_seq += 1
		var buf := StreamPeerBuffer.new()
		buf.put_u8(0x53)
		buf.put_u8(flags)
		buf.put_u32(_out_seq)
		buf.put_u16(_outbox.size())
		for e in _outbox:
			buf.put_u8(e[1])
			buf.put_u8(e[2])
			buf.put_u32(e[0].size())
			buf.put_data(e[0])
		_outbox.clear()
		_last_tx = now
		_send.call(buf.data_array)

	func _poll() -> void:
		if _status == MultiplayerPeer.CONNECTION_DISCONNECTED:
			return
		_deliver()
		if _announce:
			_announce = false
			_status = MultiplayerPeer.CONNECTION_CONNECTED
			peer_connected.emit(_other)
		if _heard and (_gone or Time.get_ticks_msec() - _last_rx > TIMEOUT_MS):
			_heard = false
			_inbox.clear()
			if _uid == 1:
				peer_disconnected.emit(_other)
			else:
				_status = MultiplayerPeer.CONNECTION_DISCONNECTED
				peer_disconnected.emit(_other)
			return
		_flush(false)

	func _close() -> void:
		if _status != MultiplayerPeer.CONNECTION_DISCONNECTED:
			_outbox.clear()
			_flush(true, 1) # báo bên kia: đã ngắt
		_status = MultiplayerPeer.CONNECTION_DISCONNECTED
		_inbox.clear()

	func _disconnect_peer(p_peer: int, _force: bool) -> void:
		if p_peer == _other:
			_close()

	func _put_packet_script(buffer: PackedByteArray) -> Error:
		if _status == MultiplayerPeer.CONNECTION_DISCONNECTED:
			return ERR_UNCONFIGURED
		if _target == _uid or _target == -_other:
			return OK
		_outbox.append([buffer, _channel, _mode])
		return OK

	func _get_packet_script() -> PackedByteArray:
		if _inbox.is_empty():
			return PackedByteArray()
		return _inbox.pop_front()[0]

	func _get_available_packet_count() -> int:
		return _inbox.size()

	func _get_max_packet_size() -> int:
		return 1 << 20

	func _get_packet_channel() -> int:
		return _inbox[0][1] if not _inbox.is_empty() else 0

	func _get_packet_mode() -> MultiplayerPeer.TransferMode:
		return _inbox[0][2] if not _inbox.is_empty() else MultiplayerPeer.TRANSFER_MODE_RELIABLE

	func _get_packet_peer() -> int:
		return _other

	func _set_transfer_channel(p_channel: int) -> void:
		_channel = p_channel

	func _get_transfer_channel() -> int:
		return _channel

	func _set_transfer_mode(p_mode: MultiplayerPeer.TransferMode) -> void:
		_mode = p_mode

	func _get_transfer_mode() -> MultiplayerPeer.TransferMode:
		return _mode

	func _set_target_peer(p_peer: int) -> void:
		_target = p_peer

	func _is_server() -> bool:
		return _uid == 1

	func _get_unique_id() -> int:
		return _uid

	func _get_connection_status() -> MultiplayerPeer.ConnectionStatus:
		return _status

	func _set_refuse_new_connections(p_enable: bool) -> void:
		_refuse = p_enable

	func _is_refusing_new_connections() -> bool:
		return _refuse

	func _is_server_relay_supported() -> bool:
		return false
