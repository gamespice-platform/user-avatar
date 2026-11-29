class_name GSAvatarBundle
extends RefCounted

## The bases and parts one game knows, read from a [code]tmc-avatar-bundle/v1[/code] document
## ([code]{format, groups, models, parts, actions, actionSets, apps}[/code], website-city docs/avatar-bases-api.md) or
## added one at a time. Models with [code]role: BASE[/code] become bases; figures are counted, not read. The older
## [code]bases[/code] array still reads. An empty bundle is legal: every look resolves to none.

const FORMAT := "tmc-avatar-bundle/v1"

## Base key to [GSAvatarBase].
var bases: Dictionary = {}
## Part key to [GSAvatarBasePart].
var parts: Dictionary = {}
## Action key to its row: [code]{key, kind, clip, loop, file}[/code].
var actions: Dictionary = {}
## Action-set key to [code]{rigProfile, clips{family: action key}}[/code].
var action_sets: Dictionary = {}
## Group key to its row.
var groups: Dictionary = {}
## Models with another role than BASE, which a base bundle does not draw.
var figures_skipped: int = 0


static func from_dict(d: Variant) -> GSResult:
	if not d is Dictionary:
		return GSResult.fail(GSError.CODE_PARSE, "an avatar bundle is not an object")
	var src: Dictionary = d
	if str(src.get("format", "")) != FORMAT:
		return GSResult.fail(GSError.CODE_VERSION, "avatar bundle format is not %s" % FORMAT, str(src.get("format", "")).substr(0, 40))
	var out := new()
	for field: String in ["groups", "actions", "actionSets", "models", "bases", "parts"]:
		var rows: Variant = src.get(field, [])
		if not rows is Array or GSAvatarLook._over(rows):
			return GSResult.fail(GSError.CODE_PARSE, "avatar bundle %s is not a bounded array" % field)
		for row: Variant in rows:
			var added := out._read_row(field, row)
			if not added.ok:
				return added
	return out._finish()


func _read_row(field: String, row: Variant) -> GSResult:
	if field == "groups" or field == "actions" or field == "actionSets":
		return _read_plain(field, row)
	if field == "models":
		if not row is Dictionary:
			return GSResult.fail(GSError.CODE_PARSE, "an avatar model is not an object")
		if str((row as Dictionary).get("role", "FIGURE")) != "BASE":
			figures_skipped += 1
			return GSResult.success(null)
	var r := GSAvatarBasePart.from_dict(row) if field == "parts" else GSAvatarBase.from_dict(row)
	if not r.ok:
		return r
	return add_part(r.value) if field == "parts" else add_base(r.value)


func _read_plain(field: String, row: Variant) -> GSResult:
	if not row is Dictionary or not GSAvatarLook.is_slug(str((row as Dictionary).get("key", ""))) and field != "groups":
		return GSResult.fail(GSError.CODE_PARSE, "an avatar bundle %s row has no usable key" % field)
	var r: Dictionary = row
	var key := str(r.get("key", ""))
	match field:
		"groups":
			groups[key] = r.duplicate()
		"actions":
			actions[key] = {"key": key, "kind": str(r.get("kind", "")), "clip": str(r.get("clip", "")), "loop": bool(r.get("loop", false)), "file": GSAvatarLook.read_file(r)}
		_:
			var clips: Variant = r.get("clips", {})
			if not clips is Dictionary:
				return GSResult.fail(GSError.CODE_PARSE, "avatar action set %s clips is not an object" % key)
			var map := {}
			for fam: Variant in clips:
				var v: Variant = (clips as Dictionary)[fam]
				if not fam is String or not v is String or not GSAvatarLook.is_slug(v):
					return GSResult.fail(GSError.CODE_PARSE, "avatar action set %s has an unusable clip" % key)
				map[fam] = v
			action_sets[key] = {"rigProfile": str(r.get("rigProfile", "")), "clips": map}
	return GSResult.success(null)


## Gives each base the clip families of its action set, once every row is read.
func _finish() -> GSResult:
	for base: GSAvatarBase in bases.values():
		if base.anim_set_key != "" and action_sets.has(base.anim_set_key):
			base.anim_set = PackedStringArray((action_sets[base.anim_set_key]["clips"] as Dictionary).keys())
	return GSResult.success(self)


func add_base(base: GSAvatarBase) -> GSResult:
	if bases.has(base.key):
		return GSResult.fail(GSError.CODE_CONFLICT, "avatar base %s is listed twice" % base.key)
	bases[base.key] = base
	return GSResult.success(base)


func add_part(part: GSAvatarBasePart) -> GSResult:
	if parts.has(part.key):
		return GSResult.fail(GSError.CODE_CONFLICT, "avatar part %s is listed twice" % part.key)
	parts[part.key] = part
	return GSResult.success(part)


func base(key: String) -> GSAvatarBase:
	return bases.get(key)


func part(key: String) -> GSAvatarBasePart:
	return parts.get(key)


func describe() -> Dictionary:
	return {"bases": bases.size(), "parts": parts.size(), "actions": actions.size(), "action_sets": action_sets.size()}
