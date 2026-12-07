"""Builds Prop_BeerCan_01.blend and its texture T_BeerCan.png.

	blender -b --python assets/source/blender/props/Prop_BeerCan_01.py

A 330 ml can of "Harbor Lager" (a made-up brand): 66 mm across, 115 mm tall, with a
rounded foot, necked shoulder, rolled rim, recessed lid and a pull tab. Standing on
its base with the base centre at the origin; the brand faces -Y (the camera side
when held in the game).

Game contract (game/items/beer/beer_can.tscn, beer_can_model.gd):
  Can            the body, rim and lid
  Tab            origin on the rivet; turned about X to open (ring rises)
  Opening        the hole in the lid, shown once opened
  SOCKET_Grip    where a hand holds it
  SOCKET_Top     the middle of the rim (put to the lips)
"""

import os
import sys

sys.path.append(os.path.join(os.path.dirname(__file__), "..", "..", "scripts"))
import olddays_kit as kit  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
TEXTURE = kit.project_path("assets", "textures", "props", "T_BeerCan.png")

RADIUS = 0.0331
LID_Z = 0.1135
RIM_Z = 0.1155
LID_RADIUS = 0.0255
RIVET = (0.0, -0.004)

atlas = kit.Atlas(128, 128)
LABEL = atlas.rect(0, 0, 128, 64)
LID = atlas.rect(0, 64, 64, 64)
METAL = atlas.rect(64, 64, 32, 32)
BOTTOM = atlas.rect(64, 96, 32, 32)
TAB = atlas.rect(96, 64, 32, 32)
HOLE = atlas.rect(96, 96, 32, 32)

TAB_OUTLINE = [(0.003, 0.0045), (-0.003, 0.0045), (-0.0054, 0.001), (-0.0057, -0.0125), (-0.0042, -0.0158),
	(0.0, -0.0167), (0.0042, -0.0158), (0.0057, -0.0125), (0.0054, 0.001)]
OPENING_OUTLINE = [(0.0, 0.0025), (0.0042, 0.0048), (0.0062, 0.0095), (0.0052, 0.0145), (0.0, 0.0168),
	(-0.0052, 0.0145), (-0.0062, 0.0095), (-0.0042, 0.0048)]

ANCHOR = [
	"....#....",
	"...#.#...",
	"....#....",
	"..#####..",
	"....#....",
	"....#....",
	"....#....",
	"#...#...#",
	".#..#..#.",
	"..#####..",
]


def paint():
	c = kit.Canvas(128, 128, kit.srgb("#202020"))
	green = kit.srgb("#1f5a33")
	cream = kit.srgb("#eee3c2")
	gold = kit.srgb("#c9a646")
	red = kit.srgb("#ad2328")
	# Label (image top = the can's shoulder).
	c.gradient_v(0, 0, 128, 64, kit.srgb("#25693c"), kit.srgb("#184a2a"))
	c.rect(0, 4, 128, 1, gold)
	c.rect(0, 59, 128, 1, gold)
	c.rect(0, 21, 128, 1, gold)
	c.rect(0, 22, 128, 20, cream)
	c.rect(0, 42, 128, 1, gold)
	width = kit.Canvas.text_width("HARBOR")
	c.text(64 - width // 2, 25, "HARBOR", red, tall=2)
	width = kit.Canvas.text_width("LAGER")
	c.text(64 - width // 2, 47, "LAGER", cream)
	c.pixels(60, 8, ANCHOR, gold)
	c.rect(40, 31, 6, 1, red)
	c.rect(82, 31, 6, 1, red)
	# The back: strength, volume and a barcode.
	c.text(8, 47, "5.0%", cream)
	c.text(8, 8, "330", cream)
	c.rect(104, 44, 16, 13, cream)
	x = 105
	for i, w in enumerate([1, 2, 1, 1, 3, 1, 2, 1, 1, 2]):
		if i % 2 == 0:
			c.rect(x, 45, w, 9, kit.srgb("#1a1a1a"))
		x += w
	c.noise(0, 0, 128, 64, 0.025)
	# Painted sheen down the front-left, as aluminium under a print catches light.
	for x, k in ((44, 1.12), (45, 1.2), (46, 1.2), (47, 1.12)):
		c.px[0:64, x] = c.px[0:64, x] * k
	# Bare aluminium for the foot, neck and rim (v up = light catching the top).
	c.gradient_v(64, 64, 32, 32, kit.srgb("#e2e4e6"), kit.srgb("#7f8387"))
	c.noise(64, 64, 32, 32, 0.03)
	# Lid: a recessed disc with the scored opening on the +Y side (image up).
	c.rect(0, 64, 64, 64, kit.srgb("#9da1a5"))
	c.disc(32, 96, 32, kit.srgb("#b7bbbf"))
	c.disc(32, 96, 31, kit.srgb("#8c9094"), ring=28.5)
	c.disc(32, 96, 24, kit.srgb("#a9adb1"), ring=23)
	c.noise(0, 64, 64, 64, 0.025)
	scale = 31.5 / LID_RADIUS
	outline = [(32 + x * scale, 96 - y * scale) for x, y in OPENING_OUTLINE]
	for (x0, y0), (x1, y1) in zip(outline, outline[1:] + outline[:1]):
		for t in range(12):
			f = t / 12.0
			c.rect(int(x0 + (x1 - x0) * f), int(y0 + (y1 - y0) * f), 1, 1, kit.srgb("#6c7074"))
	rx, ry = 32 + RIVET[0] * scale, 96 - RIVET[1] * scale
	c.disc(rx, ry, 3.0, kit.srgb("#7c8084"))
	# Bottom: a domed base.
	c.rect(64, 96, 32, 32, kit.srgb("#8d9195"))
	c.disc(80, 112, 16, kit.srgb("#a4a8ac"))
	c.disc(80, 112, 13, kit.srgb("#b8bcc0"), ring=10)
	c.disc(80, 112, 6, kit.srgb("#c8ccd0"))
	# Tab: pressed aluminium with the finger hole.
	c.rect(96, 64, 32, 32, kit.srgb("#c3c6c9"))
	c.rect(96, 64, 32, 1, kit.srgb("#8a8e92"))
	c.rect(96, 95, 32, 1, kit.srgb("#8a8e92"))
	c.rect(96, 64, 1, 32, kit.srgb("#8a8e92"))
	c.rect(127, 64, 1, 32, kit.srgb("#8a8e92"))
	c.rect(102, 79, 20, 13, kit.srgb("#4d5154"))
	c.rect(103, 80, 18, 1, kit.srgb("#3a3d40"))
	c.disc(112, 70, 2.5, kit.srgb("#9a9ea2"))
	# The hole once opened: dark, with a glint of beer.
	c.rect(96, 96, 32, 32, kit.srgb("#120f0b"))
	c.rect(104, 104, 10, 2, kit.srgb("#3a2a12"))
	c.save(TEXTURE)


def build():
	kit.reset()
	paint()
	mat = kit.material("M_BeerCan", TEXTURE)
	profile = [  # (z, radius): foot, body, shoulder, neck, rolled rim, down into the lid
		(0.0, 0.0255), (0.0025, 0.0302), (0.009, RADIUS), (0.0935, RADIUS), (0.1035, 0.0313), (0.1100, 0.0276),
		(0.1145, 0.0283), (RIM_Z, 0.0268), (LID_Z, LID_RADIUS)]
	bands = [(METAL, 0.0, 0.3), (LABEL, 0.0, 0.03), (LABEL, 0.03, 0.97), (LABEL, 0.97, 1.0), (METAL, 0.55, 0.8),
		(METAL, 0.8, 1.0), (METAL, 0.9, 1.0), (METAL, 0.4, 0.55)]
	kit.loft("Can", kit.circle(16), [(z, r, r) for z, r in profile], bands, cap_bottom=BOTTOM, cap_top=LID,
		material=mat, sharp_angle=55.0)
	kit.plate("Tab", [(x - RIVET[0], y - RIVET[1]) for x, y in TAB_OUTLINE], 0.0005, TAB, material=mat,
		location=(RIVET[0], RIVET[1], LID_Z + 0.0001))
	kit.plate("Opening", OPENING_OUTLINE, 0.00015, HOLE, material=mat, location=(0.0, 0.0, LID_Z + 0.00003))
	kit.socket("Grip", (0.0, 0.0, 0.058))
	kit.socket("Top", (0.0, 0.0, RIM_Z))
	kit.save(os.path.join(HERE, "Prop_BeerCan_01.blend"))


build()
