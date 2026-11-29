class_name GSAvatarAssembler
extends RefCounted

## Builds a resolved look into one skinned mesh: the base's meshes (less those a REPLACE part hides), REPLACE parts
## re-bound to the base skeleton by bone name, ATTACH parts baked rigidly onto their bone. One surface per material,
## colours baked into vertex colour, decals painted into the albedo. Merged once per look hash into [GSAvatarMeshCache]
## and shared; the figure's subtree releases it when freed. Anything that cannot be built yields no visual, never an error.

const CHANNEL := "avatar.bases"
## Set on a figure that has no visual.
const NONE_META := &"gs_avatar_none"
## Set on every built figure: its look hash.
const HASH_META := &"gs_avatar_hash"
## A mesh node's slot, for REPLACE and colours; without it the node name, lower-cased, is the slot.
const SLOT_META := &"gs_slot"
## Base mesh slots whose UVs lie on the skin atlas and take the skin colour from it once layers are painted.
const SKIN_SLOTS: Array[String] = ["head", "body", "arms", "legs", "skin"]

## Where files come from: anything with [code]load_scene(content_id, sha256) -> GSResult[/code] (a [GSAvatarContentCache]).
var cache: Object = null
## Overrides [member cache]: [code]func(content: Dictionary, key: String) -> GSResult[/code] of a fresh [Node3D].
var scene_fn: Callable
## [code]func(decal_id: String) -> GSResult[/code] of an [Image] or [Texture2D]; unset leaves decals off.
var decal_fn: Callable
## Overrides [member cache] for PNG layers: [code]func(content: Dictionary, key: String) -> GSResult[/code] of an [Image] or [Texture2D].
var image_fn: Callable
var mesh_cache: GSAvatarMeshCache
## What the last merge dropped and why.
var notes: PackedStringArray = PackedStringArray()


## Hard-frees a look's mesh: drops the figure's cache reference as the figure is deleted.
class Release extends Node:
	var hash := ""
	var cache: GSAvatarMeshCache

	func _notification(what: int) -> void:
		if what == NOTIFICATION_PREDELETE and cache != null:
			cache.release(hash)
			cache = null


## One material's share of the merged mesh.
class Group extends RefCounted:
	var material: Material
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var tangents := PackedFloat32Array()
	var uvs := PackedVector2Array()
	var colors := PackedColorArray()
	var bones := PackedInt32Array()
	var weights := PackedFloat32Array()
	var indices := PackedInt32Array()

	func add(v: PackedVector3Array, n: PackedVector3Array, t: PackedFloat32Array, uv: PackedVector2Array,
			c: PackedColorArray, b: PackedInt32Array, w: PackedFloat32Array, idx: PackedInt32Array) -> void:
		var start := verts.size()
		verts.append_array(v)
		normals.append_array(n)
		tangents.append_array(t)
		uvs.append_array(uv)
		colors.append_array(c)
		bones.append_array(b)
		weights.append_array(w)
		for i in idx:
			indices.append(start + i)

	func arrays() -> Array:
		var a := []
		a.resize(Mesh.ARRAY_MAX)
		a[Mesh.ARRAY_VERTEX] = verts
		a[Mesh.ARRAY_NORMAL] = normals
		a[Mesh.ARRAY_TANGENT] = tangents
		a[Mesh.ARRAY_TEX_UV] = uvs
		a[Mesh.ARRAY_COLOR] = colors
		a[Mesh.ARRAY_BONES] = bones
		a[Mesh.ARRAY_WEIGHTS] = weights
		a[Mesh.ARRAY_INDEX] = indices
		return a


# Per merge.
var _names := PackedStringArray()
var _index := {}
var _rests: Array[Transform3D] = []
var _globals: Array[Transform3D] = []
var _skeleton: Skeleton3D = null
var _skin: Skin
var _bind_of := {}
var _groups := {}
var _copies := {}
var _slot_materials := {}
## Material to the vertex ranges it holds: [code][[start, count, slot]][/code], for [method _composite].
var _ranges := {}
var _default_material: StandardMaterial3D


func _init(p_mesh_cache: GSAvatarMeshCache = null) -> void:
	mesh_cache = p_mesh_cache if p_mesh_cache != null else GSAvatarMeshCache.shared()


## The figure for [param r]: [code]Avatar/Skeleton3D/Mesh[/code] sharing the cached mesh, or an empty [Node3D]
## tagged [constant NONE_META] when [param r] has no visual or cannot be built. Never null.
func assemble(r: GSAvatarLookResolver.Resolved) -> Node3D:
	if r == null or not r.visual:
		return none_node()
	var entry: Variant = mesh_cache.acquire(r.mesh_hash)
	if entry == null:
		var built := merge(r)
		if not built.ok:
			GSLog.warn(CHANNEL, "avatar %s not built (%s); the player has no visual" % [r.base.key, built.error.message])
			return none_node()
		var stored := mesh_cache.store(r.mesh_hash, built.value["mesh"], built.value["skin"], built.value["bones"])
		if not stored.ok:
			GSLog.warn(CHANNEL, "avatar %s not cached (%s); the player has no visual" % [r.base.key, stored.error.message])
			return none_node()
		entry = stored.value
	return _instance(entry, r.mesh_hash)


static func none_node() -> Node3D:
	var root := Node3D.new()
	root.name = "Avatar"
	root.set_meta(NONE_META, true)
	return root


## Merges [param r] without caching: [code]{mesh: ArrayMesh, skin: Skin, bones: {names, parents, rests}}[/code].
func merge(r: GSAvatarLookResolver.Resolved) -> GSResult:
	notes = PackedStringArray()
	_reset()
	var loaded := _load(r.base.content, r.base.key)
	if not loaded.ok:
		return loaded
	var base_root: Node3D = loaded.value
	var bones := _read_skeleton(base_root)
	var hidden := {}
	for slot: String in r.parts:
		var part: GSAvatarBasePart = r.parts[slot]
		if part.mode == GSAvatarBasePart.REPLACE:
			for h: String in part.replaces:
				hidden[h] = true
	for mi: MeshInstance3D in _meshes(base_root):
		var slot := _slot_of(mi, "")
		if hidden.has(slot):
			continue
		_add_instance(mi, base_root, slot, r.colours, -1)
	var slots: Array = r.parts.keys()
	slots.sort()
	var layers: Array[GSAvatarBasePart] = []
	for slot: String in slots:
		var part: GSAvatarBasePart = r.parts[slot]
		if part.is_layer():
			layers.append(part)
		else:
			_add_part(part, r.colours)
	# Freed only now: parts resolve their bones through the base's skeleton (a freed one reads as null).
	_skeleton = null
	base_root.free()
	_composite(r, layers)
	for d: Dictionary in r.decals:
		_paint_decal(d)
	var mesh := ArrayMesh.new()
	var mats: Array = _groups.keys()
	for mat: Material in mats:
		var g: Group = _groups[mat]
		if g.indices.is_empty():
			continue
		if g.tangents.size() != g.verts.size() * 4:
			var a := g.arrays()
			a[Mesh.ARRAY_TANGENT] = null
			mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
		else:
			mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, g.arrays())
		mesh.surface_set_material(mesh.get_surface_count() - 1, g.material)
	if mesh.get_surface_count() == 0:
		return GSResult.fail(GSError.CODE_INVALID, "avatar base %s has nothing to draw" % r.base.key)
	var out := {"mesh": mesh, "skin": _skin, "bones": bones}
	_reset()
	return GSResult.success(out)


func describe() -> Dictionary:
	return {"cache": mesh_cache.describe(), "notes": Array(notes), "source": "scene_fn" if scene_fn.is_valid() else ("cache" if cache != null else "none")}


func _instance(entry: Dictionary, hash: String) -> Node3D:
	var root := Node3D.new()
	root.name = "Avatar"
	root.set_meta(HASH_META, hash)
	var skel := Skeleton3D.new()
	skel.name = "Skeleton3D"
	var bones: Dictionary = entry["bones"]
	var names: PackedStringArray = bones["names"]
	var parents: PackedInt32Array = bones["parents"]
	var rests: Array = bones["rests"]
	for i in names.size():
		skel.add_bone(names[i])
	for i in names.size():
		skel.set_bone_parent(i, parents[i])
		skel.set_bone_rest(i, rests[i])
	skel.reset_bone_poses()
	root.add_child(skel)
	var mi := MeshInstance3D.new()
	mi.name = "Mesh"
	mi.mesh = entry["mesh"]
	mi.skin = entry["skin"]
	skel.add_child(mi)
	mi.skeleton = NodePath("..")
	var rel := Release.new()
	rel.name = "MeshRelease"
	rel.hash = hash
	rel.cache = mesh_cache
	root.add_child(rel)
	return root


func _reset() -> void:
	_names = PackedStringArray()
	_index = {}
	_rests = []
	_globals = []
	_skeleton = null
	_skin = Skin.new()
	_bind_of = {}
	_groups = {}
	_copies = {}
	_slot_materials = {}
	_ranges = {}
	_default_material = StandardMaterial3D.new()
	_default_material.vertex_color_use_as_albedo = true


func _load(content: Dictionary, key: String) -> GSResult:
	var res: Variant = null
	if scene_fn.is_valid():
		res = scene_fn.call(content, key)
	elif cache != null and cache.has_method("load_scene"):
		res = cache.call("load_scene", str(content.get("contentId", "")), str(content.get("sha256", "")))
	else:
		return GSResult.fail(GSError.CODE_STATE, "no avatar content source")
	if not res is GSResult:
		return GSResult.fail(GSError.CODE_STATE, "avatar content source returned no result")
	if res.ok and not res.value is Node3D:
		if res.value is Node:
			res.value.free()
		return GSResult.fail(GSError.CODE_INVALID, "avatar content %s is not a 3D scene" % key)
	return res


## Copies the base's skeleton (or one Root bone for a rigid base) and its global rests.
func _read_skeleton(base_root: Node3D) -> Dictionary:
	_skeleton = _find_skeleton(base_root)
	var parents := PackedInt32Array()
	if _skeleton == null:
		_names.append("Root")
		parents.append(-1)
		_rests.append(Transform3D.IDENTITY)
	else:
		for i in _skeleton.get_bone_count():
			_names.append(_skeleton.get_bone_name(i))
			parents.append(_skeleton.get_bone_parent(i))
			_rests.append(_skeleton.get_bone_rest(i))
	for i in _names.size():
		_index[_names[i]] = i
		_globals.append(Transform3D.IDENTITY)
	var done := {}
	for i in _names.size():
		_global(i, parents, done)
	return {"names": _names.duplicate(), "parents": parents, "rests": _rests.duplicate()}


func _global(i: int, parents: PackedInt32Array, done: Dictionary) -> Transform3D:
	if done.has(i):
		return _globals[i]
	done[i] = true
	var p := parents[i]
	_globals[i] = (_global(p, parents, done) * _rests[i]) if p >= 0 else _rests[i]
	return _globals[i]


static func _find_skeleton(root: Node) -> Skeleton3D:
	if root is Skeleton3D:
		return root
	for c in root.get_children():
		var s := _find_skeleton(c)
		if s != null:
			return s
	return null


static func _meshes(root: Node) -> Array[MeshInstance3D]:
	var out: Array[MeshInstance3D] = []
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is MeshInstance3D and (n as MeshInstance3D).mesh != null and (n as MeshInstance3D).visible:
			out.append(n)
		for c in n.get_children():
			stack.append(c)
	return out


static func _slot_of(mi: Node, fallback: String) -> String:
	if mi.has_meta(SLOT_META):
		return str(mi.get_meta(SLOT_META))
	return fallback if fallback != "" else String(mi.name).to_lower()


## [param node]'s transform in [param space]'s frame, through a BoneAttachment3D's bone rest if one is passed.
## Returns [code][transform, bone or -1][/code]; the bone is the nearest attachment's, mapped to the base skeleton.
func _place(node: Node3D, space: Node, through_attachments := true) -> Array:
	var xf := Transform3D.IDENTITY
	var n: Node = node
	while n != null and n != space:
		if through_attachments and n is BoneAttachment3D:
			var b := _bone_named((n as BoneAttachment3D).bone_name)
			if b >= 0:
				return [_globals[b] * xf, b]
		if n is Node3D:
			xf = (n as Node3D).transform * xf
		n = n.get_parent()
	return [xf, -1]


func _bone_named(bone_name: String) -> int:
	if _index.has(bone_name):
		return _index[bone_name]
	return GSAvatarWearables.resolve_bone(_skeleton, bone_name)


func _add_part(part: GSAvatarBasePart, colours: Dictionary) -> void:
	var loaded := _load(part.content, part.key)
	if not loaded.ok:
		notes.append("%s: %s" % [part.key, loaded.error.message])
		GSLog.info(CHANNEL, "avatar part %s not loaded: %s" % [part.key, loaded.error.message])
		return
	var root: Node3D = loaded.value
	var bone := 0 if _skeleton == null else _bone_named(part.attach_bone())
	if bone < 0:
		notes.append("%s: the base has no %s bone" % [part.key, part.attach_bone()])
		root.free()
		return
	var mount := _globals[bone] * GSAvatarWearables.offset_transform(part.offset)
	for mi: MeshInstance3D in _meshes(root):
		var slot := _slot_of(mi, part.slot) if mi.has_meta(SLOT_META) else part.slot
		if part.mode == GSAvatarBasePart.ATTACH:
			var placed := _place(mi, root, false)
			_add_rigid(mi, mount * (placed[0] as Transform3D), bone, slot, colours)
		else:
			_add_instance(mi, root, slot, colours, bone)
	root.free()


## A mesh from a base or REPLACE part: skinned onto the base skeleton by bone name, else rigid on its attachment's bone.
func _add_instance(mi: MeshInstance3D, space: Node, slot: String, colours: Dictionary, fallback_bone: int) -> void:
	var src_skel: Skeleton3D = null
	if not mi.skeleton.is_empty() and mi.has_node(mi.skeleton):
		src_skel = mi.get_node(mi.skeleton) as Skeleton3D
	if src_skel != null and _has_bones(mi.mesh):
		var binds := _bind_map(mi, src_skel, space)
		if binds.size() > 0:
			for s in mi.mesh.get_surface_count():
				_add_surface(mi, s, binds[1], binds[0], slot, colours)
			return
	var placed := _place(mi, space)
	var bone: int = placed[1]
	var xf: Transform3D = placed[0]
	if bone < 0 and fallback_bone >= 0:
		bone = fallback_bone
		xf = _globals[bone] * xf
	elif bone < 0:
		bone = 0
		if _skeleton != null and space.is_ancestor_of(_skeleton):
			xf = (_place(_skeleton, space)[0] as Transform3D).affine_inverse() * xf
	_add_rigid(mi, xf, bone, slot, colours)


## [code][vertex transform, source bind index to merged bind][/code], or [code][][/code] when a bone does not map.
func _bind_map(mi: MeshInstance3D, src_skel: Skeleton3D, space: Node) -> Array:
	# Vertices move into the skeleton's frame; each bind absorbs the inverse, so bind * vertex is unchanged.
	var rel := (_place(src_skel, space)[0] as Transform3D).affine_inverse() * (_place(mi, space)[0] as Transform3D)
	var map := PackedInt32Array()
	var skin := mi.skin
	var count := skin.get_bind_count() if skin != null else src_skel.get_bone_count()
	for j in count:
		var bone_name := ""
		var pose: Transform3D
		if skin != null:
			bone_name = String(skin.get_bind_name(j))
			if bone_name == "":
				bone_name = src_skel.get_bone_name(skin.get_bind_bone(j))
			pose = skin.get_bind_pose(j)
		else:
			bone_name = src_skel.get_bone_name(j)
			pose = src_skel.get_bone_global_rest(j).affine_inverse()
		var b := _bone_named(bone_name) if _skeleton != null else -1
		if b < 0:
			notes.append("%s: bone %s is not on the base" % [mi.name, bone_name])
			return []
		map.append(_bind(b, pose * rel.affine_inverse()))
	return [rel, map]


func _bind(bone: int, pose: Transform3D) -> int:
	var k := "%d|%s" % [bone, var_to_str(pose)]
	if not _bind_of.has(k):
		_bind_of[k] = _skin.get_bind_count()
		_skin.add_named_bind(_names[bone], pose)
	return _bind_of[k]


func _add_rigid(mi: MeshInstance3D, xf: Transform3D, bone: int, slot: String, colours: Dictionary) -> void:
	var map := PackedInt32Array([_bind(bone, _globals[bone].affine_inverse())])
	for s in mi.mesh.get_surface_count():
		_add_surface(mi, s, map, xf, slot, colours, true)


static func _has_bones(mesh: Mesh) -> bool:
	for s in mesh.get_surface_count():
		var a := mesh.surface_get_arrays(s)
		if a[Mesh.ARRAY_BONES] != null and (a[Mesh.ARRAY_BONES] as PackedInt32Array).size() > 0:
			return true
	return false


func _add_surface(mi: MeshInstance3D, s: int, map: PackedInt32Array, xf: Transform3D, slot: String, colours: Dictionary, rigid := false) -> void:
	var mesh := mi.mesh
	if mesh.surface_get_primitive_type(s) != Mesh.PRIMITIVE_TRIANGLES:
		notes.append("%s: surface %d is not triangles" % [mi.name, s])
		return
	var a := mesh.surface_get_arrays(s)
	var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
	var count := v.size()
	if count == 0:
		return
	var src_mat := mi.get_active_material(s)
	var mat := _copy(src_mat)
	var tint: Color = colours.get(slot, Color.WHITE)
	if src_mat != null and colours.has(src_mat.resource_name.to_lower()):
		tint = colours[src_mat.resource_name.to_lower()]
	var keep_colour := src_mat is BaseMaterial3D and (src_mat as BaseMaterial3D).vertex_color_use_as_albedo
	var nb := xf.basis.inverse().transposed()
	var src_n: PackedVector3Array = a[Mesh.ARRAY_NORMAL] if a[Mesh.ARRAY_NORMAL] != null else PackedVector3Array()
	var src_t: PackedFloat32Array = a[Mesh.ARRAY_TANGENT] if a[Mesh.ARRAY_TANGENT] != null else PackedFloat32Array()
	var src_uv: PackedVector2Array = a[Mesh.ARRAY_TEX_UV] if a[Mesh.ARRAY_TEX_UV] != null else PackedVector2Array()
	var src_c: PackedColorArray = a[Mesh.ARRAY_COLOR] if a[Mesh.ARRAY_COLOR] != null else PackedColorArray()
	var src_b: PackedInt32Array = a[Mesh.ARRAY_BONES] if a[Mesh.ARRAY_BONES] != null else PackedInt32Array()
	var src_w: PackedFloat32Array = a[Mesh.ARRAY_WEIGHTS] if a[Mesh.ARRAY_WEIGHTS] != null else PackedFloat32Array()
	@warning_ignore("integer_division")
	var per := src_b.size() / count if not rigid and src_b.size() >= count * 4 and src_w.size() == src_b.size() else 0
	var out_v := PackedVector3Array()
	var out_n := PackedVector3Array()
	var out_t := PackedFloat32Array()
	var out_uv := PackedVector2Array()
	var out_c := PackedColorArray()
	var out_b := PackedInt32Array()
	var out_w := PackedFloat32Array()
	out_v.resize(count)
	out_n.resize(count)
	out_uv.resize(count)
	out_c.resize(count)
	out_b.resize(count * 4)
	out_w.resize(count * 4)
	var has_t := src_t.size() == count * 4
	if has_t:
		out_t.resize(count * 4)
	for i in count:
		out_v[i] = xf * v[i]
		out_n[i] = (nb * src_n[i]).normalized() if src_n.size() == count else Vector3.UP
		out_uv[i] = src_uv[i] if src_uv.size() == count else Vector2.ZERO
		out_c[i] = (src_c[i] * tint) if keep_colour and src_c.size() == count else tint
		if has_t:
			var t := (xf.basis * Vector3(src_t[i * 4], src_t[i * 4 + 1], src_t[i * 4 + 2])).normalized()
			out_t[i * 4] = t.x
			out_t[i * 4 + 1] = t.y
			out_t[i * 4 + 2] = t.z
			out_t[i * 4 + 3] = src_t[i * 4 + 3]
		if per == 0:
			out_b[i * 4] = map[0]
			out_w[i * 4] = 1.0
			continue
		_weights(src_b, src_w, i * per, per, map, out_b, out_w, i * 4)
	var idx: PackedInt32Array
	if a[Mesh.ARRAY_INDEX] != null and (a[Mesh.ARRAY_INDEX] as PackedInt32Array).size() > 0:
		idx = a[Mesh.ARRAY_INDEX]
	else:
		idx = PackedInt32Array(range(count))
	if xf.basis.determinant() < 0.0:
		for k in range(0, idx.size() - 2, 3):
			var swap := idx[k + 1]
			idx[k + 1] = idx[k + 2]
			idx[k + 2] = swap
	if not _groups.has(mat):
		var g := Group.new()
		g.material = mat
		_groups[mat] = g
	var grp: Group = _groups[mat]
	if not _ranges.has(mat):
		_ranges[mat] = []
	(_ranges[mat] as Array).append([grp.verts.size(), count, slot])
	grp.add(out_v, out_n, out_t, out_uv, out_c, out_b, out_w, idx)
	if not _slot_materials.has(slot):
		_slot_materials[slot] = {}
	_slot_materials[slot][mat] = true


## The four heaviest influences of vertex [param at], remapped and renormalised (8-weight sources keep their top four).
static func _weights(src_b: PackedInt32Array, src_w: PackedFloat32Array, at: int, per: int, map: PackedInt32Array,
		out_b: PackedInt32Array, out_w: PackedFloat32Array, to: int) -> void:
	var picked: Array[int] = []
	for _n in mini(4, per):
		var best := -1
		for k in per:
			if not picked.has(k) and src_w[at + k] > 0.0 and (best < 0 or src_w[at + k] > src_w[at + best]):
				best = k
		if best < 0:
			break
		picked.append(best)
	var total := 0.0
	for k in picked:
		total += src_w[at + k]
	for n in picked.size():
		var src := src_b[at + picked[n]]
		out_b[to + n] = map[src] if src >= 0 and src < map.size() else map[0]
		out_w[to + n] = src_w[at + picked[n]] / total if total > 0.0 else 0.0
	if picked.is_empty():
		out_b[to] = map[0]
		out_w[to] = 1.0


## One copy of each source material per merge, set to take the baked colours.
func _copy(src: Material) -> Material:
	if src == null:
		return _default_material
	if not _copies.has(src):
		var c: Material = src.duplicate()
		if c is BaseMaterial3D:
			(c as BaseMaterial3D).vertex_color_use_as_albedo = true
		_copies[src] = c
	return _copies[src]


## Paints the look's TEXTURE_LAYER and DECAL parts into the base's skin atlas through [GSAvatarAtlas]: the skin tint
## moves from the vertices into the atlas (so clothing keeps its own colours), then shirt, pants, jacket and shoes
## (tinted by a colour target of the same name), then the face decal go over it. One atlas per source texture.
func _composite(r: GSAvatarLookResolver.Resolved, layers: Array[GSAvatarBasePart]) -> void:
	if layers.is_empty():
		return
	layers.sort_custom(func(a: GSAvatarBasePart, b: GSAvatarBasePart) -> bool:
		return _layer_order(a) < _layer_order(b))
	var rows: Array = []
	for part: GSAvatarBasePart in layers:
		var img := _load_image(part)
		if img == null:
			continue
		var tint: Variant = r.colours.get(part.slot) if part.mode == GSAvatarBasePart.TEXTURE_LAYER else null
		rows.append({"image": img, "tint": tint})
	if rows.is_empty():
		return
	var skin_tint: Variant = r.colours.get("skin")
	var made := {}
	var painted := 0
	for mat: Material in _groups.keys():
		if not mat is BaseMaterial3D or mat == _default_material:
			continue
		var bm := mat as BaseMaterial3D
		if bm.albedo_texture == null:
			continue
		var src_tex := bm.albedo_texture
		if not made.has(src_tex):
			made[src_tex] = GSAvatarAtlas.compose(src_tex.get_image(), skin_tint, rows)
		var atlas: Image = made[src_tex]
		if atlas == null:
			continue
		bm.albedo_texture = ImageTexture.create_from_image(atlas)
		painted += 1
		# The skin colour is in the atlas now: the skin meshes' vertices go white, other slots keep theirs.
		if skin_tint is Color:
			var g: Group = _groups[mat]
			for range_row: Array in _ranges.get(mat, []):
				if SKIN_SLOTS.has(range_row[2]):
					for i in range(range_row[0], range_row[0] + range_row[1]):
						g.colors[i] = Color.WHITE
	if painted == 0:
		notes.append("layers: the base has no atlas texture to paint")


func _layer_order(part: GSAvatarBasePart) -> int:
	if part.mode == GSAvatarBasePart.DECAL:
		return GSAvatarBasePart.LAYER_SLOTS.size()
	return GSAvatarBasePart.LAYER_SLOTS.find(part.slot)


func _load_image(part: GSAvatarBasePart) -> Image:
	var res: Variant = null
	if image_fn.is_valid():
		res = image_fn.call(part.content, part.key)
	elif cache != null and cache.has_method("load_image"):
		res = cache.call("load_image", str(part.content.get("contentId", "")), str(part.content.get("sha256", "")))
	else:
		notes.append("%s: no image source" % part.key)
		return null
	if not res is GSResult or not res.ok:
		notes.append("%s: image not loaded" % part.key)
		return null
	var img: Image = res.value if res.value is Image else ((res.value as Texture2D).get_image() if res.value is Texture2D else null)
	if img == null or img.is_empty():
		notes.append("%s: image is empty" % part.key)
		return null
	return img


func _paint_decal(d: Dictionary) -> void:
	if not decal_fn.is_valid():
		notes.append("decal %s: no decal source" % d["id"])
		return
	var res: Variant = decal_fn.call(str(d["id"]))
	if not res is GSResult or not res.ok:
		notes.append("decal %s: not loaded" % d["id"])
		return
	var decal: Image = null
	if res.value is Image:
		decal = res.value
	elif res.value is Texture2D:
		decal = (res.value as Texture2D).get_image()
	if decal == null or decal.is_empty():
		GSLog.warn(CHANNEL, "decal %s has no readable image; not painted" % d["id"])
		return
	var mats: Dictionary = _slot_materials.get(str(d["slot"]), {})
	if mats.is_empty():
		notes.append("decal %s: nothing drawn in slot %s" % [d["id"], d["slot"]])
	for mat: Material in mats:
		if not mat is BaseMaterial3D or mat == _default_material:
			continue
		var bm := mat as BaseMaterial3D
		var img: Image = bm.albedo_texture.get_image() if bm.albedo_texture != null else null
		if img == null or img.is_empty():
			img = Image.create(256, 256, false, Image.FORMAT_RGBA8)
			img.fill(Color.WHITE)
		if img.is_compressed():
			img.decompress()
		img.convert(Image.FORMAT_RGBA8)
		var stamp: Image = decal.duplicate()
		if stamp.is_compressed():
			stamp.decompress()
		stamp.convert(Image.FORMAT_RGBA8)
		stamp.resize(img.get_width(), img.get_height())
		img.blend_rect(stamp, Rect2i(Vector2i.ZERO, stamp.get_size()), Vector2i.ZERO)
		bm.albedo_texture = ImageTexture.create_from_image(img)
