class_name PlayerCard
extends PanelContainer
## Thẻ profile trong lobby. Bố cục nằm trong player_card.tscn;
## script chỉ đổ dữ liệu vào các node có sẵn.

## Phát ra khi người chơi sửa xong tên của chính mình.
signal name_changed(new_name: String)

@onready var avatar: TextureRect = %Avatar
@onready var name_edit: LineEdit = %NameEdit
@onready var role_label: Label = %RoleLabel
@onready var status_label: Label = %StatusLabel

var _empty_tint := Color("c8d0da00")


func _ready() -> void:
	_empty_tint = avatar.self_modulate
	name_edit.text_submitted.connect(func(t: String) -> void:
		name_changed.emit(t)
		name_edit.release_focus())
	name_edit.focus_exited.connect(func() -> void:
		if name_edit.editable:
			name_changed.emit(name_edit.text))


## accent = màu avatar; để trống (Color(0,0,0,0)) nghĩa là ô trống.
func set_player(player_name: String, role: String, status: String, accent: Color, editable: bool) -> void:
	if not name_edit.has_focus():
		name_edit.text = player_name
	name_edit.editable = editable
	name_edit.flat = not editable # ô tên của mình có nền xám để biết là sửa được
	role_label.text = role
	status_label.text = status
	status_label.visible = status != ""
	avatar.self_modulate = _empty_tint if accent.a == 0.0 else accent
