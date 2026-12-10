class_name Downloader
extends Node
## HTTP(S) GETs for the launcher: a small file into memory ([method fetch]) or
## a package onto disk with resume ([method download]). One at a time.
##
## It drives HTTPClient itself instead of using HTTPRequest: HTTPRequest's
## download_file truncates its target when a request starts, so it cannot
## append to a half-finished file, and it only checks a size limit against
## what the server claims. Here every chunk is counted before it is kept.
## Nothing is held in memory but the chunk being written.
##
## Neither call decides which addresses are allowed (https only in release
## builds): that is LauncherConfig and UpdateManifest. Certificates are always
## checked against the system's. Redirects are not followed: the update server
## is one static origin, so a 3xx is reported as an error ("http_302") rather
## than fetched from somewhere the manifest did not name.
##
## Must be inside the scene tree: it waits on process frames, never blocks.

## Real byte counts of the package on disk so far, out of its signed size
## (a resumed download starts above zero).
signal progress(received: int, total: int)
## The bytes are all here; their checksum is being computed.
signal hashing

const READ_CHUNK_BYTES := 1 << 18
## Longest time spent reading before giving the frame back. The launcher runs
## in low processor mode (a frame every few ms), so one chunk per frame would
## cap the download speed; this reads as many as fit.
const FRAME_BUDGET_MSEC := 8
## Internal result of one attempt: the .part was useless, start again from zero.
const RESTART := "restart"

## Seconds without a single byte (while connecting, waiting for the reply or
## reading the body) before a request is given up as "network".
var stall_timeout_sec := 20.0

var _busy := false
var _cancelled := false
## Where body chunks go: the file when set, else _body.
var _file: FileAccess
var _body: PackedByteArray
## Bytes kept so far, and the most that may ever be kept.
var _received := 0
var _limit := 0


## Small GET into memory. Returns {"error": String, "code": String, "body":
## PackedByteArray}. Codes: "" ok, "network", "http_<status>", "too_large",
## "cancelled". A body over [param max_bytes] is refused: at once if the
## server declares it, otherwise at the first byte past the limit.
func fetch(url: String, max_bytes: int) -> Dictionary:
	if _busy:
		return _fail("network", "Another download is still running.", {"body": PackedByteArray()})
	_busy = true
	_cancelled = false
	var result := await _fetch(url, max_bytes)
	_busy = false
	if not result.has("body"):
		result["body"] = PackedByteArray()
	return result


## Downloads to [param dest_path] through dest_path + ".part", resuming an
## existing .part with a Range request. Only a file of exactly [param size]
## bytes with SHA-256 [param sha256] (lowercase hex) ever gets the final name.
## Returns {"error": String, "code": String}. Codes: "" ok, "network",
## "http_<status>", "too_large", "size_mismatch", "hash_mismatch", "io",
## "cancelled".
##
## The .part is kept when the transfer was interrupted (network, cancelled,
## http error, disk error) so the next call resumes; it is deleted when it is
## known to be garbage (too large, wrong size, wrong hash). A resumed file that
## fails the hash is downloaded once more from zero before giving up: the
## .part was stale, which says nothing about the server.
func download(url: String, dest_path: String, size: int, sha256: String) -> Dictionary:
	if _busy:
		return _fail("io", "Another download is still running.")
	_busy = true
	_cancelled = false
	var result := await _download(url, dest_path, size, sha256)
	_busy = false
	return result


## Stops the running fetch or download at its next step; it returns
## "cancelled" and a download keeps its .part.
func cancel() -> void:
	_cancelled = true


func _fetch(url: String, max_bytes: int) -> Dictionary:
	var opened := await _open(url, PackedStringArray())
	if opened["code"] != "":
		return opened
	var client: HTTPClient = opened["client"]
	var status := client.get_response_code()
	if status != HTTPClient.RESPONSE_OK:
		client.close()
		return _http_failure(status)
	var declared := client.get_response_body_length()
	if declared > max_bytes:
		client.close()
		return _fail("too_large", "The update service sent more data than expected.")
	_file = null
	_body = PackedByteArray()
	_received = 0
	_limit = max_bytes
	var code := await _read_body(client)
	var body := _body
	_body = PackedByteArray()
	var cut_short := client.get_status() == HTTPClient.STATUS_CONNECTION_ERROR \
			or (declared >= 0 and _received < declared)
	client.close()
	match code:
		"too_large":
			return _fail("too_large", "The update service sent more data than expected.")
		"cancelled":
			return _fail("cancelled", "Cancelled.")
	if code != "" or cut_short:
		return _fail("network", "The connection to the update service was lost.")
	return {"error": "", "code": "", "body": body}


func _download(url: String, dest_path: String, size: int, sha256: String) -> Dictionary:
	var part_path := dest_path + ".part"
	if size <= 0:
		return _fail("size_mismatch", "The download has no valid size.")
	if DirAccess.make_dir_recursive_absolute(dest_path.get_base_dir()) != OK:
		return _fail("io", "Could not create the downloads folder.")
	if FileAccess.file_exists(dest_path):
		# Finished earlier (the launcher was closed before it was used).
		if _file_size(dest_path) == size and await _hash(dest_path) == sha256:
			progress.emit(size, size)
			return _ok()
		DirAccess.remove_absolute(dest_path)

	var result := await _attempt(url, part_path, size, sha256, true)
	if result["code"] == RESTART:
		result = await _attempt(url, part_path, size, sha256, false)
	if result["code"] != "":
		return result
	if DirAccess.rename_absolute(part_path, dest_path) != OK:
		return _fail("io", "Could not save the download.")
	return _ok()


## One request. With [param resume], continues the .part if there is one;
## answers RESTART when that .part turned out to be unusable (it is gone by
## then). Without, starts from an empty file.
func _attempt(url: String, part_path: String, size: int, sha256: String, resume: bool) -> Dictionary:
	var offset := _file_size(part_path) if resume else 0
	if offset > size or (offset == 0 and FileAccess.file_exists(part_path)):
		DirAccess.remove_absolute(part_path)
		offset = 0
	if offset == size:
		# Everything arrived last time, only the check and rename are left.
		progress.emit(size, size)
		return await _verify(part_path, size, sha256, true)

	var headers := PackedStringArray()
	if offset > 0:
		headers.append("Range: bytes=%d-" % offset)
	var opened := await _open(url, headers)
	if opened["code"] != "":
		return opened
	var client: HTTPClient = opened["client"]
	var status := client.get_response_code()
	var declared := client.get_response_body_length()
	if status == HTTPClient.RESPONSE_OK:
		# No Range asked, or the server ignores Range: the whole file follows.
		offset = 0
	elif status == HTTPClient.RESPONSE_PARTIAL_CONTENT and offset > 0:
		if not _is_expected_range(client, offset, size):
			# Not the bytes that were asked for, or of a file of another size.
			client.close()
			DirAccess.remove_absolute(part_path)
			return _fail(RESTART, "")
	elif status == HTTPClient.RESPONSE_REQUESTED_RANGE_NOT_SATISFIABLE and offset > 0:
		# The server's file is shorter than the .part: the .part is bogus.
		client.close()
		DirAccess.remove_absolute(part_path)
		return _fail(RESTART, "")
	else:
		client.close()
		return _http_failure(status)
	if declared >= 0 and offset + declared != size:
		# The server says so itself: this is not the file the manifest signed.
		client.close()
		DirAccess.remove_absolute(part_path)
		if offset + declared > size:
			return _fail("too_large", "The download is larger than the signed release.")
		return _fail("size_mismatch", "The download is smaller than the signed release.")

	_file = FileAccess.open(part_path, FileAccess.READ_WRITE if offset > 0 else FileAccess.WRITE)
	if _file == null:
		client.close()
		return _fail("io", "Could not write to the downloads folder.")
	_file.seek_end()
	_received = offset
	_limit = size
	progress.emit(_received, size)
	var code := await _read_body(client)
	# CONNECTED = the server finished its reply; anything else = it went away.
	var finished := client.get_status() == HTTPClient.STATUS_CONNECTED
	client.close()
	_file.close()
	_file = null
	match code:
		"too_large":
			DirAccess.remove_absolute(part_path)
			return _fail("too_large", "The download is larger than the signed release.")
		"io":
			return _fail("io", "Could not write the download to disk. Is the disk full?")
		"cancelled":
			return _fail("cancelled", "Download cancelled.")
		"network":
			return _fail("network", "The download stopped: no data from the server.")
	if _received < size:
		if finished:
			DirAccess.remove_absolute(part_path)
			return _fail("size_mismatch", "The download is smaller than the signed release.")
		return _fail("network", "The connection was lost during the download.")
	return await _verify(part_path, size, sha256, offset > 0)


## SHA-256 of a file, computed on a worker thread: hashing a whole package
## takes long enough to freeze the window otherwise.
func _hash(path: String) -> String:
	hashing.emit()
	var thread := Thread.new()
	thread.start(FileHash.sha256.bind(path))
	while thread.is_alive() and is_inside_tree():
		await get_tree().process_frame
	return thread.wait_to_finish()


## The finished .part against the signed size and hash. Deletes it when wrong.
func _verify(part_path: String, size: int, sha256: String, resumed: bool) -> Dictionary:
	if _file_size(part_path) != size:
		DirAccess.remove_absolute(part_path)
		return _fail("size_mismatch", "The download does not have the signed size.")
	if await _hash(part_path) != sha256:
		DirAccess.remove_absolute(part_path)
		if resumed:
			return _fail(RESTART, "")
		return _fail("hash_mismatch", "The download is damaged or is not the signed release.")
	return _ok()


## Connects, sends the GET and waits for the reply's headers. Returns
## {"code": "", "client": HTTPClient} or a failure.
func _open(url: String, extra_headers: PackedStringArray) -> Dictionary:
	var target := _split_url(url)
	if target.is_empty():
		return _fail("network", "The download address is not valid.")
	var client := HTTPClient.new()
	client.read_chunk_size = READ_CHUNK_BYTES
	var tls: TLSOptions = TLSOptions.client() if target["tls"] else null
	if client.connect_to_host(target["host"], target["port"], tls) != OK:
		return _fail("network", "Could not connect to the update service.")
	var code := await _poll_until(client, [HTTPClient.STATUS_CONNECTED])
	if code == "":
		# identity: the byte counts and the hash are of the file as stored.
		var headers := PackedStringArray(["Accept-Encoding: identity",
				"User-Agent: TheOldDaysLauncher/" + LauncherConfig.launcher_version()])
		headers.append_array(extra_headers)
		if client.request(HTTPClient.METHOD_GET, target["path"], headers) != OK:
			code = "network"
	if code == "":
		code = await _poll_until(client, [HTTPClient.STATUS_BODY, HTTPClient.STATUS_CONNECTED])
	if code == "" and not client.has_response():
		code = "network"
	if code != "":
		client.close()
		if code == "cancelled":
			return _fail("cancelled", "Cancelled.")
		return _fail("network", "Could not reach the update service. Check your internet connection.")
	return {"error": "", "code": "", "client": client}


## Polls until the client reaches one of [param wanted]. "" when it does,
## else "network" (failed or stalled) or "cancelled".
func _poll_until(client: HTTPClient, wanted: Array[int]) -> String:
	var started := Time.get_ticks_msec()
	while true:
		client.poll()
		var status := client.get_status()
		if status in wanted:
			return ""
		if status in [HTTPClient.STATUS_DISCONNECTED, HTTPClient.STATUS_CANT_RESOLVE, HTTPClient.STATUS_CANT_CONNECT,
				HTTPClient.STATUS_CONNECTION_ERROR, HTTPClient.STATUS_TLS_HANDSHAKE_ERROR]:
			return "network"
		if Time.get_ticks_msec() - started > stall_timeout_sec * 1000.0:
			return "network"
		if not await _next_frame():
			return "cancelled"
	return ""


## Reads the reply's body into the file or the buffer until it ends. "" when
## the stream ended (the caller checks whether that was all of it), else
## "too_large", "io", "network" (stalled) or "cancelled".
func _read_body(client: HTTPClient) -> String:
	var last_data := Time.get_ticks_msec()
	while true:
		if _cancelled:
			return "cancelled"
		var frame_started := Time.get_ticks_msec()
		while client.get_status() == HTTPClient.STATUS_BODY and Time.get_ticks_msec() - frame_started < FRAME_BUDGET_MSEC:
			client.poll()
			var chunk := client.read_response_body_chunk()
			if chunk.is_empty():
				break
			last_data = Time.get_ticks_msec()
			# Counted before it is kept: the limit holds whatever the headers said.
			if _received + chunk.size() > _limit:
				return "too_large"
			if _file == null:
				_body.append_array(chunk)
			elif not _file.store_buffer(chunk):
				return "io"
			_received += chunk.size()
		if _file != null:
			progress.emit(_received, _limit)
		if client.get_status() != HTTPClient.STATUS_BODY:
			return ""
		if Time.get_ticks_msec() - last_data > stall_timeout_sec * 1000.0:
			return "network"
		if not await _next_frame():
			return "cancelled"
	return ""


## Waits one frame. False when the wait should end the request: cancelled, or
## this node left the tree.
func _next_frame() -> bool:
	if _cancelled or not is_inside_tree():
		return false
	await get_tree().process_frame
	return not _cancelled


## True when a 206 reply carries exactly "bytes <offset>-<size - 1>/<size>".
func _is_expected_range(client: HTTPClient, offset: int, size: int) -> bool:
	var headers := client.get_response_headers_as_dictionary()
	for header: String in headers:
		if header.to_lower() == "content-range":
			return str(headers[header]).strip_edges() == "bytes %d-%d/%d" % [offset, size - 1, size]
	return false


## {"tls": bool, "host": String, "port": int, "path": String}, or empty if
## the address is not http(s)://host[:port][/path].
static func _split_url(url: String) -> Dictionary:
	var tls := url.begins_with("https://")
	if not tls and not url.begins_with("http://"):
		return {}
	var rest := url.trim_prefix("https://" if tls else "http://")
	var slash := rest.find("/")
	var host := rest if slash < 0 else rest.substr(0, slash)
	var port := 443 if tls else 80
	var colon := host.rfind(":")
	if colon >= 0:
		port = host.substr(colon + 1).to_int() if host.substr(colon + 1).is_valid_int() else 0
		host = host.substr(0, colon)
	if host.is_empty() or port <= 0 or port > 65535:
		return {}
	return {"tls": tls, "host": host, "port": port, "path": "/" if slash < 0 else rest.substr(slash)}


static func _file_size(path: String) -> int:
	var file := FileAccess.open(path, FileAccess.READ)
	return 0 if file == null else file.get_length()


static func _ok() -> Dictionary:
	return {"error": "", "code": ""}


static func _fail(code: String, message: String, extra := {}) -> Dictionary:
	var result := {"error": message, "code": code}
	result.merge(extra)
	return result


static func _http_failure(status: int) -> Dictionary:
	if status >= 300 and status < 400:
		return _fail("http_%d" % status, "The update service redirected the download, which this launcher does not follow.")
	if status == HTTPClient.RESPONSE_NOT_FOUND:
		return _fail("http_404", "The file is not on the update service.")
	return _fail("http_%d" % status, "The update service answered with an error (%d)." % status)
