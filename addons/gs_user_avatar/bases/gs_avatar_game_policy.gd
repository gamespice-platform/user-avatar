class_name GSAvatarGamePolicy
extends RefCounted

## What one game lets avatar bases do in it. The default is permissive (every base, every part, no cap)
## except [member anim_override], which a game must opt into: gameplay clips stay the game's.

## The app the game runs as; a base or part scoped to another app is refused.
var app_id: String = ""
## Base keys a player may wear; empty is every base.
var allowed_bases: PackedStringArray = PackedStringArray()
## Part slot to part key, worn whatever the member chose (team kit). Beats the base's forced defaults.
var forced_parts: Dictionary = {}
## Part slots, or base slots, emptied whatever the member or base wants.
var off_slots: PackedStringArray = PackedStringArray()
## Whether cosmetic locomotion clips may replace the base's own.
var anim_override: bool = false
## Most parts one look may wear; 0 is unlimited. Over it the look is refused, never trimmed.
var max_parts: int = 0
## [code]func(part_key: String) -> bool[/code]; unset allows every part (e.g. bind [method GSAvatarAppRules.allows_wearable]).
var part_allowed: Callable


static func from_dict(d: Variant) -> GSResult:
	if not d is Dictionary:
		return GSResult.fail(GSError.CODE_PARSE, "an avatar game policy is not an object")
	var src: Dictionary = d
	var out := new()
	out.app_id = "" if src.get("appId") == null else str(src.get("appId"))
	var forced: Variant = GSAvatarLook.read_slug_map(src.get("forcedParts", {}), "forcedParts")
	if forced is GSResult:
		return forced
	out.forced_parts = forced
	for field: String in ["allowedBases", "offSlots"]:
		var raw: Variant = src.get(field, [])
		if not raw is Array:
			return GSResult.fail(GSError.CODE_PARSE, "avatar game policy %s is not an array" % field)
		for v: Variant in raw:
			if field == "allowedBases":
				out.allowed_bases.append(str(v))
			else:
				out.off_slots.append(str(v))
	var cap: Variant = src.get("maxParts", 0)
	if not (cap is int or cap is float) or int(cap) < 0:
		return GSResult.fail(GSError.CODE_PARSE, "avatar game policy maxParts is not a count")
	out.max_parts = int(cap)
	out.anim_override = src.get("animOverride", false) == true
	return GSResult.success(out)


func allows_base(key: String) -> bool:
	return allowed_bases.is_empty() or allowed_bases.has(key)


func allows_part(key: String) -> bool:
	return not part_allowed.is_valid() or bool(part_allowed.call(key))


func describe() -> Dictionary:
	return {
		"app": app_id, "bases": allowed_bases.size(), "forced": forced_parts.size(), "off": Array(off_slots),
		"anim_override": anim_override, "max_parts": max_parts,
	}
