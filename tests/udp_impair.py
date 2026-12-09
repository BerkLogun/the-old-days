#!/usr/bin/env python3
"""A UDP relay that makes a local connection behave like a bad internet one.

    python3 tests/udp_impair.py --listen=7798 --target=7797 \
        --latency=50 --jitter=15 --loss=2 [--burst=0] [--seed=1] [--duration=60]

Clients connect to --listen; every datagram is forwarded to 127.0.0.1:--target
(the game server) and the replies back to the client that sent the request.
Each direction gets the same treatment, independently:

  --latency  one-way delay in ms (round trip = 2 x latency)
  --jitter   extra random delay per packet, 0..jitter ms (uniform). Packets
             keep their order, as on most real routes: a packet never
             overtakes the one sent before it.
  --loss     percent of packets dropped at random
  --burst    hold packets and release them together every this many ms (how
             Wi-Fi power saving often delivers); 0 = off
  --seed     random seed, so a run can be repeated

Needs no root (unlike dummynet / tc netem), so tests can start it. Prints the
packet counts per direction when it ends (on --duration, SIGTERM or Ctrl-C).
"""
import argparse
import heapq
import random
import select
import signal
import socket
import sys
import time


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--listen", type=int, required=True)
    parser.add_argument("--target", type=int, required=True)
    parser.add_argument("--target-host", default="127.0.0.1")
    parser.add_argument("--latency", type=float, default=0.0)
    parser.add_argument("--jitter", type=float, default=0.0)
    parser.add_argument("--loss", type=float, default=0.0)
    parser.add_argument("--burst", type=float, default=0.0)
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--duration", type=float, default=0.0)
    args = parser.parse_args()

    rng = random.Random(args.seed)
    target = (args.target_host, args.target)
    front = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    front.bind(("127.0.0.1", args.listen))
    front.setblocking(False)

    # One upstream socket per client, so the server sees separate peers.
    upstream_of = {}  # client address -> socket
    client_of = {}  # upstream socket -> client address
    queue = []  # (deliver_at, order, socket, data, address)
    order = 0
    last_due = {"up": 0.0, "down": 0.0}
    stats = {d: {"in": 0, "dropped": 0, "out": 0} for d in ("up", "down")}
    started = time.monotonic()
    running = True

    def stop(*_):
        nonlocal running
        running = False

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)

    def schedule(direction, sock, data, address):
        nonlocal order
        stats[direction]["in"] += 1
        if rng.random() * 100.0 < args.loss:
            stats[direction]["dropped"] += 1
            return
        now = time.monotonic()
        due = now + (args.latency + rng.random() * args.jitter) / 1000.0
        if args.burst > 0:
            step = args.burst / 1000.0
            due = started + (int((due - started) / step) + 1) * step
        due = max(due, last_due[direction])  # keep the order
        last_due[direction] = due
        order += 1
        heapq.heappush(queue, (due, order, direction, sock, data, address))

    while running:
        now = time.monotonic()
        if args.duration and now - started > args.duration:
            break
        while queue and queue[0][0] <= now:
            _, _, direction, sock, data, address = heapq.heappop(queue)
            try:
                sock.sendto(data, address)
                stats[direction]["out"] += 1
            except OSError:
                pass
        timeout = 0.05
        if queue:
            timeout = max(0.0, min(timeout, queue[0][0] - now))
        readable, _, _ = select.select([front] + list(client_of), [], [], timeout)
        for sock in readable:
            while True:
                try:
                    data, address = sock.recvfrom(65536)
                except (BlockingIOError, OSError):
                    break
                if sock is front:
                    upstream = upstream_of.get(address)
                    if upstream is None:
                        upstream = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
                        # Loopback for a local server; any interface for a
                        # remote one (a loopback socket can't reach it).
                        local = args.target_host in ("127.0.0.1", "localhost")
                        upstream.bind(("127.0.0.1" if local else "0.0.0.0", 0))
                        upstream.setblocking(False)
                        upstream_of[address] = upstream
                        client_of[upstream] = address
                    schedule("up", upstream, data, target)
                else:
                    schedule("down", front, data, client_of[sock])

    for direction in ("up", "down"):
        s = stats[direction]
        print("[Impair] %s in=%d dropped=%d (%.1f%%) out=%d" % (
            direction, s["in"], s["dropped"], 100.0 * s["dropped"] / max(1, s["in"]), s["out"]))
    sys.stdout.flush()
    return 0


if __name__ == "__main__":
    sys.exit(main())
