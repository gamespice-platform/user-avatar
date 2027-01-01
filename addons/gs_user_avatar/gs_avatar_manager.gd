@tool
class_name GSAvatarManager
extends Node

## Resolves, validates and publishes avatars; usage in README.md. The node a game adds.
## Server rule: a client's avatar is validated against schema and entitlements, loading no mesh, texture or scene.
## GameSpice User is not imported: [code]gs_user_manager[/code] is found through [GSRegistry] only to keep the profile digest current.

const CHANNEL := "avatar"
const SERVICE := &"gs_avatar_manager"

## GameSpice User's registry name. Looked up, never imported.
const USER_SERVICE := &"gs_user_manager"

## Emitted once an avatar is resolved for a player.
signal avatar_resolved(user_key: String, avatar: GSAvatar)

## Emitted when a player publishes a new one.
signal avatar_published(user_key: String, avatar: GSAvatar)

## Emitted when a stored avatar had to be repaired to fit the current schema.
## Carries what changed, so a game can tell the player.
signal avatar_conformed(user_key: String, changes: PackedStringArray)

## Emitted when a publish is refused. The hook for a moderation log.
signal avatar_refused(user_key: String, reason: String)

@export_group("Content")

## The schema every avatar here is written against. Required.
@export var schema: GSAvatarSchema = null

@export_group("Configuration")

@export var config: GSAvatarConfig = null

## JSON file layered over the exported defaults. Empty disables the file layer.
@export var config_file: String = "user://gs_avatar.json"

@export var load_layered_config: bool = true

@export_group("Wiring")

## Register in [GSRegistry] under [constant SERVICE].
@export var register_service: bool = true

@export var service_scope: StringName = &""

## Where avatars live. Built from the config when left empty.
var store: GSAvatarStore = null

## Resolves part ids to content. Client-side only; a server never needs one.
var catalogue: GSAvatarCatalogue = null

## `func(user_key: String) -> GSAvatar`: the avatar a player with none stored wears. Unset, [method GSAvatarSchema.default_avatar].
## The schema default is one document, so a game that varies its stock look per player (hash the scoped [param user_key], stable across visits) supplies this.
## The result is validated like anything stored; a failure falls back to the default with a log line, as a stock look never justifies leaving somebody undrawn.
var default_avatar_fn: Callable = Callable()

## `func(avatar: GSAvatar) -> GSAvatar`: a document for ANOTHER schema, as this one.
## A member has one site avatar over the site's schema and each game has its own; without this every member arrives as stock.
## Runs before conform and validate. Null, or no function, is the default avatar with no line: unreadable is not an error.
var translate_fn: Callable = Callable()

## user_key -> {avatar, expires_at, active}
var _cache: Dictionary = {}

var _publish_limiter: GSRateLimiter = null
var _registered_name: StringName = &""
var _ready_ok: bool = false

## Publishes refused for entitlement reasons. Watched by an operator.
var refused_count: int = 0


func _ready() -> void:
	if Engine.is_editor_hint():
		return

	var res := await setup()

	if not res.ok:
		GSLog.result(CHANNEL, "avatar manager setup", res)


func setup() -> GSResult:
	if schema == null:
		return GSResult.fail(
			GSError.CODE_INVALID,
			"An avatar manager needs a schema."
		)

	# Validated once, here, rather than on every join. A broken schema is a content
	# error and belongs at startup, where it is one log line instead of one per
	# player.
	var schema_ok := schema.validate_schema()

	if not schema_ok.ok:
		return schema_ok.wrap("The avatar schema is not usable.")

	if config == null:
		config = GSAvatarConfig.new()

	if load_layered_config or config_file != "":
		var loaded := config.load_layered(config_file)
		if not loaded.ok:
			return loaded.wrap("Avatar configuration is not usable.")
	else:
		var valid := config.validate()
		if not valid.ok:
			return valid.wrap("Avatar configuration is not usable.")

	if store == null:
		var built := _build_store()
		if not built.ok:
			return built
		store = built.value

	var opened := await store.open()

	if not opened.ok:
		GSLog.warn(
			CHANNEL,
			"the avatar store did not open; players will get default avatars",
			{"store": store._store_name(), "error": str(opened.error)}
		)

	_publish_limiter = GSRateLimiter.new(
		float(config.publishes_per_minute) / 60.0,
		float(config.publishes_per_minute)
	)

	if register_service:
		_registered_name = (
			GSRegistry.scoped_name(SERVICE, service_scope)
			if service_scope != &"" else SERVICE
		)
		GSRegistry.register(_registered_name, self)

	_ready_ok = true

	GSLog.info(
		CHANNEL,
		"avatar manager ready",
		{"schema": String(schema.id), "config": config.describe_summary()}
	)

	return GSResult.success(null)


func _build_store() -> GSResult:
	match config.backend:
		"memory":
			return GSResult.success(GSAvatarStoreMemory.new())
		"local":
			return GSResult.success(GSAvatarStoreLocal.at(config.directory))
		"backbone":
			# Built from the CONFIG's credential, not one this addon mints; a host sharing one GSHttp across
			# every backbone call assigns `store` directly.
			var backbone := GSAvatarStoreBackbone.at(
				config.backbone_url, config.backbone_token
			)
			backbone.read_only = config.read_only
			return GSResult.success(backbone)

	return GSResult.fail(
		GSError.CODE_INVALID, "Unknown avatar backend.", config.backend
	)


func _exit_tree() -> void:
	if _registered_name != &"":
		GSRegistry.unregister_instance(_registered_name, self)
		_registered_name = &""

	if store != null:
		store.close()


func is_ready() -> bool:
	return _ready_ok


## The avatar a player should be shown as.
## Conforms a stored document when the config allows, and falls back to the schema default rather than nothing: a player must be visible.
# hot-script: rules runs when a figure or look is built or changes. Per-tick work here: WRITE IT IN RUST.
func resolve(
	user_key: String,
	entitlements: GSAvatarEntitlements = null
) -> GSResult:
	if not _ready_ok:
		return GSResult.fail(
			GSError.CODE_STATE, "The avatar manager is not ready yet."
		)

	var cached := _cached(user_key)

	if cached != null:
		avatar_resolved.emit(user_key, cached)
		return GSResult.success(cached)

	var fetched: GSResult = await store.fetch(user_key)

	if not fetched.ok:
		# The store could not answer. A default avatar keeps the player visible;
		# publishing over the top of what could not be read is what would lose it, so
		# nothing is written here.
		GSLog.warn(
			CHANNEL,
			"could not read an avatar; using the default",
			{"key": user_key, "error": str(fetched.error)}
		)
		return _default_for(user_key, false)

	var avatar: GSAvatar = fetched.value

	if avatar == null:
		if not config.allow_default_avatar:
			return GSResult.fail(
				GSError.CODE_STATE,
				"This player has not made an avatar yet.",
				user_key
			)

		return _default_for(user_key)

	if avatar.schema_id != schema.id:
		var translated: Variant = translate_fn.call(avatar) if translate_fn.is_valid() else null

		if not (translated is GSAvatar):
			GSLog.debug(CHANNEL, "an avatar for another schema; using the default", {
				"key": user_key, "schema": String(avatar.schema_id),
			})
			return _default_for(user_key)

		avatar = translated

	if config.conform_on_load:
		var conformed := schema.conform(
			avatar, entitlements if config.enforce_entitlements else null
		)

		if not conformed.ok:
			# Not repairable — a document for another schema entirely. The default is
			# better than refusing the player.
			GSLog.warn(
				CHANNEL,
				"a stored avatar could not be conformed; using the default",
				{"key": user_key, "error": str(conformed.error)}
			)
			return _default_for(user_key)

		var changes: PackedStringArray = conformed.value

		if not changes.is_empty():
			avatar_conformed.emit(user_key, changes)
			GSLog.debug(
				CHANNEL, "conformed a stored avatar",
				{"key": user_key, "changes": ", ".join(changes)}
			)

	var valid := schema.validate(
		avatar, entitlements if config.enforce_entitlements else null
	)

	if not valid.ok:
		GSLog.warn(
			CHANNEL,
			"a stored avatar is not valid; using the default",
			{"key": user_key, "error": str(valid.error)}
		)
		return _default_for(user_key)

	_remember(user_key, avatar, true)
	avatar_resolved.emit(user_key, avatar)

	return GSResult.success(avatar)


## [param remember] false after a failed read: the player's own avatar may be there on the next resolve.
func _default_for(user_key: String, remember: bool = true) -> GSResult:
	var avatar := schema.default_avatar()

	if default_avatar_fn.is_valid():
		var chosen: Variant = default_avatar_fn.call(user_key)

		# Null is "no opinion", not a bad answer: a wrapper forwarding to an unset stock function returns null,
		# and warning for every first-time player would be about a configuration nobody got wrong.
		if chosen == null:
			pass
		elif chosen is GSAvatar and schema.validate(chosen).ok:
			avatar = chosen
		else:
			GSLog.warn(CHANNEL, "the game's default avatar is not valid; using the schema's", {
				"key": user_key,
				"why": str(schema.validate(chosen).error) if chosen is GSAvatar else "not a GSAvatar",
			})

	if remember:
		_remember(user_key, avatar, true)
	avatar_resolved.emit(user_key, avatar)
	return GSResult.success(avatar)


## Accepts an avatar from a player, or refuses it with a reason.
## The trust boundary: structure, schema and entitlements are all checked before anything is stored, and none loads an asset.
# hot-script: rules runs when a figure or look is built or changes. Per-tick work here: WRITE IT IN RUST.
func publish(
	user_key: String,
	avatar: GSAvatar,
	entitlements: GSAvatarEntitlements = null
) -> GSResult:
	if not _ready_ok:
		return GSResult.fail(
			GSError.CODE_STATE, "The avatar manager is not ready yet."
		)

	if avatar == null:
		return GSResult.fail(GSError.CODE_INVALID, "No avatar.")

	if config.read_only:
		return GSResult.fail(
			GSError.CODE_FORBIDDEN, "This server does not store avatars."
		)

	if _publish_limiter != null and not _publish_limiter.allow(user_key):
		var wait := _publish_limiter.retry_after(user_key)
		var error := GSError.make(
			GSError.CODE_RATE_LIMITED,
			"That is too many avatar changes in a row.",
			"retry in %.1fs" % wait
		)
		error.retry_after = wait
		return GSResult.failure(error)

	var valid := schema.validate(
		avatar, entitlements if config.enforce_entitlements else null
	)

	if not valid.ok:
		refused_count += 1
		avatar_refused.emit(user_key, str(valid.error))
		return valid

	var stored: GSResult = await store.store(user_key, avatar)

	if not stored.ok:
		return stored

	_remember(user_key, avatar, true)

	# Keep the profile's digest current, if GameSpice User is installed. This is what lets
	# every other client tell that its cached copy of this player is stale without
	# fetching the document to find out.
	_update_profile_digest(user_key, avatar)

	avatar_published.emit(user_key, avatar)
	return GSResult.success(avatar.digest())


## Writes the avatar's digest into the player's profile, when GameSpice User is present.
## Best-effort: a profile write must not fail an avatar publish.
func _update_profile_digest(user_key: String, avatar: GSAvatar) -> void:
	var users := GSRegistry.get_service(USER_SERVICE)

	if users == null or not users.has_method("save"):
		return

	var cache: Variant = users.get("_cache")

	if not (cache is Dictionary) or not (cache as Dictionary).has(user_key):
		return

	var entry: Variant = (cache as Dictionary)[user_key]

	if not (entry is Dictionary):
		return

	var profile: Variant = (entry as Dictionary).get("profile")

	if profile == null:
		return

	profile.set("avatar_id", avatar.digest())


func _cached(user_key: String) -> GSAvatar:
	if not _cache.has(user_key):
		return null

	var entry: Dictionary = _cache[user_key]

	if not bool(entry["active"]) and Time.get_ticks_msec() > int(entry["expires_at"]):
		_cache.erase(user_key)
		return null

	return entry["avatar"]


func _remember(user_key: String, avatar: GSAvatar, active: bool) -> void:
	_cache[user_key] = {
		"avatar": avatar,
		"active": active,
		"expires_at": Time.get_ticks_msec() + int(config.cache_ttl_sec * 1000.0),
	}

	_evict_if_needed()


func _evict_if_needed() -> void:
	if config.max_cached <= 0 or _cache.size() <= config.max_cached:
		return

	var candidates: Array = []

	for key in _cache:
		var entry: Dictionary = _cache[key]
		if not bool(entry["active"]):
			candidates.append([int(entry["expires_at"]), key])

	candidates.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])

	var excess := _cache.size() - config.max_cached
	var dropped := 0

	for candidate in candidates:
		if dropped >= excess:
			break
		_cache.erase(candidate[1])
		dropped += 1


## Marks a player as gone, starting their cache expiry. An expiry already running is kept, so somebody who
## keeps reconnecting to see the avatar they changed on the site is not held on the old one.
func release(user_key: String) -> void:
	if not _cache.has(user_key):
		return

	var entry: Dictionary = _cache[user_key]
	if not bool(entry["active"]):
		return
	entry["active"] = false
	entry["expires_at"] = Time.get_ticks_msec() + int(config.cache_ttl_sec * 1000.0)


func cached_count() -> int:
	return _cache.size()


func clear_cache() -> void:
	_cache.clear()


func describe() -> Dictionary:
	return {
		"ready": _ready_ok,
		"schema": schema.describe() if schema != null else {},
		"config": config.describe_summary() if config != null else "<none>",
		"store": store.describe() if store != null else {},
		"cached": _cache.size(),
		"refused": refused_count,
	}


func describe_lines() -> PackedStringArray:
	var out := PackedStringArray()

	out.append("avatars      %s" % (
		config.describe_summary() if config != null else "<unconfigured>"
	))
	out.append("schema       %s (%d slots, %d parts)" % [
		schema.id if schema != null else "<none>",
		schema.slots.size() if schema != null else 0,
		schema.parts.size() if schema != null else 0,
	])
	out.append("store        %s" % (
		store._store_name() if store != null else "<none>"
	))
	out.append("cached       %d avatar(s)" % _cache.size())

	if refused_count > 0:
		out.append("refused      %d publish(es)" % refused_count)

	return out
