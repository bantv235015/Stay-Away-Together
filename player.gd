extends CharacterBody2D

const SPEED: float = 300.0

var host_input: Vector2 = Vector2.ZERO
var client_input: Vector2 = Vector2.ZERO
var target_position: Vector2 = Vector2.ZERO

func _ready() -> void:
	target_position = global_position

func _physics_process(delta: float) -> void:
	var local_input := Input.get_vector("ui_left", "ui_right", "ui_up", "ui_down")
	
	# Chỉ chạy đồng bộ mạng khi ĐÃ CÓ người chơi thứ 2 kết nối thành công
	if not multiplayer.has_multiplayer_peer() or multiplayer.get_peers().is_empty():
		velocity = local_input * SPEED
		move_and_slide()
		target_position = global_position
		return

	if multiplayer.is_server(): # Máy Host (ID = 1)
		host_input = local_input
		var combined_input := (host_input + client_input).limit_length(1.0)
		
		velocity = combined_input * SPEED
		move_and_slide()
		
		sync_state.rpc(global_position, velocity)
	else: # Máy Client
		if multiplayer.get_peers().has(1):
			send_client_input.rpc_id(1, local_input)
		global_position = global_position.lerp(target_position, 25.0 * delta)

@rpc("any_peer", "unreliable_ordered")
func send_client_input(input_vec: Vector2) -> void:
	if multiplayer.is_server():
		client_input = input_vec

@rpc("authority", "unreliable_ordered")
func sync_state(pos: Vector2, vel: Vector2) -> void:
	target_position = pos
	velocity = vel
