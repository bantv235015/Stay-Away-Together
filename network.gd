extends Node

const BROKER_URL = "wss://broker.emqx.io:8084/mqtt"
const STUN_SERVER = "stun:stun.l.google.com:19302"

var rtc_mp := WebRTCMultiplayerPeer.new()
var peer_conn := WebRTCPeerConnection.new()
var ws := WebSocketPeer.new()

var is_host: bool = false
var room_id: String = ""
var mqtt_connected: bool = false
var sub_topic: String = ""
var pub_topic: String = ""

# Gọi hàm này khi bấm nút "Tạo Phòng" (Host) hoặc "Vào Phòng" (Join)
func start_p2p(room_code: String, host_mode: bool) -> void:
	room_id = room_code.strip_edges()
	is_host = host_mode
	
	# Phân luồng kênh tín hiệu: Host nghe từ Client, Client nghe từ Host
	if is_host:
		sub_topic = "godot_shared_p2p/" + room_id + "/to_host"
		pub_topic = "godot_shared_p2p/" + room_id + "/to_client"
	else:
		sub_topic = "godot_shared_p2p/" + room_id + "/to_client"
		pub_topic = "godot_shared_p2p/" + room_id + "/to_host"

	# 1. Khởi tạo WebRTCMultiplayerPeer (Host có ID = 1, Client có ID = 2)
	var my_id := 1 if is_host else 2
	var target_id := 2 if is_host else 1
	rtc_mp.create_mesh(my_id)
	multiplayer.multiplayer_peer = rtc_mp

	# 2. Cấu hình STUN server để xuyên NAT
	peer_conn.initialize({
		"iceServers": [{ "urls": [STUN_SERVER] }]
	})
	peer_conn.session_description_created.connect(_on_sdp_created)
	peer_conn.ice_candidate_created.connect(_on_ice_created)
	
	rtc_mp.add_peer(peer_conn, target_id)

	# 3. Kết nối tới Public MQTT Broker qua WSS để làm Signaling
	ws.supported_protocols = PackedStringArray(["mqtt"])
	ws.connect_to_url(BROKER_URL)
	print("Đang kết nối kênh tín hiệu...")

func _process(_delta: float) -> void:
	ws.poll()
	var state := ws.get_ready_state()
	
	if state == WebSocketPeer.STATE_OPEN:
		if not mqtt_connected:
			_send_mqtt_connect()
			mqtt_connected = true
			
		while ws.get_available_packet_count() > 0:
			_handle_mqtt_packet(ws.get_packet())

# --- XỬ LÝ TÍN HIỆU WEBRTC ---

func _on_sdp_created(type: String, sdp: String) -> void:
	peer_conn.set_local_description(type, sdp)
	_publish_signal({ "type": "sdp", "sdp_type": type, "sdp": sdp })

func _on_ice_created(media: String, index: int,ice_name: String) -> void:
	_publish_signal({ "type": "ice", "media": media, "index": index, "name": ice_name })

func _on_signal_received(data: Dictionary) -> void:
	var msg_type: String = data.get("type", "")
	if msg_type == "join_request" and is_host:
		print("Client đã vào phòng, đang tạo SDP Offer...")
		peer_conn.create_offer()
	elif msg_type == "sdp":
		peer_conn.set_remote_description(data["sdp_type"], data["sdp"])
	elif msg_type == "ice":
		peer_conn.add_ice_candidate(data["media"], int(data["index"]), data["name"])

# --- GIAO THỨC MQTT TỐI GIẢN QUA WEBSOCKET ---

func _send_mqtt_connect() -> void:
	var client_id := ("gd_" + str(randi())).to_utf8_buffer()
	var payload := PackedByteArray([0x00, 0x04]) + "MQTT".to_utf8_buffer()
	payload.append_array([0x04, 0x02, 0x00, 0x3C, 0x00, client_id.size()])
	payload.append_array(client_id)
	
	var packet := PackedByteArray([0x10]) + _encode_mqtt_len(payload.size()) + payload
	ws.send(packet)

func _subscribe_mqtt(topic: String) -> void:
	var t_buf := topic.to_utf8_buffer()
	var payload := PackedByteArray([0x00, 0x01, (t_buf.size() >> 8) & 0xFF, t_buf.size() & 0xFF])
	payload.append_array(t_buf)
	payload.append(0x00)
	
	var packet := PackedByteArray([0x82]) + _encode_mqtt_len(payload.size()) + payload
	ws.send(packet)

func _publish_signal(dict_data: Dictionary) -> void:
	var t_buf := pub_topic.to_utf8_buffer()
	var msg_buf := JSON.stringify(dict_data).to_utf8_buffer()
	var payload := PackedByteArray([(t_buf.size() >> 8) & 0xFF, t_buf.size() & 0xFF])
	payload.append_array(t_buf)
	payload.append_array(msg_buf)
	
	var packet := PackedByteArray([0x30]) + _encode_mqtt_len(payload.size()) + payload
	ws.send(packet)

func _handle_mqtt_packet(packet: PackedByteArray) -> void:
	if packet.is_empty():
		return
	var packet_type := packet[0] & 0xF0
	
	if packet_type == 0x20: # CONNACK (Đã kết nối Broker)
		_subscribe_mqtt(sub_topic)
		print("Đã vào kênh phòng: ", room_id)
		if not is_host:
			# Báo cho Host biết Client đã sẵn sàng nhận Offer
			_publish_signal({ "type": "join_request" })
			
	elif packet_type == 0x30: # PUBLISH (Nhận tin nhắn từ đối phương)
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
	while true:
		var b := length % 128
		length = int(length / 128)
		if length > 0:
			b = b | 128
		out.append(b)
		if length <= 0:
			break
	return out
