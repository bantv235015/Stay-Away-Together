extends RefCounted
## Tự kiểm tra: đọc cấu trúc các file .tscn (không cần chạy scene) và đối chiếu với
## những node mà code .gd cần. Dùng để phát hiện scene và code bị lệch phiên bản,
## ví dụ khi editor lưu đè một scene cũ lên file mới.
##
## menu.gd gọi run() khi mở game: nếu có lỗi, dòng trạng thái trong menu chuyển đỏ
## và cửa sổ Output liệt kê chính xác node nào thiếu trong file nào.
## Không dùng class_name để không phụ thuộc bộ nhớ đệm class của editor.

## scene → script gắn ở node gốc, và danh sách [đường dẫn node, kiểu tối thiểu, cần "Access as Unique Name"]
const REQUIREMENTS := {
	"res://game.tscn": {
		"script": "res://game.gd",
		"nodes": [
			["Arena", "ColorRect", false],
			["Camera", "Camera2D", false],
			["Effects", "Node2D", false],
			["Bulls", "Node2D", false],
			["Bullets", "Node2D", false],
			["Cowboys", "Node2D", false],
			["Cowboys/Cowboy1", "res://cowboy.tscn", false],
			["Cowboys/Cowboy2", "res://cowboy.tscn", false],
			["Cowboys/Cowboy3", "res://cowboy.tscn", false],
			["Cowboys/Cowboy4", "res://cowboy.tscn", false],
			["HUD/TopBar/Slot1", "Label", true],
			["HUD/TopBar/Slot2", "Label", true],
			["HUD/TopBar/Slot3", "Label", true],
			["HUD/TopBar/Slot4", "Label", true],
			["HUD/InfoLabel", "Label", true],
			["HUD/Warnings", "Node2D", true],
			["HUD/PowerPanel", "Control", true],
			["HUD/PowerPanel/VBox/PowerBar", "Range", true],
			["HUD/SkillBar/SkillDash", "res://skill_slot.tscn", true],
			["HUD/SkillBar/SkillGrow", "res://skill_slot.tscn", true],
			["HUD/SkillBar/SkillShoot", "res://skill_slot.tscn", true],
			["HUD/ResultPanel", "Control", true],
			["HUD/ResultPanel/Center/VBox/ResultTitle", "Label", true],
			["HUD/ResultPanel/Center/VBox/ResultDetail", "Label", true],
			["HUD/ResultPanel/Center/VBox/ResultHint", "Label", true],
		],
	},
	"res://cowboy.tscn": {
		"script": "res://cowboy.gd",
		"nodes": [
			["AnimatedSprite2D", "AnimatedSprite2D", false],
			["Gun", "Node2D", false],
			["Gun/Flash", "CanvasItem", false],
			["CollisionShape2D", "CollisionShape2D", false],
			["Hurtbox", "Area2D", false],
			["Hurtbox/CollisionShape2D", "CollisionShape2D", false],
			["Rope", "Line2D", false],
			["Loop", "Line2D", false],
			["ChargeBar", "Range", false],
			["TiedMark", "Node2D", false],
			["TiedLabel", "Label", false],
			["NameLabel", "Label", false],
		],
	},
	"res://bull.tscn": {
		"script": "res://bull.gd",
		"nodes": [
			["Head", "Area2D", false],
			["Head/CollisionShape2D", "CollisionShape2D", false],
			["HeldRing", "Line2D", false],
		],
	},
	"res://bullet.tscn": {
		"script": "res://bullet.gd",
		"nodes": [],
	},
	"res://skill_slot.tscn": {
		"script": "res://skill_slot.gd",
		"nodes": [
			["VBox/IconBox/Icon", "TextureRect", true],
			["VBox/IconBox/Cooldown", "Range", true],
			["VBox/IconBox/Time", "Label", true],
			["VBox/Key", "Label", true],
			["VBox/SkillName", "Label", true],
		],
	},
	"res://fx/blood_burst.tscn": {"script": "res://fx/fx_burst.gd", "nodes": []},
	"res://fx/dust_puff.tscn": {"script": "res://fx/fx_burst.gd", "nodes": []},
	"res://fx/spark_burst.tscn": {"script": "res://fx/fx_burst.gd", "nodes": []},
	"res://edge_warning.tscn": {
		"script": "res://edge_warning.gd",
		"nodes": [
			["Arrow", "Node2D", false],
		],
	},
}

## File của các phiên bản game trước, không còn dùng; để lại có thể gây lỗi lẫn lộn.
const OBSOLETE_FILES := [
	"res://player.gd", "res://player.tscn", "res://obstacle.gd", "res://obstacle.tscn",
	"res://vision_cone.gd", "res://vision_cone.gdshader", "res://game_over.gd",
]


## Trả về danh sách lỗi (rỗng = mọi scene khớp với code).
static func run() -> PackedStringArray:
	var problems := PackedStringArray()
	for scene_path in REQUIREMENTS:
		problems.append_array(_check_scene(scene_path, REQUIREMENTS[scene_path]))
	for path in OBSOLETE_FILES:
		if FileAccess.file_exists(path):
			problems.append("%s là file của phiên bản cũ, không còn dùng: hãy xoá đi." % path)
	return problems


static func _check_scene(scene_path: String, req: Dictionary) -> PackedStringArray:
	var problems := PackedStringArray()
	if not ResourceLoader.exists(scene_path):
		problems.append("Thiếu file %s." % scene_path)
		return problems
	var packed := load(scene_path) as PackedScene
	if packed == null:
		problems.append("Không mở được %s (file hỏng hoặc sai định dạng)." % scene_path)
		return problems
	var state := packed.get_state()
	var found := {} # đường dẫn → {type, scene, unique, script}
	for i in state.get_node_count():
		var path := str(state.get_node_path(i)).trim_prefix("./")
		var info := {"type": state.get_node_type(i), "scene": "", "unique": false, "script": ""}
		var inst := state.get_node_instance(i)
		if inst != null:
			info["scene"] = inst.resource_path
		for j in state.get_node_property_count(i):
			var prop := state.get_node_property_name(i, j)
			var value: Variant = state.get_node_property_value(i, j)
			if prop == &"unique_name_in_owner":
				info["unique"] = bool(value)
			elif prop == &"script" and value is Script:
				info["script"] = (value as Script).resource_path
		found[path] = info

	var root_script: String = found.get(".", {}).get("script", "")
	if root_script != req["script"]:
		problems.append("%s: node gốc phải gắn script %s (đang là \"%s\")." % [scene_path, req["script"], root_script])

	for entry in req["nodes"]:
		var path: String = entry[0]
		var want: String = entry[1]
		var need_unique: bool = entry[2]
		if not found.has(path):
			problems.append("%s: thiếu node %s (%s)." % [scene_path, path, want.get_file() if want.begins_with("res://") else want])
			continue
		var info: Dictionary = found[path]
		if want.begins_with("res://"):
			if info["scene"] != want:
				problems.append("%s: node %s phải là bản sao (instance) của %s." % [scene_path, path, want])
		elif info["type"] != "" and not ClassDB.is_parent_class(info["type"], want):
			problems.append("%s: node %s phải là %s (đang là %s)." % [scene_path, path, want, info["type"]])
		if need_unique and not info["unique"]:
			problems.append("%s: node %s cần bật \"Access as Unique Name\" (chuột phải node → %%)." % [scene_path, path])
	return problems
