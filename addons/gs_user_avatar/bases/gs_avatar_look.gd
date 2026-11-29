class_name GSAvatarLook
extends RefCounted

## A member's look on one base (look v2): [code]{ baseKey, parts{slot:key}, colours{target:"#rrggbb"}, decals[{slot,id}], animSet?, emotes[] }[/code].
## Items are named by stable slug keys, never site ids (those differ between dev and prod). Bounded while read;
## what may be worn is [GSAvatarLookResolver]'s question, not this one's.

const FORMAT := "tmc-avatar-look/v2"

## Most entries one list or map may carry; 0 is unlimited. Over it the look is refused, never trimmed.
static var max_entries := 256

var base_key: String = ""
## Part slot to part key.
var parts: Dictionary = {}
## Colour target to [Color], quantised to 8 bits, no alpha.
var colours: Dictionary = {}
## [code]{slot, id}[/code] in drawing order, bottom first.
var decals: Array[Dictionary] = []
## An action-set key, or empty for the base's own clips.
var anim_set: String = ""
var emotes: PackedStringArray = PackedStringArray()


## Lower-case letters and digits first, then those, dot, dash and underscore; 1 to 64 characters.
static func is_slug(s: String) -> bool:
	if s.is_empty() or s.length() > 64:
		return false
	for i in s.length():
		var c := s.unicode_at(i)
		var alnum := (c >= 97 and c <= 122) or (c >= 48 and c <= 57)
		if not alnum and (i == 0 or (c != 46 and c != 45 and c != 95)):
			return false
	return true


## Reads a look. [code]null[/code] reads as no look (an empty base key), which resolves through the fallback chain.
static func from_dict(d: Variant) -> GSResult:
	var out := new()
	if d == null:
		return GSResult.success(out)
	if not d is Dictionary:
		return GSResult.fail(GSError.CODE_PARSE, "an avatar look is not an object")
	var src: Dictionary = d
	if src.has("format") and str(src["format"]) != FORMAT:
		return GSResult.fail(GSError.CODE_VERSION, "avatar look format %s is not %s" % [str(src["format"]).substr(0, 40), FORMAT])
	out.base_key = str(src.get("baseKey", ""))
	if out.base_key != "" and not is_slug(out.base_key):
		return GSResult.fail(GSError.CODE_PARSE, "avatar look baseKey is not a slug")
	var parts: Variant = read_slug_map(src.get("parts", {}), "parts")
	if parts is GSResult:
		return parts
	for slot: String in parts:
		if not GSAvatarBasePart.is_slot(slot):
			return GSResult.fail(GSError.CODE_PARSE, "avatar look names unknown part slot %s" % slot)
	out.parts = parts
	var colours: Variant = read_colours(src.get("colours", {}))
	if colours is GSResult:
		return colours
	out.colours = colours
	var decals: Variant = src.get("decals", [])
	if not decals is Array or _over(decals):
		return GSResult.fail(GSError.CODE_PARSE, "avatar look decals is not a bounded array")
	for row: Variant in decals:
		if not row is Dictionary or not is_slug(str(row.get("slot", ""))) or not is_slug(str(row.get("id", ""))):
			return GSResult.fail(GSError.CODE_PARSE, "an avatar look decal needs a slot and an id")
		out.decals.append({"slot": str(row["slot"]), "id": str(row["id"])})
	var anim: Variant = src.get("animSet")
	if anim != null:
		if not anim is String or (anim != "" and not is_slug(anim)):
			return GSResult.fail(GSError.CODE_PARSE, "avatar look animSet is not a slug")
		out.anim_set = anim
	var emotes: Variant = src.get("emotes", [])
	if not emotes is Array or _over(emotes):
		return GSResult.fail(GSError.CODE_PARSE, "avatar look emotes is not a bounded array")
	for e: Variant in emotes:
		if not e is String or not is_slug(e):
			return GSResult.fail(GSError.CODE_PARSE, "an avatar look emote is not a slug")
		out.emotes.append(e)
	return GSResult.success(out)


## A [code]{slug: slug}[/code] object, or the failure.
static func read_slug_map(raw: Variant, what: String) -> Variant:
	if not raw is Dictionary or _over(raw):
		return GSResult.fail(GSError.CODE_PARSE, "avatar %s is not a bounded object" % what)
	var out := {}
	for k: Variant in raw:
		var v: Variant = (raw as Dictionary)[k]
		if not k is String or not is_slug(k) or not v is String or not is_slug(v):
			return GSResult.fail(GSError.CODE_PARSE, "avatar %s has an entry that is not slug to slug" % what)
		out[k] = v
	return out


## A [code]{target: "#rrggbb"}[/code] object as [Color]s quantised to 8 bits, or the failure.
static func read_colours(raw: Variant) -> Variant:
	if not raw is Dictionary or _over(raw):
		return GSResult.fail(GSError.CODE_PARSE, "avatar colours is not a bounded object")
	var out := {}
	for k: Variant in raw:
		var v: Variant = (raw as Dictionary)[k]
		if not k is String or not is_slug(k) or not v is String or not (v as String).begins_with("#") or not Color.html_is_valid(v):
			return GSResult.fail(GSError.CODE_PARSE, "avatar colour %s is not #rrggbb" % str(k).substr(0, 32))
		out[k] = quantise(Color.html(v))
	return out


static func quantise(c: Color) -> Color:
	return Color8(c.r8, c.g8, c.b8)


static func _over(container: Variant) -> bool:
	return max_entries > 0 and container.size() > max_entries


func is_empty() -> bool:
	return base_key == ""


func to_dict() -> Dictionary:
	var cols := {}
	for k: String in colours:
		cols[k] = "#" + (colours[k] as Color).to_html(false)
	return {
		"format": FORMAT, "baseKey": base_key, "parts": parts.duplicate(), "colours": cols,
		"decals": decals.duplicate(true), "animSet": anim_set if anim_set != "" else null, "emotes": Array(emotes),
	}


func describe() -> Dictionary:
	return {"base": base_key, "parts": parts.size(), "colours": colours.size(), "decals": decals.size(), "anim_set": anim_set}
