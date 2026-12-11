# Shop refill checks shared by run_social_test.sh (listen server) and
# run_dedicated_test.sh (dedicated server); source it after defining LOGS,
# check, events_of and state_of. The refiller runs --probe-refill, the
# watcher --probe-refill-watch=REFILLER (tests/social_probe.gd).
#
#   refill_checks SERVER WATCHER REFILLER "EVERYONE" "SAW_IT_ALL" WATCHER_ITEMS
#
# EVERYONE: every machine with a report (the refiller's state is checked on
# each, and no one but the refiller may see a REFILL event). SAW_IT_ALL: the
# others that were there for all of the refiller's actions. WATCHER_ITEMS:
# the watcher's own "equipped=... carried=..." (unchanged by the refill).
refill_checks() {
	local server=$1 watcher=$2 refiller=$3 everyone=$4 saw_it_all=$5 watcher_items=$6
	local id
	id=$(grep -m1 '^\[Social self\]' "$LOGS/$refiller.log" | sed -E 's/.*id=([0-9]+).*/\1/')
	grep -q "^\[Social\] took player $id to the shop at " "$LOGS/$server.log"
	check $? "$server put $refiller at the shop (server-side teleport)"
	local item
	for item in beer cigarette; do
		grep -q "^\[Social\] refill $item: asked$" "$LOGS/$refiller.log"; check $? "$refiller asked for a fresh $item"
	done
	grep -q '^\[Social\] refill beer: 6 sips (open=false,sips_left=6), own REFILL events: 1$' "$LOGS/$refiller.log"
	check $? "$refiller: $(grep -m1 '^\[Social\] refill beer: [0-9]' "$LOGS/$refiller.log" | cut -d' ' -f2-)"
	grep -q '^\[Social\] refill cigarette: 10 drags (drags_left=10,lit=false), own REFILL events: 1$' "$LOGS/$refiller.log"
	check $? "$refiller: $(grep -m1 '^\[Social\] refill cigarette: [0-9]' "$LOGS/$refiller.log" | cut -d' ' -f2-)"
	local got
	got=$(events_of "$refiller" "$id")
	[ "$got" = "EQUIP OPEN SIP EQUIP LIGHT DRAG REFILL REFILL" ]; check $? "$refiller saw himself: $got"
	local observer
	for observer in $saw_it_all; do
		got=$(events_of "$observer" "$id")
		[ "$got" = "EQUIP OPEN SIP EQUIP LIGHT DRAG" ]; check $? "$observer saw $refiller (no REFILL): $got"
	done
	local fresh="player=$id name=$refiller equipped=cigarette carried=cigarette(drags_left=10,lit=false) lighter beer(open=false,sips_left=6)"
	for observer in $everyone; do
		if [ "$observer" = "$refiller" ]; then
			[ "$(grep -c 'event=REFILL$' "$LOGS/$observer.log")" -eq 2 ] \
				&& [ "$(grep -c "^\[Social event\] player=$id event=REFILL$" "$LOGS/$observer.log")" -eq 2 ]
			check $? "$observer got exactly his own two REFILL events"
		else
			! grep -q 'event=REFILL$' "$LOGS/$observer.log"; check $? "$observer got no REFILL event"
		fi
		[ "$(state_of "$observer" "$id")" = "$fresh" ]
		check $? "$observer: $refiller $(state_of "$observer" "$id" | cut -d' ' -f3-)"
	done
	grep -qF "[Social refill-watch] $refiller's beer is fresh: (open=false,sips_left=6); own items: $watcher_items" "$LOGS/$watcher.log"
	check $? "$watcher saw $refiller's beer turn fresh, own items untouched"
	grep -qF "[Social refill-watch] $refiller's cigarette is fresh: (drags_left=10,lit=false); own items: $watcher_items" "$LOGS/$watcher.log"
	check $? "$watcher saw $refiller's cigarette turn fresh, own items untouched"
	grep -qxF "[Social refill-watch] own items now: $watcher_items" "$LOGS/$watcher.log"
	check $? "$watcher's own items at the end: $watcher_items"
	grep -qxF "[Social refill-watch] REFILL events seen: 0" "$LOGS/$watcher.log"
	check $? "$watcher saw no REFILL event (for anyone)"
}
