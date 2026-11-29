class_name GSAvatarLookResolver
extends RefCounted

## Turns a look into what is worn. Later steps win: base defaults, the member's look (where the base allows it),
## the game's rules, then a server override. [method pick] walks the fallback chain (team, member, default pack)
## and ends in no visual: an invisible player, never an error, so a game with no avatar content still runs.

const CHANNEL := "avatar.bases"

## Where a resolved look came from.
const SOURCE_NONE := &"none"

## The outcome: everything [GSAvatarAssembler] needs, and nothing it must look up.
class Resolved extends RefCounted:
	## False for no visual; then every other field is empty.
	var visual: bool = false
	var source: StringName = &"none"
	var base: GSAvatarBase = null
	## Part slot to [GSAvatarBasePart].
	var parts: Dictionary = {}
	## Colour target to [Color].
	var colours: Dictionary = {}
	var decals: Array[Dictionary] = []
	## Cosmetic action set to play over the base's clips; empty keeps the base's.
	var anim_set: String = ""
	var emotes: PackedStringArray = PackedStringArray()
	## What was dropped and why, for logs and tests.
	var notes: PackedStringArray = PackedStringArray()
	## Identifies the merged mesh: base, parts, colours and decals. Equal looks share one mesh.
	var mesh_hash: String = ""

	func describe() -> Dictionary:
		var keys := {}
		for slot: String in parts:
			keys[slot] = (parts[slot] as GSAvatarBasePart).key
		return {
			"visual": visual, "source": String(source), "base": base.key if base != null else "", "parts": keys,
			"anim_set": anim_set, "notes": Array(notes), "hash": mesh_hash.substr(0, 12),
		}


var bundle: GSAvatarBundle
var policy: GSAvatarGamePolicy


func _init(p_bundle: GSAvatarBundle = null, p_policy: GSAvatarGamePolicy = null) -> void:
	bundle = p_bundle if p_bundle != null else GSAvatarBundle.new()
	policy = p_policy if p_policy != null else GSAvatarGamePolicy.new()


## The first candidate that resolves, else no visual. [param candidates] is [code][[source, look], ...][/code] in order
## (e.g. [code]&"team"[/code], [code]&"member"[/code], [code]&"default"[/code]); a look is a [GSAvatarLook], its dictionary, or null.
## Always succeeds; a candidate that fails is logged and skipped.
func pick(candidates: Array, override: GSAvatarLook = null) -> Resolved:
	for entry: Variant in candidates:
		if not entry is Array or (entry as Array).size() < 2:
			continue
		var look: Variant = entry[1]
		if not look is GSAvatarLook:
			var parsed := GSAvatarLook.from_dict(look)
			if not parsed.ok:
				GSLog.info(CHANNEL, "%s look unreadable: %s" % [str(entry[0]), parsed.error.message])
				continue
			look = parsed.value
		if (look as GSAvatarLook).is_empty() and (override == null or override.is_empty()):
			continue
		var r := resolve(look, override)
		if r.ok:
			(r.value as Resolved).source = StringName(str(entry[0]))
			return r.value
		GSLog.info(CHANNEL, "%s look not worn: %s" % [str(entry[0]), r.error.message])
	GSLog.info(CHANNEL, "no avatar resolves; the player has no visual")
	return none()


static func none() -> Resolved:
	return Resolved.new()


## One look on its base, or why not. Parts the member may not wear are dropped (noted), not fatal;
## an unknown, forbidden or off-app base, or a look over the part cap, fails.
func resolve(look: GSAvatarLook, override: GSAvatarLook = null) -> GSResult:
	var key := override.base_key if override != null and not override.is_empty() else look.base_key
	var base := bundle.base(key)
	if base == null:
		return GSResult.fail(GSError.CODE_INVALID, "avatar base %s is not known" % key)
	if not base.serves(policy.app_id) or not policy.allows_base(key):
		return GSResult.fail(GSError.CODE_FORBIDDEN, "avatar base %s is not allowed in this game" % key)
	var out := Resolved.new()
	out.visual = true
	out.source = &"member"
	out.base = base
	for slot: String in base.default_parts:
		if base.policy(GSAvatarBasePart.POLICY_SLOT.get(slot, "accessories")) != GSAvatarBase.OFF:
			_wear(out, slot, base.default_parts[slot], false)
	for slot: String in look.parts:
		var mode := base.policy(GSAvatarBasePart.POLICY_SLOT.get(slot, "accessories"))
		if mode == GSAvatarBase.ALLOWED:
			_wear(out, slot, look.parts[slot], true)
		else:
			out.notes.append("%s: base %s keeps it %s" % [slot, base.key, mode])
	for slot: String in policy.forced_parts:
		_wear(out, slot, policy.forced_parts[slot], false)
	for slot: String in out.parts.keys():
		if policy.off_slots.has(slot) or policy.off_slots.has(GSAvatarBasePart.POLICY_SLOT.get(slot, "")):
			out.parts.erase(slot)
	if override != null:
		for slot: String in override.parts:
			_wear(out, slot, override.parts[slot], false)
	_colours(out, base, look, override)
	if base.policy("makeup") == GSAvatarBase.ALLOWED:
		out.decals = look.decals.duplicate(true)
	if base.policy("emotes") == GSAvatarBase.ALLOWED:
		out.emotes = look.emotes.duplicate()
	if base.anim_override and policy.anim_override and base.policy("animations") == GSAvatarBase.ALLOWED:
		out.anim_set = look.anim_set
	elif look.anim_set != "":
		out.notes.append("animations: override forbidden by %s" % ("the base" if not base.anim_override else "the game"))
	if override != null and override.anim_set != "":
		out.anim_set = override.anim_set
	if policy.max_parts > 0 and out.parts.size() > policy.max_parts:
		return GSResult.fail(GSError.CODE_QUOTA, "avatar look wears %d parts, the game allows %d" % [out.parts.size(), policy.max_parts])
	out.mesh_hash = mesh_hash(out)
	return GSResult.success(out)


## The merged mesh's cache key: what changes geometry or colour, sorted, hashed.
static func mesh_hash(r: Resolved) -> String:
	var parts := PackedStringArray()
	for slot: String in r.parts:
		parts.append("%s=%s" % [slot, (r.parts[slot] as GSAvatarBasePart).key])
	parts.sort()
	var cols := PackedStringArray()
	for k: String in r.colours:
		cols.append("%s=%s" % [k, (r.colours[k] as Color).to_html(false)])
	cols.sort()
	var decals := PackedStringArray()
	for d: Dictionary in r.decals:
		decals.append("%s=%s=%s" % [d["slot"], d["key"], "" if d.get("colour") == null else (d["colour"] as Color).to_html(false)])
	var text := "%s|%s|%s|%s|%s" % [r.base.key, r.base.content.get("sha256", ""), ",".join(parts), ",".join(cols), ",".join(decals)]
	return text.sha256_text()


## Wears [param key] in [param slot] if the part exists, fits the base's rig and the game allows it; else notes why.
func _wear(out: Resolved, slot: String, key: Variant, by_member: bool) -> void:
	if key == null:
		# The member (or a rule) wears nothing here.
		var _gone := out.parts.erase(slot)
		return
	var part := bundle.part(key)
	var why := ""
	if part == null:
		why = "unknown part"
	elif part.slot != slot:
		why = "part is for slot %s" % part.slot
	elif not part.fits(out.base.rig_profile):
		why = "does not fit rig %s" % out.base.rig_profile
	elif part.app_id != "" and part.app_id != policy.app_id:
		why = "scoped to another app"
	elif by_member and not policy.allows_part(key):
		why = "switched off in this game"
	if why != "":
		out.notes.append("%s=%s: %s" % [slot, key, why])
		return
	out.parts[slot] = part


func _colours(out: Resolved, base: GSAvatarBase, look: GSAvatarLook, override: GSAvatarLook) -> void:
	out.colours = base.default_colours.duplicate()
	for target: String in look.colours:
		# A target named after a base slot follows that slot; any other colour is clothing.
		var slot := target if GSAvatarBase.SLOTS.has(target) else "clothing"
		if base.policy(slot) == GSAvatarBase.ALLOWED:
			out.colours[target] = look.colours[target]
		else:
			out.notes.append("colour %s: base keeps it" % target)
	if override != null:
		out.colours.merge(override.colours, true)
