"""Builds Furniture_ShopCrates_01.blend and its texture T_ShopCrates.png.

	blender -b --python assets/source/blender/furniture/Furniture_ShopCrates_01.py

The bakkal's little stand out front: two old wooden fruit crates from different
growers (pine slats, darker corner posts, a hand hole at each end, a faded stamp;
the upper one older and greyer), stacked upside down, with a green enamel tin tray on top for loose cigarettes.
The goods themselves are the game's own item models, put on top in Godot
(game/world/shop_display.tscn).

Origin at ground level under the middle of the lower crate; front towards -Y.
"""

import os
import sys

sys.path.append(os.path.join(os.path.dirname(__file__), "..", "..", "scripts"))
import olddays_kit as kit  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
TEXTURE = kit.project_path("assets", "textures", "furniture", "T_ShopCrates.png")

W, D, H = 0.6, 0.4, 0.28  # one crate
TOP_SHIFT = (0.025, -0.012)  # the upper crate sits a little askew
TRAY_X = (-0.27, -0.04)  # the tray on the upper crate, crate-relative
TRAY_Y = (-0.15, 0.08)
TRAY_H = 0.014

atlas = kit.Atlas(128, 128)
# Each crate's pictures: (long side, end, top), the second set 64 px lower.
CRATE_A = (atlas.rect(0, 0, 64, 32), atlas.rect(64, 0, 40, 32), atlas.rect(0, 32, 64, 32))
CRATE_B = (atlas.rect(0, 64, 64, 32), atlas.rect(64, 64, 40, 32), atlas.rect(0, 96, 64, 32))
TRAY_TOP = atlas.rect(64, 32, 32, 32)
TRAY_RIM = atlas.rect(104, 0, 24, 4)

# (slats, corner posts, stamp ink, stamp text) for the lower and the upper crate.
WOOD_A = ((0.7, 0.56, 0.37), (0.5, 0.36, 0.22), (0.62, 0.2, 0.16), "AMASYA")
WOOD_B = ((0.62, 0.55, 0.44), (0.44, 0.37, 0.29), (0.22, 0.3, 0.55), "MERSİN")
GAP = (0.13, 0.09, 0.06)
NAIL = (0.22, 0.2, 0.2)
ENAMEL = (0.11, 0.33, 0.21)
ENAMEL_RIM = (0.85, 0.82, 0.7)


def _boards(c, x, y, w, rows, color):
	"""Planks across a w px wide area: rows = [(top, height), ...]; dark gaps in
	between, grain along each plank, the lower edge of each in shadow."""
	c.rect(x, y, w, max(t + h for t, h in rows), GAP)
	for top, h in rows:
		c.rect(x, y + top, w, h, color)
		for row in range(h):
			c.px[y + top + row, x:x + w] *= float(c.rng.uniform(0.88, 1.1))
		c.noise(x, y + top, w, h, 0.05)
		c.px[y + top + h - 1, x:x + w] *= 0.72
		c.px[y + top, x:x + w] *= 1.08


def _stamp(c, x, y, text, ink):
	"""A faded grower's stamp: the ink half gone into the wood."""
	before = c.px.copy()
	c.text(x, y, text, ink)
	worn = c.rng.random(c.px.shape[:2]) < 0.25
	c.px[worn] = before[worn]
	c.px[:] = before * 0.35 + c.px * 0.65


def _crate_pictures(c, oy, wood):
	"""Long side, end and top of one crate, painted at rows oy..oy + 64."""
	pine, post, ink, stamp = wood
	slats = [(0, 9), (11, 9), (22, 10)]
	# Long side (0.6 x 0.28 m): three slats between two corner posts, a stamp.
	_boards(c, 0, oy, 64, slats, pine)
	_stamp(c, 32 - c.text_width(stamp) // 2, oy + 12, stamp, ink)
	for px in (0, 59):
		c.rect(px, oy, 5, 32, post)
		c.noise(px, oy, 5, 32, 0.06)
		c.rect(px + 4 if px == 0 else px, oy, 1, 32, tuple(v * 0.7 for v in post))
	for top, h in slats:
		for px in (2, 61):
			c.rect(px, oy + top + h // 2 - 1, 1, 1, NAIL)
	# End (0.4 x 0.28 m): the same slats with a hand hole cut in the top one.
	_boards(c, 64, oy, 40, slats, pine)
	for px in (64, 99):
		c.rect(px, oy, 5, 32, post)
		c.noise(px, oy, 5, 32, 0.06)
	c.rect(77, oy + 3, 14, 4, GAP)
	c.rect(78, oy + 2, 12, 1, GAP)
	c.rect(77, oy + 7, 14, 1, tuple(v * 1.15 for v in pine))
	# Top = the crate's bottom (0.6 x 0.4 m): slats along the crate, end battens.
	_boards(c, 0, oy + 32, 64, [(0, 7), (8, 7), (16, 7), (24, 8)], pine)
	for px in (0, 59):
		c.rect(px, oy + 32, 5, 32, post)
		c.noise(px, oy + 32, 5, 32, 0.06)
		for py in (3, 11, 19, 27):
			c.rect(px + 2, oy + 32 + py, 1, 1, NAIL)
	c.px[oy + 32:oy + 64, 0:64] *= 0.94  # a little darker: the wood seen from above is greyer


def paint():
	c = kit.Canvas(128, 128, (0.5, 0.5, 0.5))
	_crate_pictures(c, 0, WOOD_A)
	_crate_pictures(c, 64, WOOD_B)
	# The tin tray: green enamel, a cream rim, worn and chipped at the edges.
	c.rect(64, 32, 32, 32, ENAMEL_RIM)
	c.rect(66, 34, 28, 28, tuple(v * 0.8 for v in ENAMEL))
	c.rect(67, 35, 26, 26, ENAMEL)
	c.noise(67, 35, 26, 26, 0.08, grain=2)
	c.speckle(64, 32, 32, 32, (0.2, 0.18, 0.16), 0.03)
	c.rect(104, 0, 24, 4, ENAMEL_RIM)
	c.rect(104, 3, 24, 1, tuple(v * 0.7 for v in ENAMEL_RIM))
	c.save(TEXTURE)


def crate(b, x, y, z, pictures):
	"""One crate upside down, its lower face at height z (left out: it stands on
	the ground or on the other crate)."""
	side, end, top = (kit.Stretch(r) for r in pictures)
	b.box((x - W / 2, y - D / 2, z), (x + W / 2, y + D / 2, z + H), side,
		sides={"+x": (end, 0), "-x": (end, 0), "+z": (top, 0)}, skip="-z")


def build():
	mat = kit.material("M_ShopCrates", TEXTURE)
	b = kit.Builder(mat)
	crate(b, 0.0, 0.0, 0.0, CRATE_A)
	tx, ty = TOP_SHIFT
	crate(b, tx, ty, H, CRATE_B)
	top = 2 * H
	b.box((tx + TRAY_X[0], ty + TRAY_Y[0], top), (tx + TRAY_X[1], ty + TRAY_Y[1], top + TRAY_H),
		kit.Stretch(TRAY_RIM), sides={"+z": (kit.Stretch(TRAY_TOP), 0)}, skip="-z")
	b.build("Crates")
	kit.collider("Stack", (-W / 2, -D / 2 + ty, 0.0), (W / 2 + tx, D / 2, 2 * H))


def main():
	kit.reset()
	paint()
	build()
	kit.save(os.path.join(HERE, "Furniture_ShopCrates_01.blend"))


main()
