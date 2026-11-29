class_name GSAvatarMeshCache
extends RefCounted

## Merged avatar meshes by look hash, shared by every figure in the process (players and bots alike) and counted:
## the last figure using a look frees its mesh at once. One per main loop, so tests and scenes never share stale meshes.

const CHANNEL := "avatar.bases"
const META := &"gs_avatar_mesh_cache"

## Most distinct looks kept at once; 0 is unlimited. Over it a new look is refused (the figure goes without), never evicted.
var max_looks: int = 0

## Hash to [code]{mesh, skin, bones: {names, parents, rests}, refs}[/code].
var _entries: Dictionary = {}
var hits: int = 0
var misses: int = 0


static func shared() -> GSAvatarMeshCache:
	var loop := Engine.get_main_loop()
	if loop == null:
		return new()
	if not loop.has_meta(META):
		loop.set_meta(META, new())
	return loop.get_meta(META)


func has(hash: String) -> bool:
	return _entries.has(hash)


## Takes one reference to [param hash]'s entry; null when absent.
func acquire(hash: String) -> Variant:
	var entry: Variant = _entries.get(hash)
	if entry == null:
		misses += 1
		return null
	hits += 1
	entry["refs"] += 1
	return entry


## Adds a freshly merged entry holding one reference, or refuses it over [member max_looks].
func store(hash: String, mesh: ArrayMesh, skin: Skin, bones: Dictionary) -> GSResult:
	if _entries.has(hash):
		return GSResult.fail(GSError.CODE_CONFLICT, "avatar mesh %s is already cached" % hash.substr(0, 12))
	if max_looks > 0 and _entries.size() >= max_looks:
		return GSResult.fail(GSError.CODE_QUOTA, "avatar mesh cache holds %d looks, the limit" % max_looks)
	var entry := {"mesh": mesh, "skin": skin, "bones": bones, "refs": 1}
	_entries[hash] = entry
	return GSResult.success(entry)


## Drops one reference; at none the entry goes, and the mesh with it once its last instance is freed.
func release(hash: String) -> void:
	var entry: Variant = _entries.get(hash)
	if entry == null:
		return
	entry["refs"] -= 1
	if entry["refs"] <= 0:
		_entries.erase(hash)
		GSLog.debug(CHANNEL, "freed avatar mesh %s" % hash.substr(0, 12))


func refs(hash: String) -> int:
	var entry: Variant = _entries.get(hash)
	return 0 if entry == null else int(entry["refs"])


func size() -> int:
	return _entries.size()


func describe() -> Dictionary:
	return {"looks": _entries.size(), "hits": hits, "misses": misses, "max_looks": max_looks}
