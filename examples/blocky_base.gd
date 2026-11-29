extends Node

## Checks the TMC Blocky default base (assets/blocky): `godot --headless --path . res://examples/blocky_base.tscn`, non-zero on failure.
## The manifest's hashes match the files, every part GLB loads with the shared 7-bone skeleton, the rig carries the clips, and
## every slot/replaces/fitsProfiles entry is consistent with the one rig profile.

const ROOT := "res://assets/blocky/"
const BONES := ["root", "leg-left", "leg-right", "torso", "arm-left", "arm-right", "head"]

var _failed := 0
var _passed := 0


func _ready() -> void:
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
	else:
		_failed += 1
		printerr("FAIL: ", what)


func _load_glb(path: String) -> Node:
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	var bytes := FileAccess.get_file_as_bytes(path)
	if doc.append_from_buffer(bytes, "", state) != OK:
		return null
	return doc.generate_scene(state)



func _first_skeleton(n: Node) -> Skeleton3D:
	if n is Skeleton3D:
		return n as Skeleton3D
	for c in n.get_children():
		var s := _first_skeleton(c)
		if s != null:
			return s
	return null


func _first_player(n: Node) -> AnimationPlayer:
	if n is AnimationPlayer:
		return n as AnimationPlayer
	for c in n.get_children():
		var p := _first_player(c)
		if p != null:
			return p
	return null


func _run() -> void:
	var m: Variant = JSON.parse_string(FileAccess.get_file_as_string(ROOT + "manifest.json"))
	_check(m is Dictionary, "manifest parses")
	if not (m is Dictionary):
		get_tree().quit(1)
		return
	var man: Dictionary = m
	_check(man.get("format") == "tmc-avatar-bundle/v1", "bundle format")
	var base: Dictionary = (man["bases"] as Array)[0]
	var profile: String = base["rigProfile"]
	var parts: Array = man["parts"]
	var slots := {}
	for p: Dictionary in parts:
		slots[p["slot"]] = int(slots.get(p["slot"], 0)) + 1
		var f: Dictionary = p["file"]
		var path: String = ROOT + str(f["path"])
		_check(FileAccess.file_exists(path), "exists " + path)
		_check(FileAccess.get_sha256(path) == f["sha256"], "sha256 " + path)
		_check((p["fitsProfiles"] as Array).has(profile), "fits " + str(p["key"]))
		if path.ends_with(".glb"):
			var n := _load_glb(path)
			_check(n != null, "loads " + path)
			if n != null:
				var sk := _first_skeleton(n)
				_check(sk != null and sk.get_bone_count() == BONES.size(), "skeleton " + path)
				if sk != null:
					for b in BONES:
						_check(sk.find_bone(b) >= 0, "bone %s in %s" % [b, path])
				n.free()
	_check(int(slots.get("head", 0)) == 20, "20 heads")
	_check(int(slots.get("hair", 0)) == 20, "20 hair")
	_check(int(slots.get("body", 0)) == 3, "3 body parts")
	_check(int(slots.get("clothing", 0)) >= 5, "clothing layers")
	_check(int(slots.get("face_decal", 0)) >= 8, "face decals")
	var rig := _load_glb(ROOT + "rig/blocky_rig.glb")
	_check(rig != null, "rig loads")
	if rig != null:
		var ap: AnimationPlayer = _first_player(rig)
		_check(ap != null and ap.get_animation_list().size() >= 20, "rig carries the clips")
		rig.free()
	var atlas := Image.load_from_file(ProjectSettings.globalize_path(ROOT + "atlas/skin_base.png"))
	_check(atlas != null and atlas.get_width() == 1024, "atlas 1024")
	print("blocky_base: %d passed, %d failed" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 else 0)
