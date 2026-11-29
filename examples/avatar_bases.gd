extends Node

## Avatar bases, offline: the look-v2 and bundle readers, resolution order (base, member, game, override),
## the fallback chain to no visual, the merged-mesh assembler on a procedural rig, the shared cache and its hard free,
## and a before/after count of per-part instancing against the merged mesh.
## godot --headless --path . res://examples/avatar_bases.tscn

const SECTIONS := 8
const CHECKS := 86
const BOTS := 32

const BONES := [
	["Hips", -1, Vector3(0, 1, 0)], ["Spine", 0, Vector3(0, 0.2, 0)], ["Chest", 1, Vector3(0, 0.2, 0)],
	["UpperChest", 2, Vector3(0, 0.15, 0)], ["Neck", 3, Vector3(0, 0.15, 0)], ["Head", 4, Vector3(0, 0.1, 0)],
	["RightShoulder", 3, Vector3(-0.2, 0.1, 0)], ["RightHand", 6, Vector3(-0.5, 0, 0)], ["LeftHand", 3, Vector3(0.6, 0.1, 0)],
]

var _entered := 0
var _completed := 0
var _passed := 0
var _failed := 0
var _loads: Array[String] = []
var _mats := {}


func _ready() -> void:
	GSLog.set_level(GSLog.Level.FATAL)
	_run.call_deferred()


func _run() -> void:
	print("gs-user-avatar bases self-test")
	_test_look()
	_test_bundle()
	_test_v2()
	_test_resolve()
	_test_fallback()
	_test_merge()
	_test_cache()
	_test_bench()
	_check(_completed == _entered and _entered == SECTIONS, "every section ran (%d of %d)" % [_completed, SECTIONS])
	_check(_passed + _failed + 1 == CHECKS, "every check ran (%d of %d)" % [_passed + _failed + 1, CHECKS])
	print("%d passed, %d failed" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 else 0)


func _section(title: String) -> void:
	_entered += 1
	print(title)


func _check(ok: bool, what: String, detail: String = "") -> void:
	if ok:
		_passed += 1
	else:
		_failed += 1
		printerr("  FAIL %s %s" % [what, detail])


func _test_look() -> void:
	_section("look v2")
	_check(GSAvatarLook.is_slug("kenney-man-2.v1") and not GSAvatarLook.is_slug("-x") and not GSAvatarLook.is_slug("Hat") and not GSAvatarLook.is_slug(""), "slugs are lower-case keys")
	var r := GSAvatarLook.from_dict({
		"baseKey": "kenney-man", "parts": {"hat": "cap"}, "colours": {"body": "#FF0000"},
		"decals": [{"slot": "body", "id": "star"}], "animSet": "swagger", "emotes": ["wave"],
	})
	_check(r.ok, "a full look reads", r.error.message if not r.ok else "")
	var look: GSAvatarLook = r.value
	_check(look.parts == {"hat": "cap"} and look.colours["body"] == Color8(255, 0, 0) and look.decals.size() == 1, "parts, colours and decals")
	_check(look.anim_set == "swagger" and look.emotes == PackedStringArray(["wave"]), "animSet and emotes")
	var again := GSAvatarLook.from_dict(look.to_dict())
	_check(again.ok and again.value.to_dict() == look.to_dict(), "to_dict reads back the same")
	_check(GSAvatarLook.from_dict(null).ok and GSAvatarLook.from_dict(null).value.is_empty(), "null is no look")
	_check(GSAvatarLook.from_dict({"parts": {"wings": "x"}}).error.code == GSError.CODE_PARSE, "an unknown part slot is refused")
	_check(not GSAvatarLook.from_dict({"colours": {"body": "red"}}).ok, "a colour must be #rrggbb")
	_check(GSAvatarLook.from_dict({"format": "tmc-avatar-look/v9"}).error.code == GSError.CODE_VERSION, "another format is a version error")
	GSAvatarLook.max_entries = 2
	_check(not GSAvatarLook.from_dict({"emotes": ["aa", "bb", "cc"]}).ok, "over the entry cap is refused, not trimmed")
	GSAvatarLook.max_entries = 0
	var many: Array = []
	for i in GSAvatarLook.MAX_EMOTES:
		many.append("e%d" % i)
	_check(GSAvatarLook.from_dict({"emotes": many}).ok, "a cap of 0 is unlimited")
	GSAvatarLook.max_entries = 256
	_completed += 1


func _test_v2() -> void:
	_section("look v2, doc bundle and atlas")
	var r := GSAvatarLook.from_dict({"v": 2, "baseKey": "builtin:blocky", "parts": {"hat": "cap", "shirt": null}, "colours": {"skin": "#C08060"},
		"decals": [{"key": "freckles", "colour": "#112233"}], "animSet": null, "emotes": []})
	_check(r.ok and r.value.base_key == "builtin:blocky" and r.value.decals.size() == 1, "a v2 look reads", r.error.message if not r.ok else "")
	_check(GSAvatarLook.from_dict({"v": 3, "baseKey": "builtin:blocky"}).ok == false, "an unknown version is refused")
	var many := []
	for i in 9:
		many.append({"key": "d%d" % i})
	_check(not GSAvatarLook.from_dict({"v": 2, "baseKey": "builtin:blocky", "decals": many}).ok, "more than 8 decals is refused")
	_check(not GSAvatarLook.is_slug("a"), "a slug needs 2 characters")
	var b := GSAvatarBundle.from_dict({"format": "tmc-avatar-bundle/v1", "groups": [], "actions": [], "apps": [],
		"actionSets": [{"key": "std", "rigProfile": "humanoid-v1", "clips": {"idle": "idle-a", "walk": "walk-a"}}],
		"models": [
			{"key": "kenney-man", "role": "BASE", "rigProfile": "humanoid-v1", "slotPolicy": {"clothing": "allowed"}, "animSet": "std",
				"file": {"sha256": "aa", "size": 1, "url": "/c/aa"}},
			{"key": "figure-1", "role": "FIGURE", "rigProfile": "humanoid-v1", "file": {"sha256": "bb", "size": 1, "url": "/c/bb"}}],
		"parts": [{"key": "tee", "slot": "shirt", "mode": "TEXTURE_LAYER", "fitsProfiles": [], "file": {"sha256": "cc", "size": 1, "url": "/c/cc"}}]})
	_check(b.ok and b.value.bases.size() == 1 and b.value.figures_skipped == 1, "a doc bundle keeps BASE models and skips FIGURE", b.error.message if not b.ok else "")
	if b.ok:
		_check(b.value.base("kenney-man").anim_set.has("walk") and b.value.part("tee").is_layer(), "animSet key resolves to families; TEXTURE_LAYER reads")
	var skin := Image.create(2, 1, false, Image.FORMAT_RGBA8)
	skin.fill(Color(0.5, 0.5, 0.5, 1))
	var layer := Image.create(2, 1, false, Image.FORMAT_RGBA8)
	layer.set_pixel(0, 0, Color(1, 0, 0, 1))
	layer.set_pixel(1, 0, Color(0, 0, 0, 0))
	var out := GSAvatarAtlas.compose(skin, Color(1, 0, 0, 1), [{"image": layer, "tint": null}])
	_check(out != null and out.get_pixel(0, 0).is_equal_approx(Color(1, 0, 0, 1)), "an opaque layer pixel covers the skin")
	_check(out != null and out.get_pixel(1, 0).r > 0.45 and out.get_pixel(1, 0).g < 0.05, "a clear layer pixel leaves the tinted skin")
	_completed += 1


func _bundle_dict() -> Dictionary:
	var all_off := {}
	return {
		"format": GSAvatarBundle.FORMAT,
		"bases": [
			{
				"key": "kenney-man", "rigProfile": "humanoid-v1", "contentId": "base/rig", "sha256": "aa",
				"slots": {"head": "allowed", "hair": "forced", "accessories": "allowed", "clothing": "allowed", "body": "allowed",
					"makeup": "allowed", "animations": "allowed", "emotes": "allowed", "face": "off"},
				"defaultParts": {"hair": "short-hair", "face": "beard"}, "defaultColours": {"body": "#3366cc"},
				"animSet": ["idle", "walk", "run", "jump", "fall", "land", "death"], "animOverride": true,
			},
			{"key": "operator", "rigProfile": "humanoid-v1", "slots": all_off, "contentId": "base/rig", "animSet": ["idle"]},
		],
		"parts": [
			{"key": "short-hair", "slot": "hair", "fitsProfiles": ["humanoid-v1"], "contentId": "part/hat"},
			{"key": "long-hair", "slot": "hair", "fitsProfiles": ["humanoid-v1"], "contentId": "part/hat"},
			{"key": "beard", "slot": "face", "fitsProfiles": ["humanoid-v1"], "contentId": "part/hat"},
			{"key": "helmet", "slot": "head", "mode": "REPLACE", "replaces": ["head"], "fitsProfiles": ["humanoid-v1"], "contentId": "part/helmet"},
			{"key": "cap", "slot": "hat", "fitsProfiles": ["humanoid-v1"], "contentId": "part/hat", "offset": {"position": [0, 0.2, 0]}},
			{"key": "alien-hat", "slot": "hat", "fitsProfiles": ["alien"], "contentId": "part/hat"},
			{"key": "scoped", "slot": "hat", "fitsProfiles": ["humanoid-v1"], "appId": "other", "contentId": "part/hat"},
			{"key": "team-vest", "slot": "front", "fitsProfiles": ["humanoid-v1"], "contentId": "part/hat"},
			{"key": "missing", "slot": "shoulder", "fitsProfiles": ["humanoid-v1"], "contentId": "part/none"},
		],
	}


func _bundle() -> GSAvatarBundle:
	return GSAvatarBundle.from_dict(_bundle_dict()).value


func _test_bundle() -> void:
	_section("bases, parts and the bundle")
	var r := GSAvatarBundle.from_dict(_bundle_dict())
	_check(r.ok and r.value.bases.size() == 2 and r.value.parts.size() == 9, "a bundle reads", r.error.message if not r.ok else "")
	var b: GSAvatarBundle = r.value
	var man := b.base("kenney-man")
	_check(man.policy("face") == GSAvatarBase.OFF and man.policy("hair") == GSAvatarBase.FORCED and man.policy("skin") == GSAvatarBase.OFF, "an unlisted slot is off")
	_check(man.missing_families().is_empty() and b.base("operator").missing_families().size() == 6, "required clip families are checked")
	_check(b.part("cap").attach_bone() == "Head" and b.part("team-vest").attach_bone() == "UpperChest", "a part hangs on its slot's bone")
	_check(b.part("helmet").mode == GSAvatarBasePart.REPLACE and b.part("helmet").policy_slot() == "head", "REPLACE parts read")
	_check(GSAvatarBasePart.from_dict({"key": "xx", "slot": "head", "mode": "REPLACE", "fitsProfiles": ["aa"]}).error.code == GSError.CODE_INVALID, "REPLACE needs replaces")
	_check(GSAvatarBasePart.from_dict({"key": "xx", "slot": "hat"}).ok and GSAvatarBasePart.from_dict({"key": "xx", "slot": "hat"}).value.fits("any-rig"), "empty fitsProfiles fits any humanoid")
	_check(not GSAvatarBasePart.from_dict({"key": "xx", "slot": "hat", "bone": "LeftFoot", "fitsProfiles": ["aa"]}).ok, "a bone the slot does not allow is refused")
	_check(not GSAvatarBase.from_dict({"key": "x", "rigProfile": "r", "slots": {"hair": "maybe"}}).ok, "a slot policy must be allowed, forced or off")
	var dup := _bundle_dict()
	(dup["parts"] as Array).append((dup["parts"] as Array)[0])
	_check(GSAvatarBundle.from_dict(dup).error.code == GSError.CODE_CONFLICT, "a key listed twice conflicts")
	_check(GSAvatarBundle.from_dict({"format": "x"}).error.code == GSError.CODE_VERSION, "another bundle format is a version error")
	_check(GSAvatarBundle.from_dict({"format": GSAvatarBundle.FORMAT}).ok, "an empty bundle is legal")
	_completed += 1


func _look(d: Dictionary) -> GSAvatarLook:
	return GSAvatarLook.from_dict(d).value


func _keys(r: GSAvatarLookResolver.Resolved) -> Dictionary:
	return r.describe()["parts"]


func _test_resolve() -> void:
	_section("resolution order")
	var res := GSAvatarLookResolver.new(_bundle())
	var r := res.resolve(_look({"baseKey": "kenney-man"}))
	_check(r.ok and _keys(r.value) == {"hair": "short-hair"}, "base defaults; an off slot drops its default too", str(_keys(r.value)) if r.ok else r.error.message)
	_check(r.value.colours["body"] == Color8(0x33, 0x66, 0xcc), "default colours")
	r = res.resolve(_look({"baseKey": "kenney-man", "parts": {"hair": "long-hair", "hat": "cap"}, "colours": {"body": "#ff0000", "skin": "#00ff00"}}))
	_check(_keys(r.value) == {"hair": "short-hair", "hat": "cap"}, "a forced slot ignores the member; an allowed one takes it", str(_keys(r.value)))
	_check(r.value.colours["body"] == Color8(255, 0, 0) and not r.value.colours.has("skin"), "colours follow their slot's policy")
	r = res.resolve(_look({"baseKey": "kenney-man", "parts": {"hat": "alien-hat"}}))
	_check(not _keys(r.value).has("hat") and r.value.notes.size() > 0, "a part for another rig is dropped and noted")
	_check(not _keys(res.resolve(_look({"baseKey": "kenney-man", "parts": {"hat": "scoped"}})).value).has("hat"), "a part scoped to another app is dropped")
	_check(res.resolve(_look({"baseKey": "nope"})).error.code == GSError.CODE_INVALID, "an unknown base fails")
	var game := GSAvatarGamePolicy.new()
	game.forced_parts = {"front": "team-vest"}
	game.off_slots = PackedStringArray(["hat"])
	game.part_allowed = func(key: String) -> bool: return key != "long-hair"
	res = GSAvatarLookResolver.new(_bundle(), game)
	r = res.resolve(_look({"baseKey": "kenney-man", "parts": {"hat": "cap"}}))
	_check(_keys(r.value) == {"hair": "short-hair", "front": "team-vest"}, "game rules force and empty slots", str(_keys(r.value)))
	game.off_slots = PackedStringArray(["accessories"])
	_check(not _keys(res.resolve(_look({"baseKey": "kenney-man"})).value).has("front"), "a base slot switched off empties its part slots")
	var over := _look({"baseKey": "operator", "parts": {"head": "helmet"}, "colours": {"body": "#000000"}})
	r = res.resolve(_look({"baseKey": "kenney-man"}), over)
	_check(r.value.base.key == "operator" and _keys(r.value) == {"head": "helmet"} and r.value.colours["body"] == Color.BLACK, "the server override beats everything")
	game.allowed_bases = PackedStringArray(["operator"])
	_check(res.resolve(_look({"baseKey": "kenney-man"})).error.code == GSError.CODE_FORBIDDEN, "a base the game does not allow fails")
	game.allowed_bases = PackedStringArray()
	game.off_slots = PackedStringArray()
	game.max_parts = 1
	_check(res.resolve(_look({"baseKey": "kenney-man"})).error.code == GSError.CODE_QUOTA, "over the part cap fails loudly")
	game.max_parts = 0
	var swag := _look({"baseKey": "kenney-man", "animSet": "swagger"})
	_check(res.resolve(swag).value.anim_set == "", "the game must allow an animation override")
	game.anim_override = true
	_check(res.resolve(swag).value.anim_set == "swagger", "base and game allowing it, the member's clips play")
	_check(res.resolve(_look({"baseKey": "operator", "animSet": "swagger"})).value.anim_set == "", "a base that forbids it keeps its clips")
	var h1: String = res.resolve(swag).value.mesh_hash
	_check(h1 == res.resolve(_look({"baseKey": "kenney-man"})).value.mesh_hash, "clips do not change the mesh hash")
	_check(h1 != res.resolve(_look({"baseKey": "kenney-man", "colours": {"body": "#010203"}})).value.mesh_hash, "a colour does")
	_completed += 1


func _test_fallback() -> void:
	_section("fallback chain")
	var res := GSAvatarLookResolver.new(_bundle())
	var r := res.pick([[&"team", null], [&"member", {"baseKey": "nope"}], [&"default", {"baseKey": "kenney-man"}]])
	_check(r.visual and r.source == &"default" and r.base.key == "kenney-man", "the first look that resolves is worn", str(r.describe()))
	r = res.pick([[&"team", {"baseKey": "operator"}], [&"member", {"baseKey": "kenney-man"}]])
	_check(r.source == &"team" and r.base.key == "operator", "a bound team avatar beats the member's choice")
	r = res.pick([[&"member", "garbage"], [&"member", {"parts": {"hat": 5}}]])
	_check(not r.visual and r.source == GSAvatarLookResolver.SOURCE_NONE, "unreadable looks end in no visual")
	var empty := GSAvatarLookResolver.new()
	r = empty.pick([[&"member", {"baseKey": "kenney-man"}]])
	_check(not r.visual and r.base == null and r.parts.is_empty(), "zero content resolves to no visual")
	var fig := GSAvatarAssembler.new(GSAvatarMeshCache.new()).assemble(r)
	_check(fig != null and fig.has_meta(GSAvatarAssembler.NONE_META) and fig.get_child_count() == 0, "no visual is an empty figure")
	fig.free()
	var asm := GSAvatarAssembler.new(GSAvatarMeshCache.new())
	asm.scene_fn = func(_c: Dictionary, _k: String) -> GSResult: return GSResult.fail(GSError.CODE_NETWORK, "offline")
	fig = asm.assemble(res.pick([[&"member", {"baseKey": "kenney-man"}]]))
	_check(fig.has_meta(GSAvatarAssembler.NONE_META), "a failed fetch is no visual, not an error")
	fig.free()
	_completed += 1


# --- procedural content -------------------------------------------------------------------------

func _mat(n: String) -> StandardMaterial3D:
	if not _mats.has(n):
		var m := StandardMaterial3D.new()
		m.resource_name = n
		_mats[n] = m
	return _mats[n]


func _skeleton(order: Array) -> Skeleton3D:
	var s := Skeleton3D.new()
	s.name = "Skeleton3D"
	for i: int in order:
		s.add_bone(BONES[i][0])
	for k in order.size():
		var parent: int = BONES[order[k]][1]
		s.set_bone_parent(k, order.find(parent) if parent >= 0 else -1)
		s.set_bone_rest(k, Transform3D(Basis(), BONES[order[k]][2]))
	s.reset_bone_poses()
	return s


func _box(size: float, center: Vector3, bones: PackedInt32Array, mat: Material) -> ArrayMesh:
	var a := BoxMesh.new()
	a.size = Vector3.ONE * size
	var arrays := a.get_mesh_arrays()
	var v: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	for i in v.size():
		v[i] += center
	arrays[Mesh.ARRAY_VERTEX] = v
	if not bones.is_empty():
		var b := PackedInt32Array()
		var w := PackedFloat32Array()
		for i in v.size():
			b.append_array(bones)
			w.append_array(PackedFloat32Array([1, 0, 0, 0]))
		arrays[Mesh.ARRAY_BONES] = b
		arrays[Mesh.ARRAY_WEIGHTS] = w
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	m.surface_set_material(0, mat)
	return m


func _skinned(skel: Skeleton3D, node_name: String, bone: String, size: float, mat: Material) -> MeshInstance3D:
	var i := skel.find_bone(bone)
	var g := skel.get_bone_global_rest(i)
	var mi := MeshInstance3D.new()
	mi.name = node_name
	mi.mesh = _box(size, g.origin, PackedInt32Array([0, 0, 0, 0]), mat)
	var skin := Skin.new()
	skin.add_named_bind(bone, g.affine_inverse())
	mi.skin = skin
	skel.add_child(mi)
	mi.skeleton = NodePath("..")
	return mi


func _base_scene() -> Node3D:
	var root := Node3D.new()
	root.name = "Base"
	var skel := _skeleton([0, 1, 2, 3, 4, 5, 6, 7, 8])
	root.add_child(skel)
	_skinned(skel, "Body", "Spine", 0.5, _mat("body_mat"))
	_skinned(skel, "Head", "Head", 0.3, _mat("head_mat"))
	var mount := BoneAttachment3D.new()
	mount.bone_name = "Head"
	skel.add_child(mount)
	var ears := MeshInstance3D.new()
	ears.name = "Ears"
	ears.set_meta(GSAvatarAssembler.SLOT_META, "body")
	ears.mesh = _box(0.05, Vector3(0.2, 0, 0), PackedInt32Array(), _mat("body_mat"))
	mount.add_child(ears)
	return root


func _part_scene(key: String) -> Node3D:
	var root := Node3D.new()
	root.name = key
	if key == "part/helmet":
		var skel := _skeleton([5, 4, 3, 2, 1, 0])
		root.add_child(skel)
		_skinned(skel, "Helmet", "Head", 0.35, _mat("helmet_mat"))
	else:
		var mi := MeshInstance3D.new()
		mi.mesh = _box(0.1, Vector3.ZERO, PackedInt32Array(), _mat("hat_mat"))
		root.add_child(mi)
	return root


func _scene_fn(content: Dictionary, _key: String) -> GSResult:
	var id := str(content.get("contentId", ""))
	_loads.append(id)
	if id == "base/rig":
		return GSResult.success(_base_scene())
	if id.begins_with("part/") and id != "part/none":
		return GSResult.success(_part_scene(id))
	return GSResult.fail(GSError.CODE_NETWORK, "not cached")


func _assembler(cache: GSAvatarMeshCache) -> GSAvatarAssembler:
	var asm := GSAvatarAssembler.new(cache)
	asm.scene_fn = _scene_fn
	return asm


func _surface(mesh: ArrayMesh, mat_name: String) -> Array:
	for s in mesh.get_surface_count():
		if mesh.surface_get_material(s).resource_name == mat_name:
			return mesh.surface_get_arrays(s)
	return []


func _bind_name(skin: Skin, arrays: Array, vertex: int) -> String:
	var b: PackedInt32Array = arrays[Mesh.ARRAY_BONES]
	return String(skin.get_bind_name(b[vertex * 4]))


func _test_merge() -> void:
	_section("merging a look into one mesh")
	var res := GSAvatarLookResolver.new(_bundle())
	var asm := _assembler(GSAvatarMeshCache.new())
	var plain := asm.merge(res.resolve(_look({"baseKey": "kenney-man"})).value)
	_check(plain.ok, "the base merges", plain.error.message if not plain.ok else "")
	var mesh: ArrayMesh = plain.value["mesh"]
	# short-hair is a hat-shaped box on Head: body_mat, head_mat, hat_mat.
	_check(mesh.get_surface_count() == 3, "one surface per material", str(mesh.get_surface_count()))
	var skin: Skin = plain.value["skin"]
	_check((plain.value["bones"]["names"] as PackedStringArray).size() == 9, "the base skeleton is copied")
	var head := _surface(mesh, "head_mat")
	_check(not head.is_empty() and _bind_name(skin, head, 0) == "Head", "the base head stays skinned to Head")
	var body := _surface(mesh, "body_mat")
	_check(not body.is_empty() and (body[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() == 48, "the ears merge into the body surface", str((body[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()) if not body.is_empty() else "")
	var c: PackedColorArray = body[Mesh.ARRAY_COLOR]
	_check(c[0].is_equal_approx(Color8(0x33, 0x66, 0xcc)), "colours are baked into the vertices", str(c[0]))
	_check(skin.get_bind_count() >= 2 and skin.get_bind_count() <= 9, "binds are shared, not per mesh", str(skin.get_bind_count()))
	var look := _look({"baseKey": "kenney-man", "parts": {"head": "helmet", "hat": "cap", "shoulder": "missing"}})
	var r := asm.merge(res.resolve(look).value)
	_check(r.ok, "a REPLACE and ATTACH look merges", r.error.message if not r.ok else "")
	mesh = r.value["mesh"]
	skin = r.value["skin"]
	_check(_surface(mesh, "head_mat").is_empty(), "REPLACE hides the base mesh it replaces")
	var helmet := _surface(mesh, "helmet_mat")
	_check(not helmet.is_empty() and _bind_name(skin, helmet, 0) == "Head", "a REPLACE part is re-bound by bone name across bone orders")
	var hat := _surface(mesh, "hat_mat")
	var top := -INF
	for v: Vector3 in hat[Mesh.ARRAY_VERTEX]:
		top = maxf(top, v.y)
	# Head rests at y 1.8 in the skeleton; cap offset 0.2, box half-size 0.05.
	_check(is_equal_approx(snappedf(top, 0.001), 2.05), "an ATTACH part is baked at its bone and offset", str(top))
	_check(_bind_name(skin, hat, 0) == "Head", "an ATTACH part rides its bone")
	_check(Array(asm.notes).any(func(n: String) -> bool: return n.begins_with("missing")), "a part that fails to load is noted, the rest still merges")
	_check(mesh.surface_get_material(0) != _mat("body_mat") and (mesh.surface_get_material(0) as BaseMaterial3D).vertex_color_use_as_albedo, "materials are copied to take vertex colour")
	var decal := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	decal.fill(Color.RED)
	asm.decal_fn = func(_id: String) -> GSResult: return GSResult.success(decal)
	var painted := asm.merge(res.resolve(_look({"baseKey": "kenney-man", "decals": [{"slot": "body", "id": "star"}]})).value)
	var body_mat: BaseMaterial3D = null
	for s in (painted.value["mesh"] as ArrayMesh).get_surface_count():
		if painted.value["mesh"].surface_get_material(s).resource_name == "body_mat":
			body_mat = painted.value["mesh"].surface_get_material(s)
	_check(body_mat != null and body_mat.albedo_texture != null and body_mat.albedo_texture.get_image().get_pixel(1, 1).is_equal_approx(Color.RED), "a decal is painted into its slot's albedo")
	_check(_mat("body_mat").albedo_texture == null, "the source material is untouched")
	_completed += 1


func _test_cache() -> void:
	_section("the shared mesh cache")
	var cache := GSAvatarMeshCache.new()
	var asm := _assembler(cache)
	var res := GSAvatarLookResolver.new(_bundle())
	var look: GSAvatarLookResolver.Resolved = res.resolve(_look({"baseKey": "kenney-man", "parts": {"hat": "cap"}})).value
	_loads.clear()
	var figs: Array[Node3D] = []
	for i in BOTS:
		figs.append(asm.assemble(look))
	_check(cache.size() == 1 and cache.refs(look.mesh_hash) == BOTS, "%d bots share one cached mesh" % BOTS, str(cache.describe()))
	_check(_loads.size() == 3, "content loads once per look, not per figure", str(_loads))
	var mi: MeshInstance3D = figs[0].get_node("Skeleton3D/Mesh")
	var mi2: MeshInstance3D = figs[BOTS - 1].get_node("Skeleton3D/Mesh")
	_check(mi.mesh == mi2.mesh and mi.skin == mi2.skin, "figures share the mesh and skin")
	_check(figs[0].find_children("*", "MeshInstance3D", true, false).size() == 1, "a figure is one mesh instance")
	_check(str(figs[0].get_meta(GSAvatarAssembler.HASH_META)) == look.mesh_hash, "a figure carries its look hash")
	add_child(figs[0])
	var skel: Skeleton3D = figs[0].get_node("Skeleton3D")
	_check(skel.get_bone_count() == 9 and skel.find_bone("Head") == 5, "the figure has the base's skeleton")
	var watch: WeakRef = weakref(mi.mesh)
	mi = null
	mi2 = null
	figs[0].free()
	_check(cache.refs(look.mesh_hash) == BOTS - 1, "freeing a figure drops its reference")
	for i in range(1, BOTS):
		figs[i].free()
	figs.clear()
	_check(cache.size() == 0 and watch.get_ref() == null, "the last figure hard-frees the mesh")
	cache.max_looks = 1
	var a := asm.assemble(look)
	var other: GSAvatarLookResolver.Resolved = res.resolve(_look({"baseKey": "kenney-man"})).value
	var b := asm.assemble(other)
	_check(not a.has_meta(GSAvatarAssembler.NONE_META) and b.has_meta(GSAvatarAssembler.NONE_META), "over the look cap a figure goes without, loudly")
	a.free()
	b.free()
	_check(cache.size() == 0, "nothing leaks after the cap refusal")
	_check(GSAvatarMeshCache.shared() == GSAvatarMeshCache.shared() and GSAvatarAssembler.new().mesh_cache == GSAvatarMeshCache.shared(), "one shared cache per main loop by default")
	_completed += 1


func _count(root: Node) -> Vector2i:
	var mis := root.find_children("*", "MeshInstance3D", true, false)
	var surfaces := 0
	for m: MeshInstance3D in mis:
		surfaces += m.mesh.get_surface_count()
	return Vector2i(mis.size(), surfaces)


## Before: the base scene with each part hung on a bone (today's wearables). After: the merged, cached figure.
func _test_bench() -> void:
	_section("before and after, %d bots" % BOTS)
	var res := GSAvatarLookResolver.new(_bundle())
	var look: GSAvatarLookResolver.Resolved = res.resolve(_look({"baseKey": "kenney-man", "parts": {"hat": "cap", "head": "helmet"}})).value
	var t0 := Time.get_ticks_usec()
	var before: Array[Node3D] = []
	for i in BOTS:
		var fig: Node3D = _base_scene()
		var skel: Skeleton3D = fig.get_node("Skeleton3D")
		for slot: String in look.parts:
			var part: GSAvatarBasePart = look.parts[slot]
			if part.mode == GSAvatarBasePart.REPLACE:
				for h: String in part.replaces:
					var hidden: Node3D = skel.get_node_or_null(h.capitalize())
					if hidden != null:
						hidden.visible = false
			var mount := BoneAttachment3D.new()
			skel.add_child(mount)
			mount.bone_name = part.attach_bone()
			mount.add_child(_part_scene(part.content["contentId"]))
		before.append(fig)
	var before_us := Time.get_ticks_usec() - t0
	var cache := GSAvatarMeshCache.new()
	var asm := _assembler(cache)
	t0 = Time.get_ticks_usec()
	var first := asm.assemble(look)
	var miss_us := Time.get_ticks_usec() - t0
	t0 = Time.get_ticks_usec()
	var after: Array[Node3D] = [first]
	for i in BOTS - 1:
		after.append(asm.assemble(look))
	var hit_us := Time.get_ticks_usec() - t0
	var cb := _count(before[0])
	var ca := _count(after[0])
	print("  before: %d mesh instances, %d surfaces per figure; %.3f ms per figure" % [cb.x, cb.y, before_us / 1000.0 / BOTS])
	print("  after:  %d mesh instance, %d surfaces per figure; first %.3f ms, then %.3f ms per figure" % [ca.x, ca.y, miss_us / 1000.0, hit_us / 1000.0 / (BOTS - 1)])
	_check(ca.x == 1 and ca.x < cb.x, "the merged figure is one mesh instance (%d before)" % cb.x)
	_check(ca.y <= cb.y, "and no more surfaces (%d against %d)" % [ca.y, cb.y])
	for f in before:
		f.free()
	for f in after:
		f.free()
	_check(cache.size() == 0, "the bench frees what it built")
	_completed += 1
