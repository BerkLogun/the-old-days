#!/usr/bin/env bash
# Text chat over real ENet connections (tests/chat_probe.gd runs the real
# game on every process and logs every chat line it gets).
#
#   tests/run_chat_test.sh [path-to-godot]
#
# a) Listen server (port 7831): Host + Alice + Bob all chat at the same
#    moments (so the server's order is what decides); Alice runs /help, an
#    unknown command, a message with "/" inside, /probe_echo, /probe_admin
#    (refused) and forges the server-only chat RPCs; Bob runs /probe_echo;
#    the host runs /help and /probe_admin (allowed for the listen host).
# b) Dedicated server (port 7832, --server --stop-file): Alice, Bob and Cem
#    chat; Cem quits at 8 s while Alice and Bob keep chatting; Late joins at
#    about 13 s and chats with them; Alice forges RPCs, Bob runs commands.
# /probe_echo and /probe_admin are test-only SERVER commands the probe
# registers on every machine (never in game code).
# Checks (both runs):
#   - every player gets every message and notice the server accepted while
#     they were in, exactly once, in the server's order, under the name the
#     sender joined with (the mid-chat leaver: an in-order prefix up to its
#     own last message); late joiners get nothing from before they joined
#   - the server logs one "[Chat] name: text" per message sent, nothing more
#   - forged authority-only RPCs are refused by the engine on the server
#     (the only whitelisted engine errors) and show up nowhere
#   - command answers reach only the one who typed the command; /help and
#     unknown commands never reach the network; server commands do, with the
#     server deciding the permission
#   - joined / left notices; no errors anywhere; the dedicated server has no
#     chat box, keeps no history, and exits with 0 after the stop file
set -u
. "$(dirname "$0")/log_errors.sh"

GODOT="${1:-/Applications/Godot.app/Contents/MacOS/Godot}"
PROJECT="$(cd "$(dirname "$0")/.." && pwd)"
LOGS="$(mktemp -d)"
FAILURES=0
PIDS=()

start() { # name, args...
	local name=$1
	shift
	"$GODOT" --headless --path "$PROJECT" res://tests/chat_probe.tscn \
		-- --name="$name" "$@" >"$DIR/$name.log" 2>&1 &
	LAST_PID=$!
	PIDS+=($LAST_PID)
}
cleanup() { kill -9 "${PIDS[@]}" 2>/dev/null; [ -n "${WATCHDOG:-}" ] && stop_watchdog; }
trap cleanup EXIT
# Watchdog: if a game process fails to start (e.g. a script error), nothing
# would ever quit; give up after $1 s instead of hanging.
watchdog() {
	# "&&": stopping it (killing the sleep) must not run the timeout branch.
	( sleep "$1" && { echo "Timed out after $1 s; killing the game processes." >&2; pkill -9 -P $$; } ) &
	WATCHDOG=$!
	disown "$WATCHDOG"  # no "Terminated" job notice when it is stopped
}
stop_watchdog() { # the subshell first, then its sleep (or it would linger)
	local sleeper
	sleeper=$(pgrep -P "$WATCHDOG")
	kill "$WATCHDOG" 2>/dev/null
	[ -n "$sleeper" ] && kill $sleeper 2>/dev/null
	WATCHDOG=""
}

ok() { echo "  [ok] $1"; }
fail() { echo "  [FAIL] $1"; FAILURES=$((FAILURES + 1)); }
check() { if [ "$1" -eq 0 ]; then ok "$2"; else fail "$2"; fi; }

self_id() { grep -m1 '^\[Chat self\]' "$DIR/$1.log" | sed -E 's/.*id=([0-9]+).*/\1/'; }

# What player ID should have got, from the server's log, in order: "P|name:
# text" for messages, "S|text" for notices; from its "joined as" line (the
# listen host: from the start) to its "left" line.
expected_lines() { # server-name, player-id
	awk -v id="$2" '
		BEGIN { inside = (id == 1) }
		/^\[Network [a-z]+ [0-9]+\] player [0-9]+ joined as / { if ($5 == id) inside = 1 }
		/^\[Network [a-z]+ [0-9]+\] player [0-9]+ left$/ { if ($5 == id) exit }
		/^\[Chat\] / {
			line = substr($0, 8)
			if (!inside || line ~ / ran \// || line ~ /^refused /) next
			print (line ~ /^[^ :]+: / ? "P|" : "S|") line
		}' "$DIR/$1.log"
}
# What a probe got, in the same form (command answers left out).
actual_lines() { # name
	awk '/^\[Chat got\] / {
		kind = $3; sub(/^kind=/, "", kind)
		name = $5; sub(/^name=/, "", name)
		text = substr($0, index($0, " text=") + 6)
		if (kind == "PLAYER") print "P|" name ": " text
		else if (kind == "SYSTEM") print "S|" text
	}' "$DIR/$1.log"
}
# Up to the last message: notices after the chatting stopped ("X left." while
# everyone quits) race with the observer's own quitting.
to_last_message() { awk '{ a[NR] = $0; if ($0 ~ /^P\|/) last = NR } END { for (i = 1; i <= last; i++) print a[i] }'; }
# The server's player messages, "name: text".
server_messages() { expected_lines "$1" 1 | grep '^P|' | cut -c3- ; }
# Everything the probes sent, "name: text".
sent_messages() { # names...
	for name in "$@"; do
		grep '^\[Chat sent\] ' "$DIR/$name.log" | sed "s/^\[Chat sent\] /$name: /"
	done
}
# Command answers a probe got: "KIND first line".
command_lines() { # name
	grep '^\[Chat got\] kind=COMMAND_' "$DIR/$1.log" \
		| sed -E 's/^\[Chat got\] kind=([A-Z_]+) id=[0-9]+ name=[^ ]+ text=/\1 /; s/\\n.*//'
}
help_text() { grep -m1 '^\[Chat got\] kind=COMMAND_RESULT .*text=Commands:' "$DIR/$1.log"; }

# Every machine got exactly what the server accepted while it was in.
check_sequence() { # server, observer, [prefix-until-message]
	local exp act
	exp=$(expected_lines "$1" "$(self_id "$2")" | to_last_message)
	act=$(actual_lines "$2" | to_last_message)
	local n_exp n_act
	n_exp=$(printf '%s\n' "$exp" | grep -c '^P|')
	n_act=$(printf '%s\n' "$act" | grep -c '^P|')
	if [ -z "${3:-}" ]; then
		[ "$exp" = "$act" ]
		check $? "$2 got all $n_exp messages (and notices) once, in the server's order (got $n_act)"
	else
		local n
		n=$(printf '%s\n' "$act" | wc -l | tr -d ' ')
		[ "$(printf '%s\n' "$exp" | head -n "$n")" = "$act" ] && printf '%s\n' "$act" | grep -qxF "P|$3"
		check $? "$2 (left mid-chat) got the server's order up to its leaving, through \"$3\" ($n_act of $n_exp messages)"
	fi
	if [ "$exp" != "$act" ] && [ -z "${3:-}" ]; then
		diff <(printf '%s\n' "$exp") <(printf '%s\n' "$act") | head -8 | sed 's/^/        /'
	fi
}

# Every message on OBSERVER's screen carries its sender's id and joined name,
# and (as every probe writes it) starts with that name.
check_names() { # server, observer
	local roster bad count
	roster=$(grep -E '^\[Network [a-z]+ [0-9]+\] player [0-9]+ joined as ' "$DIR/$1.log" \
		| sed -E 's/.* player ([0-9]+) joined as "([^"]*)".*/\1 \2/')
	[ "$1" = Host ] && roster=$(printf '1 Host\n%s' "$roster")
	count=$(grep -c '^\[Chat got\] kind=PLAYER ' "$DIR/$2.log")
	bad=$(grep '^\[Chat got\] kind=PLAYER ' "$DIR/$2.log" | ROSTER="$roster" awk '
		BEGIN { n = split(ENVIRON["ROSTER"], r, "\n"); for (i = 1; i <= n; i++) { split(r[i], f, " "); names[f[1]] = f[2] } }
		{ id = $4; sub(/^id=/, "", id); name = $5; sub(/^name=/, "", name)
		  text = substr($0, index($0, " text=") + 6)
		  if (!(id in names) || names[id] != name || index(text, name " ") != 1) print }')
	[ -z "$bad" ] && [ "$count" -gt 0 ]
	check $? "$2: all $count messages under their sender's id and joined name${bad:+ ($bad)}"
}

check_server_log() { # server, probe names...
	local server=$1
	shift
	[ "$(server_messages "$server" | sort)" = "$(sent_messages "$@" | sort)" ]
	check $? "$server logged one \"[Chat] name: text\" per message sent ($(server_messages "$server" | wc -l | tr -d ' ') of $(sent_messages "$@" | wc -l | tr -d ' '))"
}

# The engine's refusal of a forged authority-only RPC: the only engine error
# a log may contain, and only on the server, only for the forger.
FORGE_ERROR="^ERROR: RPC '(_deliver_message|_deliver_notice|_command_reply)' is not allowed on node /root/Main/RetroScreen/GameViewport/World/Chat from: [0-9]+\\. Mode is \"authority\", authority is 1\\.$"
forge_errors() { # server, forger-id
	grep -E "${FORGE_ERROR/\[0-9\]+/$2}" "$DIR/$1.log"
}
check_forgery() { # server, forger, players who must get the forger's raw message...
	local server=$1 forger=$2 forger_id seen
	forger_id=$(self_id "$forger")
	shift 2
	[ "$(forge_errors "$server" "$forger_id" | wc -l | tr -d ' ')" -eq 3 ]
	check $? "$server refused the 3 forged authority-only RPCs from $forger (engine: \"not allowed\")"
	seen=$(grep -hiE '^\[Chat (got|seen)\].*forged|^\[Chat\] .*forged' "$DIR"/*.log)
	[ -z "$seen" ]; check $? "no forged message, notice or reply on any machine${seen:+ ($seen)}"
	for name in "$@"; do
		grep -q "^\[Chat got\] kind=PLAYER id=$forger_id name=$forger text=$forger forge-check, sent raw$" "$DIR/$name.log"
		check $? "$name got $forger's raw _send_message under $forger's own name"
	done
}

check_commands() { # name, expected lines (one per line)
	local got
	got=$(command_lines "$1")
	[ "$got" = "$2" ]; check $? "$1 got exactly its own command answers: $(printf '%s' "$got" | tr '\n' '|')"
}

# No errors; on the server, apart from the engine refusing forged RPCs.
check_errors() { # server, names...
	local server=$1 errors
	shift
	for name in "$@"; do
		errors=$(log_errors "$DIR/$name.log" | sort -u)
		[ "$name" = "$server" ] && errors=$(printf '%s' "$errors" | grep -vE "$FORGE_ERROR")
		[ -z "$errors" ]; check $? "$name: no errors${errors:+ ($(printf '%s' "$errors" | head -3 | tr '\n' ' '))}"
	done
}

echo "Logs: $LOGS"
UNKNOWN="COMMAND_ERROR Unknown command. Use /help to see available commands."
REFUSED="COMMAND_ERROR You are not allowed to use /probe_admin."

# --- a) Listen server ----------------------------------------------------------
# Times are seconds after each process started; the host starts 2 s before the
# clients, so its times are the clients' + 2.
DIR="$LOGS/listen"
mkdir -p "$DIR"
PORT=7831
PIDS=()
watchdog 40
start Host --host --port=$PORT --chat-players=3 --chat-seq="5:0.5:6:1" \
	--chat-say="10:/help|10.5:/probe_admin" --chat-report=16 --quit-after-seconds=18
sleep 2
start Alice --join=127.0.0.1 --port=$PORT --chat-players=3 --chat-seq="3:0.5:6:1" \
	--chat-say="7:/help|7.5:/nosuchcmd|8:Alice says and/or 1/2 /notacommand|8.5:/probe_echo hello there|9:/probe_admin" \
	--chat-forge=9.5 --chat-report=13 --quit-after-seconds=15
start Bob --join=127.0.0.1 --port=$PORT --chat-players=3 --chat-seq="3:0.5:6:1" \
	--chat-say="8:/probe_echo from bob|9:Bob says a/b http://x.y/z" --chat-report=13 --quit-after-seconds=15
for pid in "${PIDS[@]}"; do wait "$pid"; done
stop_watchdog

echo "Listen server (Host, Alice, Bob)"
if [ -z "$(self_id Host)" ] || [ -z "$(self_id Alice)" ] || [ -z "$(self_id Bob)" ]; then
	fail "probes did not start; see $DIR"
else
	ALICE_ID=$(self_id Alice); BOB_ID=$(self_id Bob)
	for name in Host Alice Bob; do check_sequence Host $name; done
	for name in Host Alice Bob; do check_names Host $name; done
	check_server_log Host Host Alice Bob
	# Alice and Bob start together: whoever the host accepted second is
	# announced to all three, the first one to the host and themselves.
	SECOND=$(grep -o 'joined as "\(Alice\|Bob\)"' "$DIR/Host.log" | sed -n 2p | cut -d'"' -f2)
	FIRST=$([ "$SECOND" = Bob ] && echo Alice || echo Bob)
	for name in Host Alice Bob; do
		grep -q "^\[Chat got\] kind=SYSTEM id=0 name=- text=$SECOND joined\.\$" "$DIR/$name.log"
		check $? "$name got \"$SECOND joined.\""
	done
	for name in Host "$FIRST"; do
		grep -q "^\[Chat got\] kind=SYSTEM id=0 name=- text=$FIRST joined\.\$" "$DIR/$name.log"
		check $? "$name got \"$FIRST joined.\""
	done
	for name in Host Alice Bob; do
		grep -q '^\[Chat got\] kind=PLAYER .* text=Alice says and/or 1/2 /notacommand$' "$DIR/$name.log"
		check $? "$name got Alice's message with \"/\" inside as a message"
	done
	echo " Commands"
	check_commands Alice "$(printf '%s\n' "COMMAND_RESULT Commands:" "$UNKNOWN" \
		"COMMAND_RESULT echo: hello there (from Alice, PLAYER)" "$REFUSED")"
	check_commands Bob "COMMAND_RESULT echo: from bob (from Bob, PLAYER)"
	check_commands Host "$(printf '%s\n' "COMMAND_RESULT Commands:" "COMMAND_RESULT admin ok (Host, ADMIN)")"
	help_text Alice | grep -q '/probe_echo' && ! help_text Alice | grep -q '/probe_admin'
	check $? "Alice's /help lists /probe_echo but not the ADMIN-only /probe_admin"
	help_text Host | grep -q '/probe_admin'; check $? "the host's /help lists /probe_admin"
	grep -q "^\[Chat\] Alice ($ALICE_ID) ran /probe_echo hello there: ok$" "$DIR/Host.log"
	check $? "Host ran Alice's /probe_echo"
	grep -q "^\[Chat\] Alice ($ALICE_ID) ran /probe_admin: refused (You are not allowed to use /probe_admin.)$" "$DIR/Host.log"
	check $? "Host refused Alice's /probe_admin (server-side permission)"
	grep -q "^\[Chat\] Bob ($BOB_ID) ran /probe_echo from bob: ok$" "$DIR/Host.log"; check $? "Host ran Bob's /probe_echo"
	grep -q "^\[Chat\] the host ran /probe_admin: ok$" "$DIR/Host.log"; check $? "the listen host may run /probe_admin"
	[ "$(grep -c ' ran /' "$DIR/Host.log")" -eq 4 ] && ! grep -qE 'nosuchcmd|ran /help' "$DIR/Host.log"
	check $? "/help and the unknown command never reached the host (4 server commands run)"
	echo " Forgery"
	check_forgery Host Alice Host Alice Bob
	echo " Errors"
	check_errors Host Host Alice Bob
fi

# --- b) Dedicated server -------------------------------------------------------
# Times are seconds after each process started; clients start 2 s after the
# server, Late 12 s after the others.
DIR="$LOGS/dedicated"
mkdir -p "$DIR"
PORT=7832
STOP_FILE="$DIR/stop"
PIDS=()
watchdog 50
start Server --server --port=$PORT --stop-file="$STOP_FILE" --chat-report=24
SERVER_PID=$LAST_PID
sleep 2
start Alice --join=127.0.0.1 --port=$PORT --chat-players=3 --chat-seq="3:0.7:12:1|16:0.5:3:13" \
	--chat-say="4.2:/help|4.6:Alice wonders: 3/4 or 1/2?" --chat-forge=12.5 --chat-report=20 --quit-after-seconds=22
start Bob --join=127.0.0.1 --port=$PORT --chat-players=3 --chat-seq="3:0.7:12:1|16:0.5:3:13" \
	--chat-say="4.2:/probe_echo bob here|4.6:/probe_admin|12.7:/nosuchcmd" --chat-report=20 --quit-after-seconds=22
start Cem --join=127.0.0.1 --port=$PORT --chat-players=3 --chat-seq="3:0.5:4:1" --quit-after-seconds=8
sleep 12
start Late --join=127.0.0.1 --port=$PORT --chat-players=1 --chat-seq="4:0.5:3:1" --chat-report=8 --quit-after-seconds=10
for pid in "${PIDS[@]}"; do [ "$pid" != "$SERVER_PID" ] && wait "$pid"; done
sleep 1
touch "$STOP_FILE"
STOPPED_AT=$SECONDS
wait "$SERVER_PID"
SERVER_EXIT=$?
SERVER_SECONDS=$((SECONDS - STOPPED_AT))
stop_watchdog

echo "Dedicated server (Alice, Bob, Cem leaves mid-chat, Late joins late)"
if [ -z "$(self_id Server)" ] || [ -z "$(self_id Alice)" ] || [ -z "$(self_id Bob)" ] \
		|| [ -z "$(self_id Cem)" ] || [ -z "$(self_id Late)" ]; then
	fail "probes did not start; see $DIR"
else
	ALICE_ID=$(self_id Alice); BOB_ID=$(self_id Bob); CEM_ID=$(self_id Cem)
	for name in Alice Bob Late; do check_sequence Server $name; done
	check_sequence Server Cem "Cem: Cem #4"
	for name in Alice Bob Cem Late; do check_names Server $name; done
	check_server_log Server Alice Bob Cem Late
	grep -q "^\[Chat ui\] chatbox=0$" "$DIR/Server.log"; check $? "the server has no chat box"
	grep -q "^\[Chat report\] n=0$" "$DIR/Server.log"; check $? "the server keeps no chat history (nothing to show)"
	echo " Leaving and joining mid-chat"
	grep -q "^\[Network server 1\] player $CEM_ID left$" "$DIR/Server.log"; check $? "Cem left the server"
	for name in Alice Bob; do
		[ "$(grep -c '^\[Chat got\] kind=SYSTEM id=0 name=- text=Cem left\.$' "$DIR/$name.log")" -eq 1 ]
		check $? "$name got \"Cem left.\" once"
		after=$(actual_lines $name | awk '/^S\|Cem left\.$/ { on = 1; next } on && /^P\|(Alice|Bob): /' | wc -l | tr -d ' ')
		[ "$after" -ge 8 ]; check $? "$name kept chatting with the others after Cem left ($after messages)"
	done
	for name in Alice Bob Late; do
		grep -q '^\[Chat got\] kind=SYSTEM id=0 name=- text=Late joined\.$' "$DIR/$name.log"
		check $? "$name got \"Late joined.\""
	done
	first=$(actual_lines Late | head -1)
	[ "$first" = "S|Late joined." ]; check $? "Late got nothing from before it joined (first line: $first)"
	for name in Alice Bob; do
		grep -q '^\[Chat got\] kind=PLAYER .* text=Late #3$' "$DIR/$name.log"; check $? "$name got Late's messages"
	done
	echo " Commands"
	check_commands Alice "COMMAND_RESULT Commands:"
	check_commands Bob "$(printf '%s\n' "COMMAND_RESULT echo: bob here (from Bob, PLAYER)" "$REFUSED" "$UNKNOWN")"
	check_commands Cem ""
	check_commands Late ""
	grep -q "^\[Chat\] Bob ($BOB_ID) ran /probe_admin: refused (You are not allowed to use /probe_admin.)$" "$DIR/Server.log"
	check $? "Server refused Bob's /probe_admin"
	[ "$(grep -c ' ran /' "$DIR/Server.log")" -eq 2 ] && ! grep -qE 'nosuchcmd|ran /help' "$DIR/Server.log"
	check $? "/help and the unknown command never reached the server (2 server commands run)"
	for name in Alice Bob; do
		grep -q '^\[Chat got\] kind=PLAYER .* text=Alice wonders: 3/4 or 1/2?$' "$DIR/$name.log"
		check $? "$name got Alice's message with \"/\" inside as a message"
	done
	echo " Forgery"
	check_forgery Server Alice Alice Bob
	echo " Stopping"
	grep -q "^\[Server\] stopping: stop file" "$DIR/Server.log"; check $? "server saw the stop file"
	[ "$SERVER_EXIT" -eq 0 ] && [ "$SERVER_SECONDS" -le 4 ]
	check $? "server exited cleanly (code $SERVER_EXIT) ${SERVER_SECONDS} s after the stop file"
	echo " Errors"
	check_errors Server Server Alice Bob Cem Late
fi

if [ "$FAILURES" -eq 0 ]; then echo "PASS"; else echo "FAIL ($FAILURES failure(s)); logs in $LOGS"; fi
[ "$FAILURES" -eq 0 ]
