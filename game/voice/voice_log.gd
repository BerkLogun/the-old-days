class_name VoiceLog
## Developer diagnostics of the client side of voice chat, prefixed "[Voice]"
## like VoiceService's. Rate-limited per topic: something that goes wrong on
## every packet (a broken sender, a lost microphone) logs once every few
## seconds with a count, never once per frame.

const PREFIX := "[Voice]"
const EVERY_MS := 5000

## topic -> [last log time (ms), times suppressed since]
static var _topics: Dictionary[String, Array] = {}


## Prints [param message] unless [param topic] was logged in the last
## EVERY_MS; then it is only counted, and the count shows next time.
static func note(topic: String, message: String) -> void:
	var now := Time.get_ticks_msec()
	var entry: Array = _topics.get(topic, [-EVERY_MS, 0])
	if now - int(entry[0]) < EVERY_MS:
		entry[1] = int(entry[1]) + 1
		_topics[topic] = entry
		return
	var suppressed := int(entry[1])
	_topics[topic] = [now, 0]
	print("%s %s%s" % [PREFIX, message, " (and %d more)" % suppressed if suppressed > 0 else ""])
