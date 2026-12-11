THE OLD DAYS - how to play
==========================

A small hangout game for 2 to 4 friends: walk around the old neighbourhood,
smoke a cigarette, have a beer. Everyone joins the always-on server, or one
person hosts and the others join.


STARTING THE GAME
-----------------

Windows: unzip the folder anywhere and double-click TheOldDays.exe.

  - "Windows protected your PC" (SmartScreen): the game isn't signed by a
    company. Click "More info", then "Run anyway". You only need to do this once.
  - "Windows Defender Firewall has blocked some features": tick "Private
    networks" and click "Allow access". The host must allow this, or nobody can
    join. (If your home network is set to "Public" in Windows, tick that too.)

Mac: unzip and open TheOldDays. The first time, macOS says it can't check
the app: open System Settings > Privacy & Security, scroll down and click
"Open Anyway". Allow incoming connections if asked.

Everyone needs a copy that can play with the host's. The launcher keeps yours
up to date; if joining says "needs a newer game", update with the launcher.


CONTROLS
--------

  Mouse         look around (click once in the window to grab the mouse)
  W A S D       walk            Shift    run            Space   jump
  1             take out / put away your cigarette
  2             take out / put away your beer
  Left click    use it: light the cigarette, take a drag, open the can, take a sip
                (hold it to keep smoking or drinking: it stays at your lips)
  G             drop what's in your hand (flick the cigarette away)
  E             pick up what you look at
  Esc           menu: mouse sensitivity, volume, resume, leave, quit
                (the game goes on for everyone while it is open)
  Enter         chat: type, Enter to send, Esc to cancel; /help lists commands

Everyone has one cigarette, a lighter and one beer. The bottom of the screen
always shows what the keys do right now.

Drink a lot and you get tipsy: after a can or so the view starts to sway and
see double, and others see you sway on your feet. There is no limit: keep
drinking and it gets worse and worse, into the absurd (triple vision,
colours swimming, the street turning). Drunk, you can't walk straight
either: your feet drift left and right, you stumble now and then, very drunk
you shuffle about even standing still, and everyone sees you stagger with
your arms out and your head lolling. Chain-smoke and you get a head rush
(the edges of the screen go dark), and the longer you hold a drag, the more
smoke you breathe out. Both wear off by themselves: the smoke within a couple
of minutes, the beer slowly (the more you drank, the longer).


PLAYING ON THE SERVER (easiest)
-------------------------------

There is an always-on server on the internet. Nobody has to host and nobody
needs router settings.

1. Type your name.
2. Click Join next to "The Old Days" under Servers.

The game remembers your name (and any address you typed) for next time. Older
games (0.8.0 and before) have no list: type 92.5.57.199 (port 7777) under
Host IP and click Join.

Up to 4 players at once. If it says "This server needs a newer game", update
with the launcher. If it says "This server is out of date" or "Version
mismatch", the server hasn't been updated yet: tell whoever runs it.


PLAYING ON THE SAME NETWORK (same house / same Wi-Fi)
-----------------------------------------------------

1. The host types a name and clicks Host (leave the port at 7777).
2. The top-left corner of the host's screen shows the address to join, like
   "Friends on your network join: 192.168.1.20".
3. Everyone else types that address under Host IP and clicks Join.

If joining says "No answer from ...": check the address, and that the host
allowed the game in their firewall (see above).


PLAYING OVER THE INTERNET
-------------------------

The host's internet connection has to accept the game's connections. There are
two ways; the second one is easier and works almost everywhere.

A) Port forwarding (host only, about 10 minutes, once)

   1. Open your router's settings page (often http://192.168.1.1 or
      http://192.168.0.1; the login is usually on a sticker on the router).
   2. Find "Port forwarding" (sometimes "Virtual server" or "NAT").
   3. Forward UDP port 7777 to your computer's address (the one the game shows
      in the top-left corner when you host). It helps to also give your
      computer a fixed address there ("DHCP reservation"), so it stays the same.
   4. Look up your public address (search "what is my IP" in a browser) and send
      it to your friends. They join with that address.

   This does NOT work if your internet provider uses CGNAT (common with mobile
   internet, many fibre and cable providers). How to tell: on your router's
   status page, find its "WAN" or "Internet" IP address. If it starts with
   100.64 to 100.127, 10., 172.16 to 172.31 or 192.168, or it is different from
   your public address, you are behind CGNAT (or a second router) and port
   forwarding won't reach you. Then either let a friend without CGNAT host, ask
   your provider for a "public IPv4 address" (often free on request), or use B.

B) A private network app: Tailscale or ZeroTier (everyone, about 5 minutes)

   These free apps put your computers on one private network over the
   internet. No router settings, and they work through CGNAT.

   1. Everyone installs the same app (e.g. Tailscale, tailscale.com) and joins
      the same network (with Tailscale: the host invites the others).
   2. The host opens the app and copies their own address in it (Tailscale:
      starts with 100.).
   3. The host hosts as usual; the others join with that address.

The game needs very little internet: about 10 KB/s per player.


COMING BACK
-----------

The server, or whoever hosted, remembers you: join again and you are where
you left, looking the same way, with what you had in your pockets. Things
left on the ground stay there too. Each host remembers its own games, so a
game your friend hosted is remembered on your friend's computer.

There are no accounts. Your game keeps a small file, identity.cfg, that says
who you are (Windows: %APPDATA%\Godot\app_userdata\The Old Days, Mac:
~/Library/Application Support/Godot/app_userdata/The Old Days). Updates
don't touch it. Delete it and you start over everywhere; don't share it, as
whoever has it can play as you. If you start the game twice on one computer,
the second one plays as a new player and isn't remembered.


IF SOMETHING GOES WRONG
-----------------------

  "No answer from ..." or "Could not connect ..."
        Wrong address, the host's firewall or router is blocking, or the host
        isn't hosting yet.
  "The game is full (4 players)."
        4 players is the maximum.
  "This server needs a newer game ... Please update with the launcher."
        Your copy is too old for this host: update with the launcher.
  "This server is out of date ... The host needs to update."
        Your copy is newer than the host's: the host has to update.
  "Version mismatch: host has ..., you have ..."
        The host still has version 0.5.0 or older: the host has to update.
  "The host closed the game."
        The host quit; someone else can host. On the server: it is being
        updated, join again in a minute.
  "Lost connection to the host."
        The host's game or internet stopped.
