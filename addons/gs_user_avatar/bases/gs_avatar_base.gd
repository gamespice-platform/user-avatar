class_name GSAvatarBase
extends RefCounted

## One avatar base: a model, the rig profile its parts and clips must fit, its default look, and what a
## member may change. Data only, read from the site's library or a [code]tmc-avatar-bundle/v1[/code] model
## ([code]role: BASE[/code], [code]slotPolicy[/code], [code]animSet[/code] a set key); loads nothing.
## A base with every slot off is legal (a fixed operator). A slot the site does not list is off: fail closed.

## The customisable slots, as the site names them.
const SLOTS: Array[String] = ["head", "hair", "face", "body", "skin", "clothing", "accessories", "makeup", "animations", "emotes"]

## A member may choose.
const ALLOWED := &"allowed"
## The base's default is worn and a member's choice is ignored.
const FORCED := &"forced"
## Nothing is worn in the slot, the default included.
const OFF := &"off"

## Clip families every base must play; [member anim_set] may add more (the gun, crouch and crawl clips).
const REQUIRED_FAMILIES: Array[String] = ["idle", "walk", "run", "jump", "fall", "land", "death"]

var key: String = ""
var rig_profile: String = ""
## Slot name to [constant ALLOWED], [constant FORCED] or [constant OFF].
var slots: Dictionary = {}
## Part slot to part key: the look a member starts from.
var default_parts: Dictionary = {}
## Colour target to [Color].
var default_colours: Dictionary = {}
## The clip families this base supplies; filled from [member anim_set_key]'s action set by [GSAvatarBundle].
var anim_set: PackedStringArray = PackedStringArray()
## The action set the base animates with, or empty for the clips in its own model.
var anim_set_key: String = ""
## Whether a member may swap cosmetic locomotion clips on this base.
var anim_override: bool = false
## The one app this base belongs to; empty is every app.
var app_id: String = ""
var group: String = ""
## The model file ([method GSAvatarLook.read_file]): [code]{contentId, sha256, url, size, path}[/code].
var content: Dictionary = {}


## Reads one base from the site's JSON. Unknown keys are ignored; a known key of the wrong type is [code]parse[/code].
static func from_dict(d: Variant) -> GSResult:
	if not d is Dictionary:
		return GSResult.fail(GSError.CODE_PARSE, "an avatar base is not an object")
	var src: Dictionary = d
	var out := new()
	out.key = str(src.get("key", ""))
	if not GSAvatarLook.is_slug(out.key):
		return GSResult.fail(GSError.CODE_PARSE, "an avatar base has no usable key", out.key.substr(0, 64))
	out.rig_profile = str(src.get("rigProfile", ""))
	if not GSAvatarLook.is_slug(out.rig_profile):
		return GSResult.fail(GSError.CODE_PARSE, "avatar base %s has no usable rigProfile" % out.key)
	var raw_slots: Variant = src.get("slotPolicy", src.get("slots", {}))
	if not raw_slots is Dictionary:
		return GSResult.fail(GSError.CODE_PARSE, "avatar base %s slotPolicy is not an object" % out.key)
	for slot: String in SLOTS:
		var mode := StringName(str((raw_slots as Dictionary).get(slot, "off")).to_lower())
		if mode != ALLOWED and mode != FORCED and mode != OFF:
			return GSResult.fail(GSError.CODE_PARSE, "avatar base %s slot %s is not allowed, forced or off" % [out.key, slot])
		out.slots[slot] = mode
	var parts: Variant = GSAvatarLook.read_slug_map(src.get("defaultParts", {}), "defaultParts")
	if parts is GSResult:
		return parts
	out.default_parts = parts
	var colours: Variant = GSAvatarLook.read_colours(src.get("defaultColours", {}))
	if colours is GSResult:
		return colours
	out.default_colours = colours
	# A set key (or null) in the doc; a list of families in the older shape.
	var families: Variant = src.get("animSet", [])
	if families is String and GSAvatarLook.is_slug(families):
		out.anim_set_key = families
	elif families is Array:
		for f: Variant in families:
			out.anim_set.append(str(f))
	elif families != null:
		return GSResult.fail(GSError.CODE_PARSE, "avatar base %s animSet is not a key, null or an array" % out.key)
	if not src.get("animOverride", false) is bool:
		return GSResult.fail(GSError.CODE_PARSE, "avatar base %s animOverride is not a boolean" % out.key)
	out.anim_override = src.get("animOverride", false)
	out.app_id = "" if src.get("appId") == null else str(src.get("appId"))
	out.group = "" if src.get("group") == null else str(src.get("group"))
	out.content = GSAvatarLook.read_file(src)
	return GSResult.success(out)


## The policy of [param slot]: [constant ALLOWED], [constant FORCED] or [constant OFF] (an unknown slot is off).
func policy(slot: String) -> StringName:
	return slots.get(slot, OFF)


## The required clip families this base does not list.
func missing_families() -> PackedStringArray:
	var out := PackedStringArray()
	for f: String in REQUIRED_FAMILIES:
		if not anim_set.has(f):
			out.append(f)
	return out


## Whether the base may be worn in [param app]: unscoped, or scoped to that app.
func serves(app: String) -> bool:
	return app_id == "" or app_id == app


func describe() -> Dictionary:
	return {
		"key": key, "rig": rig_profile, "slots": slots.duplicate(), "defaults": default_parts.size(),
		"anim_override": anim_override, "app": app_id,
	}
