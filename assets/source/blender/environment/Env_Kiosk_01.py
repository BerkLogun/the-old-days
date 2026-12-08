"""Builds Env_Kiosk_01.blend and its texture T_Kiosk.png.

	blender -b --python assets/source/blender/environment/Env_Kiosk_01.py

A neighbourhood büfe: a painted steel kiosk, 2.4 m wide and 1.8 m deep, on a
concrete base. The front (-Y) has a counter shelf under the serving window, with
cigarettes, gum and drinks on display and newspapers pegged along the top; a
striped awning and a "BÜFE" sign box sit on the roof. An ice-cream chest freezer
stands by its right side, the back has a door. Brands on the goods are made up or
left out.

Origin at ground level under the middle of the kiosk; front towards -Y.
"""

import math
import os
import sys

sys.path.append(os.path.join(os.path.dirname(__file__), "..", "..", "scripts"))
import olddays_kit as kit  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
TEXTURE = kit.project_path("assets", "textures", "environment", "T_Kiosk.png")

W, D, H = 2.4, 1.8, 2.45
BASE = 0.12

atlas = kit.Atlas(128, 128)
FRONT = atlas.rect(0, 0, 64, 64)
SIDE = atlas.rect(64, 0, 48, 64)
SIGN = atlas.rect(0, 64, 64, 16)
AWNING = atlas.rect(64, 64, 32, 16)
FREEZER_FRONT = atlas.rect(0, 80, 48, 16)
FREEZER_TOP = atlas.rect(48, 80, 32, 16)
BACK = atlas.rect(96, 64, 32, 64)
CONCRETE = atlas.rect(0, 96, 32, 8)
ROOF = atlas.rect(0, 104, 32, 8)
FREEZER_SIDE = atlas.rect(32, 96, 16, 16)
WOOD = atlas.rect(48, 96, 16, 8)

CREAM = (0.92, 0.9, 0.82)
BLUE = (0.15, 0.32, 0.6)
RED = (0.78, 0.12, 0.1)


def paint():
	c = kit.Canvas(128, 128, (0.5, 0.5, 0.5))
	# Front, 2.4 m x 2.33 m above the base: blue panel, display window, cream fascia.
	x, y = 0, 0
	c.rect(x, y, 64, 64, CREAM)
	c.rect(x, y + 38, 64, 26, BLUE)
	c.rect(x, y + 37, 64, 1, RED)
	for px in range(x, x + 64, 8):
		c.rect(px, y + 39, 1, 25, tuple(v * 0.85 for v in BLUE))  # panel seams
	c.gradient_v(x + 2, y + 7, 60, 29, (0.25, 0.24, 0.22), (0.16, 0.15, 0.14))
	packs = [(0.85, 0.1, 0.1), (0.95, 0.95, 0.92), (0.2, 0.3, 0.65), (0.15, 0.5, 0.3), (0.9, 0.8, 0.2),
		(0.6, 0.35, 0.2)]
	for row in range(3):
		sy = y + 15 + row * 6
		c.rect(x + 2, sy + 4, 60, 1, (0.55, 0.5, 0.4))
		px = x + 3
		while px < x + 60:
			if 22 <= px - x < 42:  # the open serving hatch in the middle
				px = x + 42
				continue
			col = packs[int(c.rng.integers(0, len(packs)))]
			c.rect(px, sy, 2, 4, col)
			c.rect(px, sy, 2, 1, (0.95, 0.95, 0.95))
			px += 3
	c.rect(x + 22, y + 9, 20, 27, (0.1, 0.09, 0.08))  # hatch: the dark inside
	c.rect(x + 23, y + 26, 18, 10, (0.3, 0.22, 0.15))  # counter inside
	for i in range(9):  # newspapers pegged along the top
		nx = x + 3 + i * 7
		c.rect(nx, y + 8, 5, 7, (0.88, 0.87, 0.82))
		c.rect(nx + 1, y + 9, 3, 1, (0.2, 0.2, 0.2))
		c.rect(nx + 1, y + 11, 3, 2, (0.6, 0.3, 0.2) if i % 2 else (0.3, 0.3, 0.5))
	c.rect(x, y + 6, 64, 1, (0.4, 0.4, 0.4))  # the line they hang on
	for fx in (x, x + 21, x + 42, x + 62):
		c.rect(fx, y + 6, 2, 31, (0.75, 0.75, 0.72))
	c.noise(x, y, 64, 64, 0.03)

	# Side: cream with blue lower panel and a newspaper rack board ("GAZETE").
	x, y = 64, 0
	c.rect(x, y, 48, 64, CREAM)
	c.rect(x, y + 38, 48, 26, BLUE)
	c.rect(x, y + 37, 48, 1, RED)
	c.rect(x + 6, y + 10, 36, 24, (0.35, 0.3, 0.25))
	c.text(x + 7, y + 4, "GAZETE", RED, spacing=1)
	for i in range(4):
		for j in range(2):
			c.rect(x + 8 + i * 9, y + 12 + j * 11, 7, 9, (0.9, 0.89, 0.84))
			c.rect(x + 9 + i * 9, y + 13 + j * 11, 5, 2, (0.15, 0.15, 0.15))
			c.rect(x + 9 + i * 9, y + 16 + j * 11, 5, 3, (0.5, 0.45, 0.4))
	c.noise(x, y, 48, 64, 0.03)

	# Sign: red, white "BÜFE".
	c.rect(0, 64, 64, 16, (0.6, 0.08, 0.07))
	c.rect(1, 65, 62, 14, RED)
	c.text((64 - kit.Canvas.text_width("BÜFE")) // 2, 70, "BÜFE", (1.0, 1.0, 0.96))
	# Awning stripes.
	for i in range(8):
		c.rect(64 + i * 4, 64, 4, 16, RED if i % 2 else (0.95, 0.95, 0.92))
	c.px[78:80, 64:96] *= 0.8
	# Freezer: white with a blue band, made-up ice-cream lettering; glass lid.
	c.rect(0, 80, 48, 16, (0.94, 0.94, 0.92))
	c.rect(0, 84, 48, 8, BLUE)
	c.text((48 - kit.Canvas.text_width("DONDURMA")) // 2, 84, "DONDURMA", (1.0, 1.0, 1.0))
	c.rect(48, 80, 32, 16, (0.7, 0.75, 0.78))
	for i in range(6):
		c.rect(50 + i * 5, 83, 4, 10, [(0.9, 0.3, 0.4), (0.4, 0.25, 0.15), (0.95, 0.85, 0.3)][i % 3])
	c.rect(48, 80, 32, 2, (0.9, 0.9, 0.9))
	c.rect(48, 94, 32, 2, (0.9, 0.9, 0.9))
	# Back: cream with blue panel and a steel door.
	x, y = 96, 64
	c.rect(x, y, 32, 64, CREAM)
	c.rect(x, y + 38, 32, 26, BLUE)
	c.rect(x + 18, y + 10, 10, 54, (0.55, 0.57, 0.58))
	c.rect(x + 19, y + 11, 8, 52, (0.62, 0.64, 0.65))
	c.rect(x + 19, y + 36, 2, 2, (0.2, 0.2, 0.2))
	c.noise(x, y, 32, 64, 0.03)
	# Concrete, roof metal, freezer side, wooden counter.
	c.rect(0, 96, 32, 8, (0.55, 0.54, 0.51))
	c.noise(0, 96, 32, 8, 0.07)
	c.rect(0, 104, 32, 8, (0.85, 0.85, 0.83))
	c.rect(32, 96, 16, 16, (0.92, 0.92, 0.9))
	c.rect(32, 100, 16, 4, BLUE)
	c.rect(48, 96, 16, 8, (0.5, 0.33, 0.2))
	c.noise(48, 96, 16, 8, 0.06)
	c.save(TEXTURE)


def build():
	mat = kit.material("M_Kiosk", TEXTURE)
	b = kit.Builder(mat)
	w, d = W * 0.5, D * 0.5
	b.box((-w - 0.05, -d - 0.05, -0.2), (w + 0.05, d + 0.05, BASE), kit.Stretch(CONCRETE), skip="-z")
	b.box((-w, -d, BASE), (w, d, H), kit.Stretch(SIDE),
		sides={"-y": (kit.Stretch(FRONT), 0), "+y": (kit.Stretch(BACK), 0), "+z": (kit.Stretch(ROOF), 0)},
		skip="-z")
	# Roof slab with an overhang, the sign box and the awning over the window.
	b.box((-w - 0.15, -d - 0.15, H), (w + 0.15, d + 0.15, H + 0.08), kit.Stretch(ROOF))
	b.box((-w + 0.05, -d - 0.1, H + 0.08), (w - 0.05, -d + 0.1, H + 0.5), kit.Stretch(ROOF),
		sides={"-y": (kit.Stretch(SIGN), 0), "+y": (kit.Stretch(SIGN), 0)})
	z_top, z_low, out = 2.32, 2.08, 0.6
	b.poly(((-w, -d, z_top), (w, -d, z_top), (w, -d - out, z_low), (-w, -d - out, z_low)), kit.Stretch(AWNING),
		facing=(0, -0.4, 1))
	b.poly(((-w, -d, z_top), (w, -d, z_top), (w, -d - out, z_low), (-w, -d - out, z_low)), kit.Stretch(AWNING),
		facing=(0, 0.4, -1))
	b.quad((-w, -d - out, z_low - 0.12), (w, -d - out, z_low - 0.12), (w, -d - out, z_low), (-w, -d - out, z_low),
		kit.Stretch(AWNING))  # the valance hanging off its front edge
	# Counter shelf under the serving hatch.
	b.box((-0.4, -d - 0.28, 1.0), (0.4, -d, 1.05), kit.Stretch(WOOD), skip="+y")
	for sx in (-0.35, 0.35):
		b.poly(((sx, -d, 0.85), (sx, -d, 1.0), (sx, -d - 0.25, 1.0)), kit.Stretch(WOOD), facing=(1, 0, 0))
		b.poly(((sx, -d, 0.85), (sx, -d, 1.0), (sx, -d - 0.25, 1.0)), kit.Stretch(WOOD), facing=(-1, 0, 0))
	# Ice-cream freezer by the right side.
	fx0, fx1 = w + 0.15, w + 0.75
	fy0, fy1 = -d + 0.1, -d + 1.0
	b.box((fx0, fy0, 0.0), (fx1, fy1, 0.85), kit.Stretch(FREEZER_SIDE),
		sides={"-y": (kit.Stretch(FREEZER_FRONT), 0), "+z": (kit.Stretch(FREEZER_TOP), 0)}, skip="-z")
	b.build("Kiosk")
	kit.collider("Body", (-w - 0.05, -d - 0.05, 0.0), (w + 0.05, d + 0.05, H))
	kit.collider("Freezer", (fx0, fy0, 0.0), (fx1, fy1, 0.85))
	kit.collider("Counter", (-0.4, -d - 0.28, 0.85), (0.4, -d, 1.05))


def main():
	kit.reset()
	paint()
	build()
	kit.save(os.path.join(HERE, "Env_Kiosk_01.blend"))


main()
