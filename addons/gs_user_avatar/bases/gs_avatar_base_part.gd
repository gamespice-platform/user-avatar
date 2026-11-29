class_name GSAvatarBasePart
extends RefCounted

## One cosmetic part that fits rig profiles: ATTACH is rigid on a bone (today's wearables), REPLACE is a skinned
## mesh that hides the base's matching meshes ([member replaces]), TEXTURE_LAYER is a PNG on the body UV (shirt, pants,
## jacket, shoes) and DECAL a PNG on the face (face_decal); both are composited by [GSAvatarAtlas]. Empty
## [member fits_profiles] fits any humanoid. Data only; [GSAvatarAssembler] builds it.

const ATTACH := &"ATTACH"
const REPLACE := &"REPLACE"
const TEXTURE_LAYER := &"TEXTURE_LAYER"
const DECAL := &"DECAL"
## The slots a TEXTURE_LAYER part may take, bottom layer first.
const LAYER_SLOTS: Array[String] = ["shirt", "pants", "jacket", "shoes"]

## Part slot to the base slot whose policy governs it. Today's seven wearable slots are accessories.
const POLICY_SLOT := {
	"head": "head", "hair": "hair", "body": "body", "face": "face", "face_decal": "makeup",
	"shoulder": "accessories", "front": "accessories", "hat": "accessories", "neck": "accessories",
	"back": "accessories", "waist": "accessories", "hand_right": "accessories", "hand_left": "accessories",
	"shirt": "clothing", "pants": "clothing", "jacket": "clothing", "shoes": "clothing",
}

## The bone an ATTACH part hangs from when it names none: [constant GSAvatarWearables.SLOT_BONES], plus the new slots.
const NEW_SLOT_BONES := {
	"head": ["Head"], "hair": ["Head"], "face_decal": ["Head"], "body": ["Hips"],
	"shoulder": ["RightShoulder", "UpperChest", "Chest"], "front": ["UpperChest", "Chest", "Spine"],
}

var key: String = ""
var slot: String = ""
var mode: StringName = ATTACH
## Base mesh slots this part hides (REPLACE).
var replaces: PackedStringArray = PackedStringArray()
var fits_profiles: PackedStringArray = PackedStringArray()
## ATTACH only: the bone; empty takes the slot's.
var bone: String = ""
## ATTACH only: [method GSAvatarWearables.clamp_offset]'s dictionary.
var offset: Dictionary = {}
var app_id: String = ""
## The part file ([method GSAvatarLook.read_file]): [code]{contentId, sha256, url, size, path}[/code].
var content: Dictionary = {}


static func is_slot(s: String) -> bool:
	return POLICY_SLOT.has(s)


## Reads one part from the site's JSON. A REPLACE part must name what it replaces; an ATTACH part's bone must suit its slot.
static func from_dict(d: Variant) -> GSResult:
	if not d is Dictionary:
		return GSResult.fail(GSError.CODE_PARSE, "an avatar part is not an object")
	var src: Dictionary = d
	var out := new()
	out.key = str(src.get("key", ""))
	if not GSAvatarLook.is_slug(out.key):
		return GSResult.fail(GSError.CODE_PARSE, "an avatar part has no usable key", out.key.substr(0, 64))
	out.slot = str(src.get("slot", ""))
	if not is_slot(out.slot):
		return GSResult.fail(GSError.CODE_PARSE, "avatar part %s has unknown slot %s" % [out.key, out.slot.substr(0, 32)])
	out.mode = StringName(str(src.get("mode", "ATTACH")).to_upper())
	if not [ATTACH, REPLACE, TEXTURE_LAYER, DECAL].has(out.mode):
		return GSResult.fail(GSError.CODE_PARSE, "avatar part %s mode is not ATTACH, REPLACE, TEXTURE_LAYER or DECAL" % out.key)
	if out.mode == TEXTURE_LAYER and not LAYER_SLOTS.has(out.slot):
		return GSResult.fail(GSError.CODE_INVALID, "TEXTURE_LAYER part %s is not for a clothing layer slot" % out.key)
	if out.mode == DECAL and out.slot != "face_decal":
		return GSResult.fail(GSError.CODE_INVALID, "DECAL part %s is not for face_decal" % out.key)
	for field: String in ["replaces", "fitsProfiles"]:
		var raw: Variant = src.get(field, [])
		if not raw is Array:
			return GSResult.fail(GSError.CODE_PARSE, "avatar part %s %s is not an array" % [out.key, field])
		for v: Variant in raw:
			if not v is String or not GSAvatarLook.is_slug(v):
				return GSResult.fail(GSError.CODE_PARSE, "avatar part %s %s has an unusable entry" % [out.key, field])
			if field == "replaces":
				out.replaces.append(v)
			else:
				out.fits_profiles.append(v)
	if out.mode == REPLACE and out.replaces.is_empty():
		return GSResult.fail(GSError.CODE_INVALID, "REPLACE part %s replaces nothing" % out.key)
	out.bone = str(src.get("bone", ""))
	if out.mode == ATTACH and out.bone != "" and not bones_for(out.slot).has(out.bone):
		return GSResult.fail(GSError.CODE_INVALID, "avatar part %s may not hang from bone %s" % [out.key, out.bone.substr(0, 32)])
	out.offset = GSAvatarWearables.clamp_offset(src.get("offset", {}))
	out.app_id = "" if src.get("appId") == null else str(src.get("appId"))
	out.content = GSAvatarLook.read_file(src)
	return GSResult.success(out)


## The bones an ATTACH part in [param s] may hang from, the slot's default first.
static func bones_for(s: String) -> Array:
	if NEW_SLOT_BONES.has(s):
		return NEW_SLOT_BONES[s]
	return GSAvatarWearables.SLOT_BONES.get(s, [])


## The bone this part hangs from (ATTACH).
func attach_bone() -> String:
	if bone != "":
		return bone
	var list := bones_for(slot)
	return str(list[0]) if not list.is_empty() else "Hips"


## Whether the part fits [param profile]; no listed profile fits any humanoid.
func fits(profile: String) -> bool:
	return fits_profiles.is_empty() or fits_profiles.has(profile)


## Whether the part is painted into the atlas rather than drawn as a mesh.
func is_layer() -> bool:
	return mode == TEXTURE_LAYER or mode == DECAL


## The base slot whose policy governs this part.
func policy_slot() -> String:
	return POLICY_SLOT.get(slot, "accessories")


func describe() -> Dictionary:
	return {"key": key, "slot": slot, "mode": String(mode), "replaces": Array(replaces), "fits": Array(fits_profiles)}
