class_name Vfx
extends RefCounted
## Hiệu ứng hình ảnh dùng chung: bụi, máu, bóng mờ (afterimage).
## Hiệu ứng được thả vào node nằm trong nhóm "vfx_root" (node Effects trong game.tscn).

const BLOOD := preload("res://fx/blood_burst.tscn")
const DUST := preload("res://fx/dust_puff.tscn")
const SPARK := preload("res://fx/spark_burst.tscn")


static func root() -> Node:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return null
	var r := tree.get_first_node_in_group("vfx_root")
	return r if r != null else tree.current_scene


## Thả một hiệu ứng hạt (scene trong thư mục fx/) tại vị trí, quay theo hướng (nếu có).
static func burst(scene: PackedScene, at: Vector2, direction := Vector2.ZERO) -> Node2D:
	var parent := root()
	if parent == null:
		return null
	var fx := scene.instantiate() as Node2D
	parent.add_child(fx)
	fx.global_position = at
	if direction != Vector2.ZERO:
		fx.rotation = direction.angle()
	return fx


## Bóng mờ: chụp lại phần hình của source (Sprite2D / AnimatedSprite2D / Polygon2D đang hiện)
## đúng vị trí, khung hình hiện tại, rồi mờ dần. grow > 1: bóng nở to ra khi mờ đi.
static func ghost(source: Node2D, color: Color, duration := 0.25, grow := 1.0) -> void:
	var parent := root()
	if parent == null or not source.is_visible_in_tree():
		return
	var g := Node2D.new()
	g.top_level = true
	g.z_index = source.z_index - 1 if source.z_index > 0 else 0
	parent.add_child(g)
	g.global_transform = source.global_transform
	_copy_visuals(source, g, Transform2D.IDENTITY)
	if g.get_child_count() == 0:
		g.queue_free()
		return
	g.modulate = color
	var tw := g.create_tween().set_parallel()
	tw.tween_property(g, "modulate:a", 0.0, duration).set_ease(Tween.EASE_IN)
	if grow != 1.0:
		tw.tween_property(g, "scale", g.scale * grow, duration).set_ease(Tween.EASE_OUT).set_trans(Tween.TRANS_QUAD)
	tw.chain().tween_callback(g.queue_free)


static func _copy_visuals(node: Node2D, target: Node2D, xf: Transform2D) -> void:
	var copy: Node2D = null
	if node is AnimatedSprite2D:
		var a := node as AnimatedSprite2D
		var sp := Sprite2D.new()
		sp.texture = a.sprite_frames.get_frame_texture(a.animation, a.frame) if a.sprite_frames else null
		sp.flip_h = a.flip_h
		sp.flip_v = a.flip_v
		sp.offset = a.offset
		sp.centered = a.centered
		copy = sp
	elif node is Sprite2D or node is Polygon2D:
		copy = node.duplicate(0) as Node2D
		for sub in copy.get_children():
			sub.free()
		copy.set_script(null)
	if copy != null:
		copy.top_level = false
		copy.transform = xf
		copy.z_index = 0
		copy.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		copy.modulate = Color.WHITE
		copy.self_modulate = Color.WHITE
		target.add_child(copy)
	if node is Line2D:
		return
	for child in node.get_children():
		var c2 := child as Node2D
		if c2 == null or not c2.visible or c2.top_level:
			continue
		_copy_visuals(c2, target, xf * c2.transform)
