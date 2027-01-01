@tool
class_name GSAvatarSchema
extends Resource

## What parts exist, which slots they fit, and what a legal avatar looks like.
## A resource, not an enum, so each game ships its own slot set and client and server load the same file.
## A server validates from ids alone (slot, part, entitlement, colour range) and never loads a mesh.

const CHANNEL := "avatar.schema"

## Identifier documents refer to. A document naming a different schema is refused.
@export var id: StringName = &""

## Bumped when slots are added or removed. Advisory; documents are repaired, not
## refused, when they no longer match. See [method conform].
@export var version: int = 1

@export var slots: Array[GSAvatarSlot] = []

@export var parts: Array[GSAvatarPart] = []

var _slots_by_id: Dictionary = {}
var _parts_by_id: Dictionary = {}
var _parts_by_slot: Dictionary = {}
var _built: bool = false


func _build() -> void:
	_slots_by_id.clear()
	_parts_by_id.clear()
	_parts_by_slot.clear()

	for slot in slots:
		if slot == null:
			continue
		if _slots_by_id.has(slot.id):
			GSLog.warn(
				CHANNEL, "duplicate slot id; the later one wins",
				{"id": String(slot.id)}
			)
		_slots_by_id[slot.id] = slot
		_parts_by_slot[slot.id] = []

	for part in parts:
		if part == null:
			continue

		if _parts_by_id.has(part.id):
			GSLog.warn(
				CHANNEL, "duplicate part id; the later one wins",
				{"id": String(part.id)}
			)

		_parts_by_id[part.id] = part

		if _parts_by_slot.has(part.slot):
			(_parts_by_slot[part.slot] as Array).append(part)

	_built = true


func invalidate() -> void:
	_built = false


func slot(id: StringName) -> GSAvatarSlot:
	if not _built:
		_build()
	return _slots_by_id.get(id)


func part(id: StringName) -> GSAvatarPart:
	if not _built:
		_build()
	return _parts_by_id.get(id)


## Every part that fits a slot, retired ones included.
func parts_for(slot_id: StringName) -> Array:
	if not _built:
		_build()
	return _parts_by_slot.get(slot_id, [])


## Parts an editor should offer: fits the slot, not retired, and the player has it.
# hot-script: rules runs when a figure or look is built or changes. Per-tick work here: WRITE IT IN RUST.
func choices_for(
	slot_id: StringName,
	entitlements: GSAvatarEntitlements
) -> Array[GSAvatarPart]:
	var out: Array[GSAvatarPart] = []

	for candidate in parts_for(slot_id):
		var p := candidate as GSAvatarPart

		if p.retired:
			continue

		if p.free or entitlements == null or entitlements.holds(p.id):
			out.append(p)

	return out


## Slots in the order they should be applied. See [member GSAvatarSlot.layer].
func ordered_slots() -> Array[GSAvatarSlot]:
	if not _built:
		_build()

	var out: Array[GSAvatarSlot] = []
	for s in slots:
		if s != null:
			out.append(s)

	out.sort_custom(func(a: GSAvatarSlot, b: GSAvatarSlot) -> bool:
		if a.layer != b.layer:
			return a.layer < b.layer
		# Ties broken by id so the order is stable across machines. Leaving it to
		# array order makes the result depend on how the resource was edited.
		return String(a.id) < String(b.id)
	)

	return out


## Checks the schema itself. Call at startup, not per join.
func validate_schema() -> GSResult:
	if id == &"":
		return GSResult.fail(GSError.CODE_INVALID, "A schema needs an id.")

	if slots.is_empty():
		return GSResult.fail(
			GSError.CODE_INVALID, "A schema needs at least one slot.", String(id)
		)

	if slots.size() > GSAvatar.MAX_SLOTS:
		return GSResult.fail(
			GSError.CODE_QUOTA,
			"A schema may have at most %d slots." % GSAvatar.MAX_SLOTS,
			"%s has %d" % [id, slots.size()]
		)

	if not _built:
		_build()

	for s in slots:
		if s == null:
			return GSResult.fail(
				GSError.CODE_INVALID, "A schema slot is empty.", String(id)
			)

		var checked := s.validate()
		if not checked.ok:
			return checked

		if s.default_part != &"" and not _parts_by_id.has(s.default_part):
			# A default that does not exist means a required slot cannot be repaired,
			# so every document missing it is unusable. Better to fail at startup.
			return GSResult.fail(
				GSError.CODE_INVALID,
				"A slot's default part is not in this schema.",
				"%s wants %s" % [s.id, s.default_part]
			)

		for hidden in s.hides:
			if not _slots_by_id.has(hidden):
				return GSResult.fail(
					GSError.CODE_INVALID,
					"A slot hides a slot that does not exist.",
					"%s hides %s" % [s.id, hidden]
				)

	for p in parts:
		if p == null:
			return GSResult.fail(
				GSError.CODE_INVALID, "A schema part is empty.", String(id)
			)

		var checked_part := p.validate()
		if not checked_part.ok:
			return checked_part

		if not _slots_by_id.has(p.slot):
			return GSResult.fail(
				GSError.CODE_INVALID,
				"A part names a slot that does not exist.",
				"%s wants %s" % [p.id, p.slot]
			)

		if p.fallback_id != &"" and not _parts_by_id.has(p.fallback_id):
			return GSResult.fail(
				GSError.CODE_INVALID,
				"A part's fallback is not in this schema.",
				"%s wants %s" % [p.id, p.fallback_id]
			)

	return GSResult.success(true)


## Whether a document is legal under this schema and these entitlements; loads nothing, so a server runs it on every join.
## Pass [param entitlements] as null to skip the ownership check: right for a client previewing, never on a server.
func validate(
	avatar: GSAvatar,
	entitlements: GSAvatarEntitlements = null
) -> GSResult:
	if avatar == null:
		return GSResult.fail(GSError.CODE_INVALID, "No avatar.")

	var structural := avatar.validate()
	if not structural.ok:
		return structural

	if avatar.schema_id != id:
		return GSResult.fail(
			GSError.CODE_VERSION,
			"That avatar was made for a different schema.",
			"document says '%s', this is '%s'" % [avatar.schema_id, id]
		)

	if not _built:
		_build()

	for slot_id in avatar.filled_slots():
		var s: GSAvatarSlot = _slots_by_id.get(slot_id)

		if s == null:
			return GSResult.fail(
				GSError.CODE_INVALID,
				"That avatar uses a slot this schema does not have.",
				String(slot_id)
			)

		var part_id := avatar.part_in(slot_id)
		var p: GSAvatarPart = _parts_by_id.get(part_id)

		if p == null:
			return GSResult.fail(
				GSError.CODE_INVALID,
				"That avatar uses a part that does not exist.",
				"%s in %s" % [part_id, slot_id]
			)

		if p.slot != slot_id:
			# A part worn in the wrong slot is how a client gets a mesh to appear
			# somewhere it was never authored for, which at best looks broken and at
			# worst is a way to be much harder to see.
			return GSResult.fail(
				GSError.CODE_INVALID,
				"That part does not go in that slot.",
				"%s belongs in %s, not %s" % [part_id, p.slot, slot_id]
			)

		if entitlements != null and not p.free and not entitlements.holds(part_id):
			return GSResult.fail(
				GSError.CODE_FORBIDDEN,
				"You do not have that item.",
				String(part_id)
			)

		var channels: Array = avatar.colours.get(slot_id, [])

		if channels.size() > p.colour_channels:
			return GSResult.fail(
				GSError.CODE_INVALID,
				"That part does not have that many colours.",
				"%s has %d, document carries %d" % [
					part_id, p.colour_channels, channels.size()
				]
			)

	for s in slots:
		if s != null and s.required and not avatar.has_slot(s.id):
			return GSResult.fail(
				GSError.CODE_INVALID,
				"That avatar is missing a required slot.",
				String(s.id)
			)

	return GSResult.success(true)


## Repairs a document instead of refusing it, and reports what changed.
## So a schema change does not break every saved avatar: unknown slots and parts are dropped, missing required slots take their default, lost entitlements fall back.
## Returns the changes so a caller can tell the player.
# hot-script: rules runs when a figure or look is built or changes. Per-tick work here: WRITE IT IN RUST.
func conform(
	avatar: GSAvatar,
	entitlements: GSAvatarEntitlements = null
) -> GSResult:
	if avatar == null:
		return GSResult.fail(GSError.CODE_INVALID, "No avatar.")

	if not _built:
		_build()

	var changes := PackedStringArray()

	if avatar.schema_id != id:
		# A document for another schema cannot be repaired; nothing in it means
		# anything here. This is the one case conform refuses.
		return GSResult.fail(
			GSError.CODE_VERSION,
			"That avatar was made for a different schema.",
			"document says '%s', this is '%s'" % [avatar.schema_id, id]
		)

	for slot_id in avatar.filled_slots():
		var s: GSAvatarSlot = _slots_by_id.get(slot_id)

		if s == null:
			avatar.clear_slot(slot_id)
			changes.append("dropped unknown slot '%s'" % slot_id)
			continue

		var part_id := avatar.part_in(slot_id)
		var p: GSAvatarPart = _parts_by_id.get(part_id)

		var lost := ""

		if p == null:
			lost = "no longer exists"
		elif p.slot != slot_id:
			lost = "does not belong in this slot"
		elif entitlements != null and not p.free and not entitlements.holds(part_id):
			lost = "is not owned"

		if lost != "":
			avatar.clear_slot(slot_id)
			changes.append("removed '%s' from '%s': it %s" % [part_id, slot_id, lost])
			continue

		# Trim colours the part cannot use. Left in place they would fail validation
		# for a document that is otherwise fine.
		var channels: Array = avatar.colours.get(slot_id, [])

		if channels.size() > p.colour_channels:
			channels.resize(p.colour_channels)
			avatar.colours[slot_id] = channels
			changes.append("trimmed colours on '%s'" % slot_id)

	for s in slots:
		if s == null or not s.required or avatar.has_slot(s.id):
			continue

		if s.default_part == &"":
			# validate_schema forbids this, so reaching it means the schema was not
			# validated at startup. Saying so beats producing an avatar that then
			# fails validation for a reason that points at the player.
			return GSResult.fail(
				GSError.CODE_INTERNAL,
				"A required slot has no default; this schema was never validated.",
				String(s.id)
			)

		avatar.set_part(s.id, s.default_part)
		changes.append("filled required slot '%s' with its default" % s.id)

	return GSResult.success(changes)


## A legal avatar with every required slot filled by its default.
func default_avatar() -> GSAvatar:
	var a := GSAvatar.make(id)

	for s in slots:
		if s != null and s.required and s.default_part != &"":
			a.set_part(s.id, s.default_part)

	return a


func describe() -> Dictionary:
	if not _built:
		_build()

	return {
		"id": String(id),
		"version": version,
		"slots": slots.size(),
		"parts": parts.size(),
		"required": ordered_slots().filter(
			func(s: GSAvatarSlot) -> bool: return s.required
		).size(),
	}


func _to_string() -> String:
	return "GSAvatarSchema(%s v%d)" % [id, version]
