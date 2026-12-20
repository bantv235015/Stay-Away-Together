class_name ResultScreen
extends Control
## Bảng kết quả cuối trận (bố cục trong game.tscn → HUD/ResultPanel).

const MENU_SCENE_PATH := "res://menu.tscn"
const WIN_COLOR := Color(1, 0.85, 0.3)
const LOSE_COLOR := Color(1, 0.4, 0.45)

## Số giây chờ trước khi về phòng chờ.
@export var return_delay := 4

@onready var title_label: Label = %ResultTitle
@onready var detail_label: Label = %ResultDetail
@onready var hint_label: Label = %ResultHint


func show_result(title: String, detail: String, won: bool) -> void:
	title_label.text = title
	title_label.modulate = WIN_COLOR if won else LOSE_COLOR
	detail_label.text = detail
	Sfx.play("win" if won else "lose")
	modulate.a = 0.0
	visible = true
	create_tween().tween_property(self, "modulate:a", 1.0, 0.4)
	for i in range(return_delay, 0, -1):
		hint_label.text = "Quay về phòng chờ sau %d giây..." % i
		await get_tree().create_timer(1.0).timeout
		if not is_inside_tree():
			return
	get_tree().change_scene_to_file(MENU_SCENE_PATH)
