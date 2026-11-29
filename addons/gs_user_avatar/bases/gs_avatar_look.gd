class_name GSAvatarLook
extends RefCounted

## A member's look on one base (look v2, website-city docs/avatar-bases-api.md):
## [code]{ v:2, baseKey, parts{slot:key|null}, colours{target:"#rrggbb"}, decals[{key, colour?}], animSet?|null, emotes[] }[/code].
## A v1 [code]{slots, colors}[/code] reads as a v2 look on [constant BUILTIN_BASE] ([method migrate_v1]).
## Items are named by stable slug keys, never site ids (those differ between dev and prod). Bounded while read;
## what may be worn is [GSAvatarLookResolver]'s question, not this one's.

const VERSION := 2
## The older format tag, still accepted on read for looks written before [code]v[/code] existed.
const FORMAT := "tmc-avatar-look/v2"
const BUILTIN_BASE := "builtin:blocky"
const MAX_DECALS := 8
const MAX_EMOTES := 8

## Most entries one list or map may carry; 0 is unlimited. Over it the look is refused, never trimmed.
static var max_entries := 256

var base_key: String = ""
## Part slot to part key.
var parts: Dictionary = {}
## Colour target to [Color], quantised to 8 bits, no alpha.
var colours: Dictionary = {}
## [code]{key, id, slot, colour}[/code] in drawing order, bottom first. [code]id[/code] repeats [code]key[/code];
## [code]slot[/code] is the body slot it is painted on (default body); [code]colour[/code] is a [Color] or null.
var decals: Array[Dictionary] = []
## An action-set key, or empty for the base's own clips.
var anim_set: String = ""
var emotes: PackedStringArray = PackedStringArray()


## The doc's key regex [code]^[a-z0-9][a-z0-9.-]{1,63}$[/code]: 2 to 64 characters, lower-case letters and digits
## first, then those, dot and dash. [code]builtin:blocky[/code] is the one key with a colon ([method is_key]).
static func is_slug(s: String) -> bool:
	if s.length() < 2 or s.length() > 64:
		return false
	for i in s.length():
		var c := s.unicode_at(i)
		var alnum := (c >= 97 and c <= 122) or (c >= 48 and c <= 57)
		if not alnum and (i == 0 or (c != 46 and c != 45)):
			return false
	return true


## A slot or colour-target name: 1 to 32 of lower-case letters, digits, underscore, dot and dash.
static func is_name(s: String) -> bool:
	if s.is_empty() or s.length() > 32:
		return false
	for i in s.length():
		var c := s.unicode_at(i)
		if not ((c >= 97 and c <= 122) or (c >= 48 and c <= 57) or c == 95 or c == 46 or c == 45):
			return false
	return true


## A slug, or the builtin base key.
static func is_key(s: String) -> bool:
	return s == BUILTIN_BASE or is_slug(s)


## A v1 config [code]{slots, colors}[/code] as a v2 look dictionary on the builtin base. Slot values that are not
## keys and colours that are not #rrggbb are dropped.
static func migrate_v1(src: Dictionary) -> Dictionary:
	var parts := {}
	var slots: Variant = src.get("slots", {})
	if slots is Dictionary:
		for k: Variant in slots:
			var v: Variant = (slots as Dictionary)[k]
			if k is String and is_name(k) and v is String and is_slug(v):
				parts[k] = v
	var cols := {}
	var raw: Variant = src.get("colors", src.get("colours", {}))
	if raw is Dictionary:
		for k: Variant in raw:
			var v: Variant = (raw as Dictionary)[k]
			if k is String and is_name(k) and v is String and (v as String).begins_with("#") and Color.html_is_valid(v):
				cols[k] = v
	return {"v": VERSION, "baseKey": BUILTIN_BASE, "parts": parts, "colours": cols, "decals": [], "animSet": null, "emotes": []}


## Reads a look. [code]null[/code] reads as no look (an empty base key), which resolves through the fallback chain.
static func from_dict(d: Variant) -> GSResult:
	var out := new()
	if d == null:
		return GSResult.success(out)
	if not d is Dictionary:
		return GSResult.fail(GSError.CODE_PARSE, "an avatar look is not an object")
	var src: Dictionary = d
	if not src.has("v") and not src.has("baseKey") and (src.has("slots") or src.has("colors")):
		src = migrate_v1(src)
	if src.has("v") and (not (src["v"] is int or src["v"] is float) or int(src["v"]) != VERSION):
		return GSResult.fail(GSError.CODE_VERSION, "avatar look v %s is not %d" % [str(src["v"]).substr(0, 20), VERSION])
	if src.has("format") and str(src["format"]) != FORMAT:
		return GSResult.fail(GSError.CODE_VERSION, "avatar look format %s is not %s" % [str(src["format"]).substr(0, 40), FORMAT])
	out.base_key = str(src.get("baseKey", ""))
	if out.base_key != "" and not is_key(out.base_key):
		return GSResult.fail(GSError.CODE_PARSE, "avatar look baseKey is not a key")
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
	if not decals is Array or _over(decals) or decals.size() > MAX_DECALS:
		return GSResult.fail(GSError.CODE_PARSE, "avatar look decals is not an array of at most %d" % MAX_DECALS)
	for row: Variant in decals:
		if not row is Dictionary:
			return GSResult.fail(GSError.CODE_PARSE, "an avatar look decal is not an object")
		# The doc's {key, colour?}; the older {slot, id} still reads.
		var dkey := str(row.get("key", row.get("id", "")))
		var dslot := str(row.get("slot", "body"))
		if not is_slug(dkey) or not is_name(dslot):
			return GSResult.fail(GSError.CODE_PARSE, "an avatar look decal needs a key")
		var dcol: Variant = row.get("colour", row.get("color"))
		var tint: Variant = null
		if dcol != null:
			if not dcol is String or not (dcol as String).begins_with("#") or not Color.html_is_valid(dcol):
				return GSResult.fail(GSError.CODE_PARSE, "an avatar look decal colour is not #rrggbb")
			tint = quantise(Color.html(dcol))
		out.decals.append({"key": dkey, "id": dkey, "slot": dslot, "colour": tint})
	var anim: Variant = src.get("animSet")
	if anim != null:
		if not anim is String or (anim != "" and not is_slug(anim)):
			return GSResult.fail(GSError.CODE_PARSE, "avatar look animSet is not a slug")
		out.anim_set = anim
	var emotes: Variant = src.get("emotes", [])
	if not emotes is Array or _over(emotes) or emotes.size() > MAX_EMOTES:
		return GSResult.fail(GSError.CODE_PARSE, "avatar look emotes is not an array of at most %d" % MAX_EMOTES)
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
		# null is "worn nothing": the slot is emptied.
		if not k is String or not is_name(k) or not (v == null or (v is String and is_slug(v))):
			return GSResult.fail(GSError.CODE_PARSE, "avatar %s has an entry that is not slug to key or null" % what)
		out[k] = v
	return out


## A [code]{target: "#rrggbb"}[/code] object as [Color]s quantised to 8 bits, or the failure.
static func read_colours(raw: Variant) -> Variant:
	if not raw is Dictionary or _over(raw):
		return GSResult.fail(GSError.CODE_PARSE, "avatar colours is not a bounded object")
	var out := {}
	for k: Variant in raw:
		var v: Variant = (raw as Dictionary)[k]
		if not k is String or not is_name(k) or not v is String or not (v as String).begins_with("#") or not Color.html_is_valid(v):
			return GSResult.fail(GSError.CODE_PARSE, "avatar colour %s is not #rrggbb" % str(k).substr(0, 32))
		out[k] = quantise(Color.html(v))
	return out


## A model file as the doc gives it, [code]{sha256, size, url, mime?}[/code], as [code]{contentId, sha256, url, size, path}[/code].
## The older [code]contentId/sha256[/code] fields beside the row, and the ab-art manifest's [code]file{path, sha256}[/code], still read.
static func read_file(src: Dictionary) -> Dictionary:
	var f: Variant = src.get("file")
	var row: Dictionary = f if f is Dictionary else {}
	return {
		"contentId": str(src.get("contentId", "")),
		"sha256": str(row.get("sha256", src.get("sha256", ""))),
		"url": str(row.get("url", "")),
		"size": int(row.get("size", row.get("bytes", 0))),
		"path": str(row.get("path", "")),
	}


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
	var drows: Array = []
	for d: Dictionary in decals:
		var row := {"key": d["key"]}
		if d.get("colour") != null:
			row["colour"] = "#" + (d["colour"] as Color).to_html(false)
		drows.append(row)
	return {
		"v": VERSION, "baseKey": base_key, "parts": parts.duplicate(), "colours": cols,
		"decals": drows, "animSet": anim_set if anim_set != "" else null, "emotes": Array(emotes),
	}


func describe() -> Dictionary:
	return {"base": base_key, "parts": parts.size(), "colours": colours.size(), "decals": decals.size(), "anim_set": anim_set}
