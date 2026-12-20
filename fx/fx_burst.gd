extends Node2D
## Hiệu ứng hạt bắn một lần: bật mọi CPUParticles2D con, chờ hạt cuối biến mất rồi tự xoá.

func _ready() -> void:
	var longest := 0.0
	for child in get_children():
		var p := child as CPUParticles2D
		if p == null:
			continue
		p.one_shot = true
		p.emitting = true
		longest = maxf(longest, p.lifetime / maxf(p.speed_scale, 0.01))
	await get_tree().create_timer(longest + 0.2).timeout
	queue_free()
