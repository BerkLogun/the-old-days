"""Builds the apartment facade kit: one Env_Facade_*.blend per module, and the two
textures they share, T_Plaster.png (tileable, tinted per building in the game) and
T_Facade.png (an atlas of windows, doors, shop fronts and trims).

	blender -b --python assets/source/blender/environment/facade_kit.py

The buildings are the 1980s-90s concrete-frame apartments of an Izmir neighbourhood
like Buca: plastered walls, a painted slab band at every floor, white PVC windows
with roller-shutter boxes and marble sills, solid-parapet balconies (some with a
satellite dish), and on the ground floor a stone plinth, shops with rolling steel
shutters and signs, and the apartment entrance with its canopy and name plaque.

Every module is one bay: 3 m wide, one 3 m storey tall. Its outer face is the plane
y = 0 and it faces -Y (Godot +Z); the wall is 0.25 m thick, towards +Y. The origin
is at the bottom middle of the outer face. game/world/apartment_block.gd puts
them together into buildings, so any module fits next to any other:

  Wall, Window_01..03, SmallWindow, Stair,
  Balcony_01..02                                      upper storeys
  GroundWall, GroundWindow, Entrance, Shop_01..03    ground floor (stone plinth)
  Corner_01 (upper), Corner_02 (ground)               0.25 m column at each corner
  Parapet, ParapetCorner                              on the roof edge

Materials: M_Plaster (walls; repeats every 3 m so bays line up) and M_Facade.
Each module has one box collider for its wall.
"""

import os
import sys

sys.path.append(os.path.join(os.path.dirname(__file__), "..", "..", "scripts"))
import olddays_kit as kit  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
PLASTER_TEXTURE = kit.project_path("assets", "textures", "environment", "T_Plaster.png")
FACADE_TEXTURE = kit.project_path("assets", "textures", "environment", "T_Facade.png")

BAY = 3.0
HALF = BAY * 0.5
STOREY = 3.0
WALL = 0.25
BAND = 0.25  # the floor slab's edge at the bottom of each upper storey
BAND_OUT = 0.05
PLINTH = 0.45  # stone base of the ground floor
PLINTH_OUT = 0.03
BELOW = -0.3  # ground-floor walls reach this far below the origin, so a building set
              # on the sidewalk (0.11 m up) has no gap above lower ground at its sides
REVEAL = 0.14  # how deep windows and doors sit in the wall
SILL_Z = 1.1  # window sill above the storey's bottom (0.85 above the floor)
WINDOW_TOP = 2.5
SHUTTER_BOX = 0.22
PLASTER = kit.Tile(BAY)

atlas = kit.Atlas(256, 256)
WINDOWS = [atlas.rect(0, 0, 48, 48), atlas.rect(48, 0, 48, 48), atlas.rect(96, 0, 48, 48)]
STOREFRONT = atlas.rect(144, 0, 64, 64)
SMALL_WINDOW = atlas.rect(208, 0, 16, 16)
NUMBER = atlas.rect(224, 0, 16, 10)
LAMP = atlas.rect(240, 0, 8, 8)
BELLS = atlas.rect(248, 0, 8, 16)
DISH = atlas.rect(208, 16, 16, 16)
AC = atlas.rect(224, 16, 24, 16)
STAIR_WINDOW = atlas.rect(80, 168, 24, 48)
PLAQUE = atlas.rect(208, 32, 32, 18)
SHUTTER_BOX_FACE = atlas.rect(0, 48, 48, 8)
SILL = atlas.rect(48, 48, 48, 4)
BAND_FACE = atlas.rect(0, 56, 64, 8)
STONE = atlas.rect(64, 56, 64, 16)
KEPENK_BOX = atlas.rect(128, 64, 64, 8)
BALCONY_FLOOR = atlas.rect(192, 64, 64, 24)
BALCONY_DOOR = atlas.rect(0, 72, 32, 80)
ENTRANCE_DOOR = atlas.rect(32, 72, 48, 96)
KEPENK = atlas.rect(80, 72, 64, 64)
SIGNS = {"BAKKAL": atlas.rect(144, 88, 112, 20), "TERZİ": atlas.rect(144, 108, 112, 20),
	"EMLAK": atlas.rect(144, 128, 112, 20)}
METAL = atlas.rect(130, 66, 4, 4)  # inside the kepenk box strip: plain grey metal


# --- Textures ------------------------------------------------------------------------

def paint_plaster():
	"""Off-white render, 3 m square, made to repeat. Near white so the game's tint
	(the building's paint colour) shows true; dirt streaks run down from the top
	of each storey, under the sills and the band."""
	c = kit.Canvas(128, 128, (0.86, 0.85, 0.83))
	c.noise(0, 0, 128, 128, 0.018, grain=1)
	c.noise(0, 0, 128, 128, 0.012, grain=4)
	for _ in range(10):
		x = int(c.rng.integers(0, 126))
		length = int(c.rng.integers(12, 60))
		w = int(c.rng.integers(1, 3))
		fade = 1.0 - 0.07 * (1.0 - kit.np.linspace(0.0, 1.0, length, dtype=kit.np.float32))
		c.px[0:length, x:x + w] *= fade[:, None, None]
	# Hairline cracks.
	for _ in range(3):
		x, y = int(c.rng.integers(0, 120)), int(c.rng.integers(0, 120))
		for _ in range(int(c.rng.integers(6, 14))):
			c.rect(x % 128, y % 128, 1, 1, (0.7, 0.69, 0.67))
			x += int(c.rng.integers(-1, 2))
			y += 1
	c.save(PLASTER_TEXTURE)


def _glass(c, x, y, w, h, dark=0.0):
	"""Window glass: the sky reflected at the top, the dark room below, a sheen."""
	c.gradient_v(x, y, w, h, (0.5 - dark, 0.58 - dark, 0.64 - dark), (0.16, 0.18, 0.2))
	for i in range(h):
		sx = x + int(w * 0.65) - i // 2
		if x <= sx < x + w - 2:
			c.px[y + i, sx:sx + 2] = c.px[y + i, sx:sx + 2] * 0.6 + 0.3


def _net_curtain(c, x, y, w, h, drape=(0.5, 0.2, 0.18)):
	"""A white net curtain over the lower part of the glass, with folds, and
	gathered drapes at the sides."""
	region = c.px[y:y + h, x:x + w]
	region[:] = region * 0.35 + kit.np.array((0.84, 0.83, 0.78)) * 0.65
	for i in range(0, w, 3):
		c.px[y:y + h, x + i] *= 0.88
	c.rect(x, y - 4, 3, h + 4, drape)
	c.rect(x + w - 3, y - 4, 3, h + 4, drape)
	c.rect(x + 1, y - 4, 1, h + 4, tuple(v * 0.75 for v in drape))
	c.rect(x + w - 2, y - 4, 1, h + 4, tuple(v * 0.75 for v in drape))


def _pvc_window(c, x, y, w, h, frame=(0.88, 0.88, 0.85)):
	"""A white two-casement window frame; glass is painted before this."""
	dark = tuple(v * 0.72 for v in frame)
	c.rect(x, y, w, 2, frame)
	c.rect(x, y + h - 2, w, 2, frame)
	c.rect(x, y, 2, h, frame)
	c.rect(x + w - 2, y, 2, h, frame)
	mid = x + w // 2 - 1
	c.rect(mid, y, 2, h, frame)
	for sx, sw in ((x + 2, mid - x - 2), (mid + 2, x + w - 2 - mid - 2)):
		c.rect(sx, y + 2, sw, 1, dark)
		c.rect(sx, y + 2, 1, h - 4, dark)
	c.rect(mid - 2, y + h // 2, 1, 4, (0.6, 0.6, 0.58))  # handle


def _window(c, x, y, kind):
	if kind == 0:  # net curtain and red drapes
		_glass(c, x, y, 48, 48)
		_net_curtain(c, x + 2, y + 18, 44, 28)
		_pvc_window(c, x, y, 48, 48)
	elif kind == 1:  # roller shutter half down
		_glass(c, x, y, 48, 48)
		_net_curtain(c, x + 2, y + 24, 44, 22, (0.35, 0.4, 0.25))
		_pvc_window(c, x, y, 48, 48)
		for row in range(0, 26, 2):
			c.rect(x + 1, y + row, 46, 1, (0.86, 0.8, 0.66))
			c.rect(x + 1, y + row + 1, 46, 1, (0.72, 0.66, 0.53))
		c.rect(x + 1, y + 26, 46, 2, (0.55, 0.5, 0.4))
	else:  # older bronze aluminium, no curtain, pots on the inner sill
		_glass(c, x, y, 48, 48, dark=0.08)
		frame = (0.4, 0.31, 0.21)
		c.rect(x, y, 48, 2, frame)
		c.rect(x, y + 46, 48, 2, frame)
		c.rect(x, y, 2, 48, frame)
		c.rect(x + 46, y, 2, 48, frame)
		c.rect(x + 15, y, 2, 48, frame)
		c.rect(x + 31, y, 2, 48, frame)
		for px, col in ((6, (0.25, 0.45, 0.2)), (21, (0.3, 0.5, 0.22)), (38, (0.22, 0.4, 0.18))):
			c.disc(x + px + 1.5, y + 40, 3.5, col)
			c.rect(x + px - 1, y + 41, 5, 4, (0.6, 0.3, 0.18))


def paint_facade():
	c = kit.Canvas(256, 256, (0.5, 0.5, 0.5))
	for i in range(3):
		_window(c, 48 * i, 0, i)

	# Shop front: aluminium frame, display window with shelves of goods, glass door.
	x, y = 144, 0
	_glass(c, x, y, 64, 64, dark=0.12)
	c.gradient_v(x + 3, y + 8, 40, 52, (0.33, 0.31, 0.27), (0.2, 0.19, 0.17))
	goods = [(0.75, 0.2, 0.15), (0.9, 0.75, 0.2), (0.2, 0.4, 0.7), (0.85, 0.85, 0.8), (0.3, 0.55, 0.25),
		(0.9, 0.5, 0.15), (0.6, 0.15, 0.4)]
	for shelf in range(5):
		sy = y + 12 + shelf * 9
		c.rect(x + 3, sy + 6, 40, 1, (0.55, 0.5, 0.42))
		px = x + 4
		while px < x + 41:
			gw = int(c.rng.integers(2, 5))
			gh = int(c.rng.integers(3, 6))
			col = goods[int(c.rng.integers(0, len(goods)))]
			c.rect(px, sy + 6 - gh, min(gw, x + 42 - px), gh, col)
			px += gw + 1
	c.rect(x + 3, y + 52, 40, 9, (0.35, 0.28, 0.2))  # crates of fruit under the window
	for i in range(8):
		c.disc(x + 6 + i * 5, y + 54, 2, (0.85, 0.3, 0.1) if i % 3 else (0.9, 0.75, 0.1))
	frame = (0.7, 0.71, 0.72)
	for fx in (x, x + 43, x + 62):
		c.rect(fx, y, 2, 64, frame)
	c.rect(x, y, 64, 2, frame)
	c.rect(x, y + 62, 64, 2, frame)
	c.rect(x + 46, y + 30, 1, 8, (0.85, 0.85, 0.85))  # door handle
	c.rect(x + 49, y + 14, 11, 6, (0.85, 0.15, 0.1))  # the "open" card on the door
	c.rect(x + 50, y + 16, 9, 2, (1.0, 1.0, 1.0))

	# Bathroom window: frosted glass.
	x, y = 208, 0
	c.rect(x, y, 16, 16, (0.88, 0.88, 0.85))
	c.rect(x + 2, y + 2, 12, 12, (0.72, 0.74, 0.72))
	c.noise(x + 2, y + 2, 12, 12, 0.06)

	# House number plate (blue, white border), lamp, door bells.
	x, y = 224, 0
	c.rect(x, y, 16, 10, (0.95, 0.95, 0.95))
	c.rect(x + 1, y + 1, 14, 8, (0.1, 0.25, 0.6))
	c.text(x + 4, y + 2, "14", (1, 1, 1), spacing=0)
	c.disc(244, 4, 3.6, (0.95, 0.93, 0.82))
	c.disc(243, 3, 1.4, (1.0, 1.0, 0.95))
	c.rect(248, 0, 8, 16, (0.7, 0.7, 0.68))
	for i in range(5):
		c.rect(250, 2 + i * 3, 2, 2, (0.25, 0.25, 0.25))
		c.rect(253, 2 + i * 3, 2, 2, (0.9, 0.9, 0.85))

	# Satellite dish (front) and air conditioner (front grille).
	c.rect(208, 16, 16, 16, (0.5, 0.5, 0.5))
	c.disc(216, 24, 8, (0.86, 0.86, 0.84))
	c.disc(216, 24, 8, (0.7, 0.7, 0.68), ring=7)
	c.disc(217, 25, 2, (0.6, 0.6, 0.58))
	c.rect(224, 16, 24, 16, (0.9, 0.9, 0.88))
	for gy in range(19, 30, 2):
		c.rect(226, gy, 14, 1, (0.6, 0.6, 0.6))
	c.disc(243.5, 24, 3.5, (0.5, 0.5, 0.5))
	c.rect(240, 30, 8, 1, (0.4, 0.38, 0.35))

	# Name plaque by the entrance: marble, engraved.
	x, y = 208, 32
	c.rect(x, y, 32, 18, (0.9, 0.89, 0.86))
	c.noise(x, y, 32, 18, 0.03)
	c.text(x + 2, y + 2, "GÜLER", (0.15, 0.15, 0.15))
	c.text(x + 5, y + 10, "APT.", (0.15, 0.15, 0.15))

	# Trims: shutter box, sill, band, stone plinth.
	c.rect(0, 48, 48, 8, (0.88, 0.87, 0.83))
	c.rect(0, 54, 48, 2, (0.74, 0.73, 0.69))
	c.rect(4, 53, 40, 1, (0.3, 0.3, 0.3))  # slot the shutter comes out of
	c.rect(48, 48, 48, 4, (0.92, 0.92, 0.9))
	c.noise(48, 48, 48, 4, 0.04)
	c.rect(48, 51, 48, 1, (0.75, 0.75, 0.73))
	c.rect(0, 56, 64, 8, (0.9, 0.89, 0.86))
	c.noise(0, 56, 64, 8, 0.04, grain=2)
	c.rect(0, 63, 64, 1, (0.68, 0.66, 0.62))
	c.rect(0, 62, 64, 1, (0.8, 0.78, 0.74))
	x, y = 64, 56
	c.rect(x, y, 64, 16, (0.48, 0.47, 0.45))
	bx = x
	for row in range(2):
		bx = x - (8 if row else 0)
		while bx < x + 64:
			bw = int(c.rng.integers(10, 18))
			shade = float(c.rng.uniform(0.42, 0.56))
			c.rect(max(bx, x), y + row * 8, min(bw, x + 64 - max(bx, x)), 7, (shade, shade * 0.98, shade * 0.95))
			bx += bw + 1
	c.noise(x, y, 64, 16, 0.07)

	# Kepenk box (the rolled-up steel shutter's housing) and balcony floor tiles.
	c.rect(128, 64, 64, 8, (0.62, 0.64, 0.65))
	c.rect(128, 64, 64, 1, (0.75, 0.77, 0.78))
	c.rect(128, 71, 64, 1, (0.4, 0.41, 0.42))
	x, y = 192, 64
	c.rect(x, y, 64, 24, (0.6, 0.32, 0.22))
	for tx in range(0, 64, 8):
		for ty in range(0, 24, 8):
			shade = float(c.rng.uniform(0.9, 1.08))
			c.px[y + ty:y + ty + 7, x + tx:x + tx + 7] *= shade
	c.noise(x, y, 64, 24, 0.05)

	# Balcony door: PVC, glass with a net curtain, panel at the bottom.
	x, y = 0, 72
	_glass(c, x, y, 32, 80)
	_net_curtain(c, x + 2, y + 20, 28, 38)
	c.rect(x, y + 58, 32, 22, (0.86, 0.86, 0.83))
	c.rect(x + 3, y + 61, 26, 16, (0.8, 0.8, 0.77))
	frame = (0.88, 0.88, 0.85)
	c.rect(x, y, 32, 2, frame)
	c.rect(x, y, 2, 80, frame)
	c.rect(x + 30, y, 2, 80, frame)
	c.rect(x, y + 78, 32, 2, frame)
	c.rect(x + 25, y + 44, 1, 6, (0.6, 0.6, 0.58))

	# Apartment entrance: bronze aluminium double door, wired glass, transom.
	x, y = 32, 72
	bronze = (0.42, 0.33, 0.22)
	_glass(c, x, y, 48, 96, dark=0.1)
	for gy in range(y, y + 96, 4):  # wire mesh in the glass
		for gx in range(x + (gy // 4) % 2 * 2, x + 48, 4):
			c.rect(gx, gy, 1, 1, (0.42, 0.44, 0.45))
	c.rect(x, y, 48, 3, bronze)
	c.rect(x, y + 18, 48, 3, bronze)  # transom bar
	c.rect(x, y, 3, 96, bronze)
	c.rect(x + 45, y, 3, 96, bronze)
	c.rect(x + 23, y + 18, 2, 78, bronze)
	c.rect(x, y + 80, 48, 16, (0.5, 0.42, 0.3))  # kick plates
	c.rect(x + 3, y + 82, 42, 1, (0.62, 0.53, 0.4))
	c.rect(x + 19, y + 44, 2, 22, (0.78, 0.72, 0.6))  # push bars
	c.rect(x + 27, y + 44, 2, 22, (0.78, 0.72, 0.6))

	# Rolling steel shutter, down: ribs, bottom bar with handles, rust and dust.
	x, y = 80, 72
	for row in range(0, 60, 3):
		c.rect(x, y + row, 64, 1, (0.66, 0.69, 0.71))
		c.rect(x, y + row + 1, 64, 1, (0.55, 0.58, 0.6))
		c.rect(x, y + row + 2, 64, 1, (0.4, 0.42, 0.44))
	c.rect(x, y + 60, 64, 4, (0.35, 0.36, 0.37))
	c.rect(x + 12, y + 61, 6, 2, (0.2, 0.2, 0.2))
	c.rect(x + 46, y + 61, 6, 2, (0.2, 0.2, 0.2))
	c.speckle(x, y, 64, 64, (0.45, 0.3, 0.2), 0.02)
	c.px[y + 40:y + 60, x:x + 64] *= kit.np.linspace(1.0, 0.82, 20, dtype=kit.np.float32)[:, None, None]

	# Stairwell window: patterned (reeded) glass in a white frame.
	x, y = 80, 168
	c.rect(x, y, 24, 48, (0.88, 0.88, 0.85))
	c.gradient_v(x + 2, y + 2, 20, 44, (0.62, 0.68, 0.7), (0.45, 0.5, 0.52))
	for gx in range(x + 2, x + 22, 2):
		c.px[y + 2:y + 46, gx] *= 1.12
	c.rect(x, y + 23, 24, 2, (0.88, 0.88, 0.85))
	c.rect(x + 11, y + 2, 2, 21, (0.88, 0.88, 0.85))

	# Shop signs.
	styles = {"BAKKAL": ((0.75, 0.12, 0.1), (1.0, 1.0, 0.95)), "TERZİ": ((0.95, 0.85, 0.45), (0.1, 0.15, 0.4)),
		"EMLAK": ((0.12, 0.3, 0.6), (1.0, 1.0, 1.0))}
	for text, (bg, fg) in styles.items():
		u0, v0, u1, v1 = SIGNS[text]
		sx, sy = round(u0 * 256), round((1.0 - v1) * 256)
		c.rect(sx, sy, 112, 20, tuple(v * 0.7 for v in bg))
		c.rect(sx + 1, sy + 1, 110, 18, bg)
		tw = kit.Canvas.text_width(text, scale=2)
		accent = any(ch in kit.ACCENTED_ABOVE for ch in text)
		c.text(sx + (112 - tw) // 2, sy + (5 if accent else 3), text, fg, scale=2)
		c.noise(sx, sy, 112, 20, 0.04)
	c.save(FACADE_TEXTURE)


# --- Geometry ------------------------------------------------------------------------

def materials():
	"""M_Plaster and M_Facade (made once per file)."""
	import bpy
	return tuple(bpy.data.materials.get(name) or kit.material(name, texture)
		for name, texture in (("M_Plaster", PLASTER_TEXTURE), ("M_Facade", FACADE_TEXTURE)))


def facade(b, z0, z1, holes, x0=-HALF, x1=HALF):
	"""The wall's outer face (y = 0) from z0 to z1, with rectangular holes
	(hx0, hx1, hz0, hz1) cut out of it."""
	xs = sorted({x0, x1} | {h[0] for h in holes} | {h[1] for h in holes})
	for xa, xb in zip(xs, xs[1:]):
		spans = sorted((h[2], h[3]) for h in holes if h[0] <= xa + 1e-6 and h[1] >= xb - 1e-6)
		z = z0
		for h0, h1 in spans:
			if h0 > z + 1e-6:
				b.quad((xa, 0, z), (xb, 0, z), (xb, 0, h0), (xa, 0, h0), PLASTER)
			z = max(z, h1)
		if z < z1 - 1e-6:
			b.quad((xa, 0, z), (xb, 0, z), (xb, 0, z1), (xa, 0, z1), PLASTER)


def reveal(b, hole, depth=REVEAL, bottom=True):
	"""The sides of a hole in the wall, down to the window or door at depth."""
	x0, x1, z0, z1 = hole
	b.poly(((x0, 0, z0), (x0, depth, z0), (x0, depth, z1), (x0, 0, z1)), PLASTER, facing=(1, 0, 0))
	b.poly(((x1, 0, z0), (x1, depth, z0), (x1, depth, z1), (x1, 0, z1)), PLASTER, facing=(-1, 0, 0))
	b.poly(((x0, 0, z1), (x1, 0, z1), (x1, depth, z1), (x0, depth, z1)), PLASTER, facing=(0, 0, -1))
	if bottom:
		b.poly(((x0, 0, z0), (x1, 0, z0), (x1, depth, z0), (x0, depth, z0)), PLASTER, facing=(0, 0, 1))


def picture(b, x0, x1, z0, z1, rect, y=REVEAL):
	"""A flat textured panel facing out (a window, a door) at depth y."""
	b.quad((x0, y, z0), (x1, y, z0), (x1, y, z1), (x0, y, z1), kit.Stretch(rect), 1)


def window(b, x0, x1, rect, sill=True, z0=SILL_Z, top=WINDOW_TOP):
	"""A window in the wall: reveal, glass, roller-shutter box above it and a
	marble sill below. Returns the hole for facade()."""
	z1 = top + SHUTTER_BOX
	hole = (x0, x1, z0, z1)
	reveal(b, hole, bottom=not sill)
	picture(b, x0, x1, z0, top, rect)
	b.box((x0, REVEAL - 0.07, top), (x1, REVEAL, z1), kit.Stretch(SHUTTER_BOX_FACE), 1,
		sides={"-z": (kit.Stretch(SILL), 1)}, skip="+y +x -x +z")
	if sill:
		b.box((x0 - 0.04, -0.05, z0 - 0.04), (x1 + 0.04, REVEAL, z0), kit.Stretch(SILL), 1, skip="+y")
	return hole


def band(b, x0=-HALF, x1=HALF):
	"""The painted slab edge at the bottom of an upper storey."""
	b.box((x0, -BAND_OUT, 0.0), (x1, 0.0, BAND), kit.Stretch(BAND_FACE), 1, skip="+y +x -x")


def plinth(b, x0=-HALF, x1=HALF, holes=()):
	"""The stone base of the ground floor, interrupted by doorways."""
	xs = [x0]
	for h in sorted(holes):
		xs += [h[0], h[1]]
	xs.append(x1)
	for xa, xb in zip(xs[::2], xs[1::2]):
		if xb - xa > 1e-6:
			b.box((xa, -PLINTH_OUT, BELOW), (xb, 0.0, PLINTH), kit.Area(STONE, (-HALF, BELOW, HALF, PLINTH)), 1,
				skip="+y -z")


def wall_collider(width=BAY, x=0.0):
	kit.collider("Wall", (x - width * 0.5, 0.0, 0.0), (x + width * 0.5, WALL, STOREY))


def upper(holes_fn):
	"""An upper-storey bay: band, the openings holes_fn(b) makes, plaster around."""
	plaster, facade_mat = materials()
	b = kit.Builder(plaster, facade_mat)
	band(b)
	holes = holes_fn(b)
	facade(b, BAND, STOREY, holes)
	b.build("Facade")
	wall_collider()


def ground(holes_fn, doorways=()):
	plaster, facade_mat = materials()
	b = kit.Builder(plaster, facade_mat)
	plinth(b, holes=doorways)
	holes = holes_fn(b)
	facade(b, PLINTH, STOREY, holes)
	b.build("Facade")
	wall_collider()


def balcony(b, dish=False):
	"""Balcony slab with tiled floor, solid plastered parapet with a concrete
	coping; a balcony door and a window behind it."""
	depth, width, top = 1.2, 2.8, 0.27
	w = width * 0.5
	b.box((-w, -depth, 0.0), (w, 0.0, top), kit.Stretch(BAND_FACE), 1,
		sides={"+z": (kit.Stretch(BALCONY_FLOOR), 1), "-z": (PLASTER, 0)}, skip="+y")
	t = 0.12  # parapet thickness
	h = top + 0.95
	b.box((-w, -depth, top), (w, -depth + t, h), PLASTER, 0, skip="-z +z")
	for sx in (-1, 1):
		x0, x1 = sorted((sx * w, sx * (w - t)))
		b.box((x0, -depth + t, top), (x1, 0.0, h), PLASTER, 0, skip="-z +z -y +y")
	coping = kit.Stretch(BAND_FACE)
	b.box((-w - 0.02, -depth - 0.02, h), (w + 0.02, -depth + t + 0.02, h + 0.06), coping, 1)
	for sx in (-1, 1):
		x0, x1 = sorted((sx * (w + 0.02), sx * (w - t - 0.02)))
		b.box((x0, -depth + t + 0.02, h), (x1, 0.0, h + 0.06), coping, 1, skip="-y +y")
	door = (-1.2, -0.3, BAND + 0.02, WINDOW_TOP + SHUTTER_BOX)
	reveal(b, door)
	picture(b, door[0], door[1], door[2], WINDOW_TOP, BALCONY_DOOR)
	b.box((door[0], REVEAL - 0.07, WINDOW_TOP), (door[1], REVEAL, door[3]), kit.Stretch(SHUTTER_BOX_FACE), 1,
		sides={"-z": (kit.Stretch(SILL), 1)}, skip="+y +x -x +z")
	win = window(b, 0.0, 1.2, WINDOWS[1] if dish else WINDOWS[0])
	if dish:
		# A satellite dish on a bracket at the parapet's corner, looking south-up.
		cx, cy, cz = 1.0, -depth + 0.25, h + 0.35
		dish_obj = kit.loft("Dish", kit.circle(10), [(0.0, 0.0, 0.0), (0.06, 0.3, 0.3), (0.07, 0.31, 0.31)],
			[(DISH, 0.0, 0.5), (DISH, 0.5, 0.6)], cap_top=DISH, material=materials()[1],
			location=(cx, cy, cz))
		dish_obj.rotation_euler = (kit.math.radians(60.0), 0.0, kit.math.radians(15.0))
		kit.bake_transform(dish_obj)
		b.box((cx - 0.02, cy - 0.02, h), (cx + 0.02, cy + 0.02, cz), kit.Stretch(METAL), 1)
	return [door, win]


def build_wall():
	upper(lambda b: [])


def build_window(kind):
	def holes(b):
		if kind == 1:
			# An air conditioner on brackets under the sill.
			b.box((0.05, -0.3, 0.5), (0.85, 0.0, 1.0), kit.Stretch(SILL), 1,
				sides={"-y": (kit.Stretch(AC), 1)}, skip="+y")
		return [window(b, -0.75, 0.75, WINDOWS[kind])]
	upper(holes)


def build_small_window():
	def holes(b):
		hole = (-0.3, 0.3, 1.9, 2.5)
		reveal(b, hole, depth=0.1)
		picture(b, -0.3, 0.3, 1.9, 2.5, SMALL_WINDOW, y=0.1)
		return [hole]
	upper(holes)


def build_stair():
	"""The stairwell bay (above the entrance): a tall narrow window of patterned
	glass, no shutter, lighting the landing."""
	def holes(b):
		hole = (-0.45, 0.45, 0.7, 2.5)
		reveal(b, hole, depth=0.1, bottom=False)
		picture(b, -0.45, 0.45, 0.7, 2.5, STAIR_WINDOW, y=0.1)
		b.box((-0.49, -0.04, 0.66), (0.49, 0.1, 0.7), kit.Stretch(SILL), 1, skip="+y")
		return [(-0.45, 0.45, 0.66, 2.5)]
	upper(holes)


def build_balcony(dish):
	upper(lambda b: balcony(b, dish))


def build_ground_wall():
	ground(lambda b: [])


def build_ground_window():
	"""A ground-floor window with an iron grille in front of it."""
	def holes(b):
		hole = window(b, -0.75, 0.75, WINDOWS[2], z0=1.0, top=WINDOW_TOP)
		bars = kit.Stretch(METAL)
		for i in range(7):
			x = -0.69 + i * 0.23
			b.box((x - 0.012, 0.01, 1.0), (x + 0.012, 0.035, WINDOW_TOP), bars, 1, skip="+y -z +z")
		for z in (1.15, 2.3):
			b.box((-0.75, 0.005, z - 0.015), (0.75, 0.01, z + 0.015), bars, 1, skip="+y +x -x")
		return [hole]
	ground(holes)


def build_entrance():
	"""The apartment's front door: recessed double door with a transom, a marble
	threshold, a concrete canopy, house number, name plaque, bells and a lamp."""
	door = (-0.7, 0.7, 0.0, 2.75)

	def holes(b):
		depth = 0.2
		reveal(b, door, depth=depth, bottom=False)
		picture(b, door[0], door[1], 0.04, door[3], ENTRANCE_DOOR, y=depth)
		b.box((-0.75, -0.2, BELOW), (0.75, depth, 0.04), kit.Stretch(SILL), 1, skip="+y -z")
		b.box((-1.1, -0.9, 2.82), (1.1, 0.0, 2.94), kit.Stretch(BAND_FACE), 1, skip="+y")
		b.box((-1.24, -0.012, 2.05), (-0.94, 0.0, 2.25), kit.Stretch(NUMBER), 1, skip="+y")
		b.box((-1.32, -0.015, 1.45), (-0.82, 0.0, 1.75), kit.Stretch(PLAQUE), 1, skip="+y")
		b.box((0.86, -0.02, 1.25), (0.98, 0.0, 1.5), kit.Stretch(BELLS), 1, skip="+y")
		b.box((0.88, -0.14, 2.3), (1.02, 0.0, 2.44), kit.Stretch(LAMP), 1, skip="+y")
		return [door]
	ground(holes, doorways=[door])


def build_shop(sign, open_shop):
	"""A shop: wide opening, the steel shutter down (closed) or rolled up into
	its box showing the shop front (open), and a sign board above."""
	opening = (-1.35, 1.35, 0.0, 2.45)

	def holes(b):
		depth = 0.16
		reveal(b, opening, depth=depth, bottom=False)
		box_z = 2.2
		front = depth if open_shop else 0.06  # shop window, or the shutter pulled down
		picture(b, opening[0], opening[1], 0.0, box_z, STOREFRONT if open_shop else KEPENK, y=front)
		b.box((opening[0], 0.0, BELOW), (opening[1], front, 0.0), kit.Stretch(SILL), 1, skip="+y -z -x +x")
		b.box((opening[0], 0.02, box_z), (opening[1], depth, opening[3]), kit.Stretch(KEPENK_BOX), 1,
			skip="+y +x -x +z")
		b.box((-1.38, -0.08, 2.52), (1.38, 0.0, 2.97), kit.Stretch(SIGNS[sign]), 1,
			sides={side: (kit.Stretch(METAL), 1) for side in ("+x", "-x", "+z", "-z")}, skip="+y")
		return [opening]
	ground(holes, doorways=[opening])


def build_corner(ground_floor):
	"""The 0.25 m column where two walls meet (x and y from 0 to 0.25 here;
	apartment_block.gd places it). Carries the band or plinth round the corner."""
	plaster, facade_mat = materials()
	b = kit.Builder(plaster, facade_mat)
	if ground_floor:
		b.box((-PLINTH_OUT, -PLINTH_OUT, BELOW), (WALL, 0.0, PLINTH), kit.Stretch(STONE), 1, skip="+x +y -z")
		b.box((-PLINTH_OUT, 0.0, BELOW), (0.0, WALL, PLINTH), kit.Stretch(STONE), 1, skip="+x -z -y +y")
		z0 = PLINTH
	else:
		b.box((-BAND_OUT, -BAND_OUT, 0.0), (WALL, 0.0, BAND), kit.Stretch(BAND_FACE), 1, skip="+x +y")
		b.box((-BAND_OUT, 0.0, 0.0), (0.0, WALL, BAND), kit.Stretch(BAND_FACE), 1, skip="+x -y +y")
		z0 = BAND
	b.box((0.0, 0.0, z0), (WALL, WALL, STOREY), PLASTER, 0, skip="+x +y -z +z")
	b.build("Facade")
	kit.collider("Column", (0.0, 0.0, 0.0), (WALL, WALL, STOREY))


def build_parapet(corner):
	"""The low wall round the flat roof, with a concrete coping."""
	plaster, facade_mat = materials()
	b = kit.Builder(plaster, facade_mat)
	h = 0.8
	coping = kit.Stretch(BAND_FACE)
	if corner:
		b.box((0.0, 0.0, 0.0), (WALL, WALL, h), PLASTER, 0, skip="+x +y -z +z")
		b.box((-0.04, -0.04, h), (WALL, WALL, h + 0.08), coping, 1, skip="+x +y")
	else:
		b.box((-HALF, 0.0, 0.0), (HALF, WALL, h), PLASTER, 0, skip="-x +x -z +z")
		b.box((-HALF, -0.04, h), (HALF, WALL + 0.04, h + 0.08), coping, 1, skip="-x +x")
	b.build("Facade")
	if corner:
		kit.collider("Column", (0.0, 0.0, 0.0), (WALL, WALL, h))
	else:
		kit.collider("Wall", (-HALF, 0.0, 0.0), (HALF, WALL, h))


MODULES = {
	"Env_Facade_Wall_01": build_wall,
	"Env_Facade_Window_01": lambda: build_window(0),
	"Env_Facade_Window_02": lambda: build_window(1),
	"Env_Facade_Window_03": lambda: build_window(2),
	"Env_Facade_SmallWindow_01": build_small_window,
	"Env_Facade_Stair_01": build_stair,
	"Env_Facade_Balcony_01": lambda: build_balcony(False),
	"Env_Facade_Balcony_02": lambda: build_balcony(True),
	"Env_Facade_GroundWall_01": build_ground_wall,
	"Env_Facade_GroundWindow_01": build_ground_window,
	"Env_Facade_Entrance_01": build_entrance,
	"Env_Facade_Shop_01": lambda: build_shop("BAKKAL", True),
	"Env_Facade_Shop_02": lambda: build_shop("TERZİ", False),
	"Env_Facade_Shop_03": lambda: build_shop("EMLAK", False),
	"Env_Facade_Corner_01": lambda: build_corner(False),
	"Env_Facade_Corner_02": lambda: build_corner(True),
	"Env_Facade_Parapet_01": lambda: build_parapet(False),
	"Env_Facade_ParapetCorner_01": lambda: build_parapet(True),
}


def main():
	only = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
	kit.reset()
	paint_plaster()
	paint_facade()
	for name, build in MODULES.items():
		if only and name not in only:
			continue
		kit.reset()
		build()
		kit.save(os.path.join(HERE, name + ".blend"))


main()
