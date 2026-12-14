class_name SkillSlot
extends PanelContainer
## Một ô skill trên HUD: icon, phím bấm, tên, lớp phủ hồi chiêu dạng quạt và số giây còn lại.
## Đổi icon / phím / tên ngay trong Inspector của từng ô trong game.tscn.

@export var icon: Texture2D
@export var key_text := "E / 0"
@export var skill_name := "Kỹ năng"

@onready var icon_rect: TextureRect = %Icon
@onready var cooldown_bar: Range = %Cooldown
@onready var time_label: Label = %Time
@onready var key_label: Label = %Key
@onready var name_label: Label = %SkillName

var _was_ready := true


func _ready() -> void:
	if icon != null:
		icon_rect.texture = icon
	key_label.text = key_text
	name_label.text = skill_name
	set_state(0.0, 1.0, true)


## remaining/total: thời gian hồi còn lại / tổng. usable: điều kiện dùng skill đang thoả (vd. đang giữ bò).
func set_state(remaining: float, total: float, usable: bool) -> void:
	var cooling := remaining > 0.0
	cooldown_bar.value = clampf(remaining / total, 0.0, 1.0) if total > 0.0 else 0.0
	time_label.visible = cooling
	if cooling:
		time_label.text = ("%.1f" % remaining) if remaining < 1.0 else str(ceili(remaining))
	icon_rect.modulate = Color.WHITE if usable and not cooling else Color(1, 1, 1, 0.4)
	var now_ready := not cooling
	if now_ready and not _was_ready:
		_pop() # vừa hồi xong
	_was_ready = now_ready


func _pop() -> void:
	icon_rect.pivot_offset = icon_rect.size * 0.5
	var tw := create_tween()
	tw.tween_property(icon_rect, "scale", Vector2(1.25, 1.25), 0.08)
	tw.tween_property(icon_rect, "scale", Vector2.ONE, 0.15)
