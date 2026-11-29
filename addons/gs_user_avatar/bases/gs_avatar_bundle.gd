class_name GSAvatarBundle
extends RefCounted

## The bases and parts one game knows, read from a [code]tmc-avatar-bundle/v1[/code] document
## ([code]{format, bases[], parts[]}[/code]) or added one at a time. An empty bundle is legal: every look resolves to none.

const FORMAT := "tmc-avatar-bundle/v1"

## Base key to [GSAvatarBase].
var bases: Dictionary = {}
## Part key to [GSAvatarBasePart].
var parts: Dictionary = {}


static func from_dict(d: Variant) -> GSResult:
	if not d is Dictionary:
		return GSResult.fail(GSError.CODE_PARSE, "an avatar bundle is not an object")
	var src: Dictionary = d
	if str(src.get("format", "")) != FORMAT:
		return GSResult.fail(GSError.CODE_VERSION, "avatar bundle format is not %s" % FORMAT, str(src.get("format", "")).substr(0, 40))
	var out := new()
	for field: String in ["bases", "parts"]:
		var rows: Variant = src.get(field, [])
		if not rows is Array or GSAvatarLook._over(rows):
			return GSResult.fail(GSError.CODE_PARSE, "avatar bundle %s is not a bounded array" % field)
		for row: Variant in rows:
			var r := GSAvatarBase.from_dict(row) if field == "bases" else GSAvatarBasePart.from_dict(row)
			if not r.ok:
				return r
			var added := out.add_base(r.value) if field == "bases" else out.add_part(r.value)
			if not added.ok:
				return added
	return GSResult.success(out)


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
	return {"bases": bases.size(), "parts": parts.size()}
