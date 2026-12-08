class_name RateLimiter
extends RefCounted
## Server side: caps how often each peer may ask for something, so a broken
## or hostile client can't make the server do unbounded work. A token bucket
## per peer: [member burst] requests at once, refilled at [member rate] per
## second. Refusals are counted and logged at most every few seconds.
##
## Limits are set well above what the game itself sends (it never notices
## them); they only stop floods.

const LOG_EVERY_MS := 5000
## Peers not heard from for this long are forgotten (bounds memory).
const FORGET_AFTER_MS := 60000

var name := ""
var rate := 10.0
var burst := 10.0
## Requests refused so far (all peers).
var refused := 0

var _tokens := {}
var _updated_ms := {}
var _refused_since_log := 0
var _last_log_ms := -LOG_EVERY_MS


func _init(p_name: String, p_rate: float, p_burst: float) -> void:
	name = p_name
	rate = p_rate
	burst = p_burst


## True if [param peer_id] may make one more request now (and counts it).
func allow(peer_id: int, now_ms := Time.get_ticks_msec()) -> bool:
	var last: int = _updated_ms.get(peer_id, now_ms)
	var tokens: float = minf(burst, float(_tokens.get(peer_id, burst)) + (now_ms - last) / 1000.0 * rate)
	_updated_ms[peer_id] = now_ms
	if _updated_ms.size() > 64:
		_forget_stale(now_ms)
	if tokens < 1.0:
		_tokens[peer_id] = tokens
		refused += 1
		_refused_since_log += 1
		if now_ms - _last_log_ms >= LOG_EVERY_MS:
			print("[RateLimit] %s: refused %d request(s), latest from peer %d" % [name, _refused_since_log, peer_id])
			_refused_since_log = 0
			_last_log_ms = now_ms
		return false
	_tokens[peer_id] = tokens - 1.0
	return true


func _forget_stale(now_ms: int) -> void:
	for peer_id: int in _updated_ms.keys():
		if now_ms - int(_updated_ms[peer_id]) > FORGET_AFTER_MS:
			_updated_ms.erase(peer_id)
			_tokens.erase(peer_id)
