class_name GSAvatarContentFetcher
extends RefCounted

## Downloads the avatar and action files a server requires into a [GSAvatarContentCache] before the
## client connects. Every required id must be listed by the site and arrive verified, or [method prepare]
## fails and the gate stays held; files load via [GLTFDocument], so there is no pack to leak.

signal failed(error: GSError)

const CHANNEL := "avatar.fetch"

## The gate reason held while files arrive.
const REASON := &"avatar_content"

## Most ids one server may require; a hostile advertisement cannot queue thousands.
const MAX_REQUIRED := 64

## Mirror copies tried before the origin, at most this many per file.
const MAX_MIRRORS_PER_FILE := 4

var http: GSHttp = null
var cache := GSAvatarContentCache.new()
var gate: GSLoadGate = null

## Optional [code]func(url: String) -> PackedStringArray[/code] of mirror copies to try first,
## usually GameSpice Cloud's [code]GSCloudClient.mirror_alternatives[/code]. Every copy is hash-checked
## by the cache, so a mirror can only fail a download; the origin url is always tried last.
var mirror_alternatives_fn: Callable = Callable()

## Download to a [code].part[/code] file keyed by sha256 and continue it with a Range request
## after an interruption; off reads each file into memory in one request.
var resume := true

## directory/sha256 -> the fetcher and the client downloading that file. Equipped actions often share one
## clip under several content ids, and two downloads into one partial spoil each other.
static var _writer: Dictionary[String, WeakRef] = {}
static var _writer_http: Dictionary[String, WeakRef] = {}
## directory/sha256 -> the kept file those bytes last ended up in.
static var _arrived: Dictionary[String, String] = {}


## Fetches the library, then every missing file in [param required]. Success value is the
## number of files downloaded (zero when all were already kept).
func prepare(base_url: String, server_id: int, required: Array) -> GSResult:
	var ids := _clean_ids(required)
	if not ids.ok:
		return _fail(ids.error)
	if (ids.value as Array).is_empty():
		return GSResult.success(0)
	if http == null:
		return _fail(GSError.make(GSError.CODE_STATE, "no HTTP client to fetch avatar content with"))

	if gate != null and is_instance_valid(gate):
		gate.hold(REASON, "Downloading avatars")
	var lib := await http.get_json("%s/api/avatar/v1/library?server=%d" % [base_url.trim_suffix("/"), server_id])
	if not lib.ok:
		return _fail(lib.error, "reading the avatar library")
	return await fetch_rows(rows_for(lib.value, ids.value))


## The library rows (avatars, actions, wearables) that carry a file, keyed by content id.
static func index_library(library: Variant) -> Dictionary:
	var out := {}
	if not library is Dictionary:
		return out
	for key in ["avatars", "actions", "wearables"]:
		var list: Variant = (library as Dictionary).get(key, [])
		if not list is Array:
			continue
		for row in list:
			if row is Dictionary and row.get("url") is String and row.get("contentId") is String:
				out[row["contentId"]] = row
	return out


## The rows for [param ids]; an id the library does not list becomes a row with no url, which
## [method fetch_rows] refuses by name.
static func rows_for(library: Variant, ids: Array) -> Array:
	var index := index_library(library)
	var rows := []
	for id in ids:
		rows.append(index.get(id, {"contentId": id}))
	return rows


## Downloads and keeps every row not already cached. Holds the gate for the duration and
## releases it only if all succeed.
func fetch_rows(rows: Array) -> GSResult:
	if gate != null and is_instance_valid(gate):
		gate.hold(REASON, "Downloading avatars")
	var todo := []
	for row in rows:
		var id := String(row.get("contentId", ""))
		var url := String(row.get("url", ""))
		if url == "":
			return _fail(GSError.make(GSError.CODE_INVALID, "the server requires %s but the library does not list it" % id))
		if not (url.begins_with("https://") or url.begins_with("http://")):
			return _fail(GSError.make(GSError.CODE_INVALID, "avatar content %s has a non-http url" % id))
		if int(row.get("size", -1)) <= 0 or int(row.get("size", -1)) > GSAvatarContentCache.MAX_BYTES:
			return _fail(GSError.make(GSError.CODE_INTEGRITY, "avatar content %s has an unusable size" % id))
		if not cache.has(row):
			todo.append(row)

	var done := 0
	for row in todo:
		_progress(done, todo.size(), String(row["contentId"]))
		var kept := await _download(row)
		if not kept.ok:
			return _fail(kept.error, "downloading %s" % row["contentId"])
		done += 1
	# The cache writes under user://; a browser keeps that in memory until synced.
	if done > 0:
		GSWeb.sync_filesystem()
	if gate != null and is_instance_valid(gate):
		gate.release(REASON)
	return GSResult.success(done)


## The mirror copies of [param url] worth trying (https only, capped), then the origin.
func urls_for(url: String) -> PackedStringArray:
	var out := PackedStringArray()
	if mirror_alternatives_fn.is_valid():
		var alt: Variant = mirror_alternatives_fn.call(url)
		if alt is PackedStringArray or alt is Array:
			for u in alt:
				if u is String and u.begins_with("https://") and u != url and out.size() < MAX_MIRRORS_PER_FILE:
					out.append(u)
	out.append(url)
	return out


## [method urls_for] the row's url, then the site's own copy of the same bytes (`siteUrl`), which a browser
## can read when the CDN's answer carries no CORS header.
func _copies_of(url: String, site: Variant) -> PackedStringArray:
	var urls := urls_for(url)
	if site is String and (site.begins_with("https://") or site.begins_with("http://")) and not urls.has(site):
		urls.append(site)
	return urls


## Tries each url in turn until one delivers bytes the cache accepts. One download at a time per
## file: whoever wants the same bytes meanwhile waits and keeps a copy of them.
func _download(row: Dictionary) -> GSResult:
	var last := GSResult.fail(GSError.CODE_STATE, "no url to download from")
	var sha := String(row.get("sha256", "")).to_lower()
	var file := cache.directory.path_join(sha)
	while _is_being_written(file):
		await (Engine.get_main_loop() as SceneTree).process_frame
	var twin: String = _arrived.get(file, "")
	if twin != "" and FileAccess.file_exists(twin) and GSPaths.file_size(twin) == int(row["size"]):
		last = cache.store(row, FileAccess.get_file_as_bytes(twin))
		if last.ok:
			return last
	_writer[file] = weakref(self)
	_writer_http[file] = weakref(http)
	for url in _copies_of(String(row["url"]), row.get("siteUrl")):
		last = await _download_from(row, url)
		if last.ok:
			if _arrived.size() > 1024:
				_arrived.clear()
			_arrived[file] = String(last.value)
			break
		GSLog.debug(CHANNEL, "%s from %s: %s" % [row["contentId"], url, last.error.message])
	var _was := _writer.erase(file)
	return last


## Whether a live download owns [param file]. One whose fetcher or client was freed never finishes.
static func _is_being_written(file: String) -> bool:
	return _writer.has(file) and _writer[file].get_ref() != null and _writer_http[file].get_ref() != null


func _download_from(row: Dictionary, url: String) -> GSResult:
	var size := int(row["size"])
	if not resume:
		var got := await http.get_bytes(url, {}, size)
		return cache.store(row, got.value) if got.ok else got
	var sha := String(row.get("sha256", "")).to_lower()
	if sha.length() != 64 or not sha.is_valid_hex_number():
		return GSResult.fail(GSError.CODE_INTEGRITY, "avatar content has no usable sha256", String(row["contentId"]))
	# Keyed by hash, so a resumed transfer can only ever be continued with the same file's bytes.
	var part := "%s/%s.part" % [cache.directory, sha]
	var have := GSPaths.file_size(part) if FileAccess.file_exists(part) else 0
	if have > size:
		DirAccess.remove_absolute(part)
		have = 0
	if have < size:
		# Capped at what is left of the declared size, so a hostile copy cannot stream forever.
		var dl := await http.download_to_file(url, part, have, {}, size - have)
		if not dl.ok:
			return dl
	if GSPaths.file_size(part) != size:
		DirAccess.remove_absolute(part)
		return GSResult.fail(GSError.CODE_INTEGRITY, "avatar content arrived at the wrong size", String(row["contentId"]))
	var kept := cache.store(row, FileAccess.get_file_as_bytes(part))
	DirAccess.remove_absolute(part)
	if not kept.ok and have > 0:
		# The kept prefix may have come from a copy that went bad; one clean try settles it.
		return await _download_from(row, url)
	return kept


func _clean_ids(required: Array) -> GSResult:
	if required.size() > MAX_REQUIRED:
		return GSResult.fail(GSError.CODE_INVALID, "the server requires too many avatar files", str(required.size()))
	var out := []
	for id in required:
		if not id is String or not GSAvatarContentCache.is_content_id(id):
			return GSResult.fail(GSError.CODE_INVALID, "the server advertised a malformed content id", str(id).left(64))
		if not out.has(id):
			out.append(id)
	return GSResult.success(out)


func _progress(done: int, total: int, id: String) -> void:
	if gate != null and is_instance_valid(gate):
		gate.set_progress(float(done) / maxf(1.0, float(total)), "Downloading %s (%d of %d)" % [id, done + 1, total])


## The gate stays held, with the reason as its text: the caller does not connect.
func _fail(err: GSError, context: String = "") -> GSResult:
	var res := GSResult.failure(err)
	if context != "":
		res = res.wrap(context)
	GSLog.warn(CHANNEL, str(res.error))
	if gate != null and is_instance_valid(gate):
		gate.set_progress(gate.progress(), "Could not load avatars: %s" % res.error.message)
	failed.emit(res.error)
	return res
