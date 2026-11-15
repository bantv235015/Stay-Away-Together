class_name GameOverScreen
extends Control
## Bảng kết quả cuối trận (bố cục trong game.tscn → HUD/GameOver).
## Thua: Player gọi show_lose() sau khi bị húc bay. Thắng: Game gọi show_win().

const MENU_SCENE_PATH := "res://menu.tscn"

## Số giây chờ trước khi về phòng chờ.
@export var return_delay := 3

@onready var lose_title: Label = %LoseTitle
@onready var win_title: Label = %WinTitle
@onready var score_label: Label = %ScoreLabel
@onready var hint_label: Label = %HintLabel


func _ready() -> void:
	visible = false


func show_lose(progress: float, time: float) -> void:
	lose_title.visible = true
	win_title.visible = false
	score_label.text = "Đã đi được %d%% quãng đường · %.1f giây" % [roundi(progress * 100.0), time]
	_appear_then_return()


func show_win(time: float) -> void:
	lose_title.visible = false
	win_title.visible = true
	score_label.text = "Về đích sau %.1f giây" % time
	_appear_then_return()


func _appear_then_return() -> void:
	if visible:
		return
	modulate.a = 0.0
	visible = true
	create_tween().tween_property(self, "modulate:a", 1.0, 0.4)
	for i in range(return_delay, 0, -1):
		hint_label.text = "Quay về phòng chờ sau %d giây..." % i
		await get_tree().create_timer(1.0).timeout
		if not is_inside_tree():
			return
	get_tree().change_scene_to_file(MENU_SCENE_PATH)
