"""Builds Prop_Lighter_01.blend and its texture T_Lighter.png.

	blender -b --python assets/source/blender/props/Prop_Lighter_01.py

A disposable flint lighter: red plastic body 25 x 13 mm, 54 mm tall, a steel hood
with the striker wheel on the front (the side you see when you hold it), the gas
lever under the wheel. Standing upright with its base centre at the origin.

Game contract (game/items/lighter/lighter.tscn, lighter_model.gd):
  Body, Hood, Wheel, Lever   meshes
  Flame                      mesh, origin at its base; shown and flickered while lit
  SOCKET_FlameTip            the hot part of the flame, where things are lit
"""

import math
import os
import sys

sys.path.append(os.path.join(os.path.dirname(__file__), "..", "..", "scripts"))
import olddays_kit as kit  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
TEXTURE = kit.project_path("assets", "textures", "props", "T_Lighter.png")

HALF_W = 0.0125
HALF_D = 0.0066
BODY_TOP = 0.054
HOOD_TOP = 0.0685

atlas = kit.Atlas(64, 64)
BODY_SIDE = atlas.rect(0, 0, 32, 48)
WHEEL_SIDE = atlas.rect(32, 0, 16, 16)
LEVER = atlas.rect(32, 16, 16, 16)
FLAME = atlas.rect(48, 0, 16, 32)
FLAME_TIP = atlas.rect(48, 0, 16, 4)
HOOD_SIDE = atlas.rect(0, 48, 32, 16)
HOOD_TOP_CAP = atlas.rect(32, 48, 16, 16)
BODY_BOTTOM = atlas.rect(48, 48, 16, 16)
WHEEL_END = atlas.rect(32, 32, 16, 16)


def paint():
	c = kit.Canvas(64, 64, kit.srgb("#202020"))
	# Body: glossy red plastic. u = 0 / 1 is the back, 0.5 the front; painted
	# light down the front-left edge and shade at the sides.
	red = kit.srgb("#b3221c")
	c.rect(0, 0, 32, 48, red)
	for x in range(32):
		u = (x + 0.5) / 32.0
		facing = 0.5 + 0.5 * math.cos((u - 0.5) * 2.0 * math.pi)  # 1 at the front
		c.px[0:48, x] *= 0.82 + 0.22 * facing
	c.rect(12, 2, 2, 44, kit.srgb("#e2604c"))  # highlight
	c.rect(13, 3, 1, 42, kit.srgb("#f08a74"))
	c.px[45:48, 0:32] *= 0.8  # the moulded foot
	c.noise(0, 0, 32, 48, 0.02)
	# A small printed label on the front.
	c.rect(17, 12, 6, 9, kit.srgb("#e8e0c8"))
	c.rect(18, 13, 4, 1, kit.srgb("#202020"))
	c.rect(18, 15, 4, 1, kit.srgb("#202020"))
	c.rect(18, 17, 3, 1, kit.srgb("#202020"))
	c.rect(18, 19, 4, 1, kit.srgb("#b3221c"))
	# Hood: steel, with the vent slots on both sides (u = 0.25, 0.75).
	c.gradient_v(0, 48, 32, 16, kit.srgb("#d6d8da"), kit.srgb("#8e9194"))
	c.noise(0, 48, 32, 16, 0.03)
	for slot_x in (7, 23):
		for y in range(51, 62, 3):
			c.rect(slot_x, y, 3, 1, kit.srgb("#2a2b2c"))
	c.rect(0, 62, 32, 2, kit.srgb("#6d7073"))
	# Hood top: the gas nozzle in the middle.
	c.rect(32, 48, 16, 16, kit.srgb("#b5b8bb"))
	c.noise(32, 48, 16, 16, 0.04)
	c.disc(40, 56, 3.0, kit.srgb("#3a3b3c"))
	c.disc(40, 56, 1.5, kit.srgb("#111111"))
	# Base.
	c.rect(48, 48, 16, 16, kit.srgb("#7c1612"))
	c.disc(56, 56, 5.0, kit.srgb("#651310"), ring=4.0)
	# Wheel: knurled steel.
	for x in range(32, 48):
		c.rect(x, 0, 1, 16, kit.srgb("#5f6265") if x % 2 else kit.srgb("#c4c7ca"))
	c.rect(32, 32, 16, 16, kit.srgb("#8a8d90"))
	c.disc(40, 40, 3.0, kit.srgb("#5c5f62"))
	# Lever: black plastic with ridges.
	c.rect(32, 16, 16, 16, kit.srgb("#1e1e1e"))
	for y in range(18, 32, 3):
		c.rect(32, y, 16, 1, kit.srgb("#3a3a3a"))
	# Flame: blue at the nozzle, yellow-white core, orange at the tip (v up).
	c.gradient_v(48, 0, 16, 12, kit.srgb("#ff8a24"), kit.srgb("#ffc24a"))
	c.gradient_v(48, 12, 16, 14, kit.srgb("#ffc24a"), kit.srgb("#fff2b8"))
	c.gradient_v(48, 26, 16, 6, kit.srgb("#fff2b8"), kit.srgb("#3c6cff"))
	c.save(TEXTURE)


def build():
	kit.reset()
	paint()
	mat = kit.material("M_Lighter", TEXTURE)
	flame_mat = kit.material("M_LighterFlame", TEXTURE, emissive=True)

	body_section = kit.superellipse(14, exponent=3.2)
	kit.loft("Body", body_section,
		[(0.0, HALF_W - 0.001, HALF_D - 0.001), (0.0018, HALF_W, HALF_D), (BODY_TOP - 0.001, HALF_W, HALF_D),
			(BODY_TOP, HALF_W - 0.0006, HALF_D - 0.0004)],
		[(BODY_SIDE, 0.0, 0.04), (BODY_SIDE, 0.04, 0.98), (BODY_SIDE, 0.98, 1.0)],
		cap_bottom=BODY_BOTTOM, material=mat, sharp_angle=60.0)

	hood_w, hood_d = HALF_W - 0.0012, HALF_D - 0.0008
	kit.loft("Hood", kit.superellipse(12, exponent=4.0),
		[(BODY_TOP - 0.001, hood_w, hood_d), (HOOD_TOP - 0.0012, hood_w, hood_d), (HOOD_TOP, hood_w - 0.0012, hood_d - 0.001)],
		[(HOOD_SIDE, 0.0, 0.85), (HOOD_SIDE, 0.85, 1.0)], cap_top=HOOD_TOP_CAP, material=mat, sharp_angle=45.0)

	# The striker wheel: a short cylinder across X, standing proud of the hood's front.
	wheel = kit.loft("Wheel", kit.circle(8), [(-0.0038, 0.0043, 0.0043), (0.0038, 0.0043, 0.0043)],
		[(WHEEL_SIDE, 0.0, 1.0)], cap_bottom=WHEEL_END, cap_top=WHEEL_END, material=mat,
		location=(0.0, -0.0034, HOOD_TOP - 0.0015))
	wheel.rotation_euler = (0.0, math.radians(90.0), 0.0)

	kit.box("Lever", (0.0105, 0.004, 0.0045), LEVER, material=mat,
		location=(0.0, -hood_d - 0.0008, BODY_TOP + 0.0006))

	# Flame: a teardrop on the nozzle, origin at its base so it flickers from there.
	kit.loft("Flame", kit.circle(6),
		[(0.0, 0.0012, 0.0012), (0.003, 0.0032, 0.0032), (0.009, 0.0039, 0.0039), (0.016, 0.0028, 0.0028),
			(0.0225, 0.0007, 0.0007)],
		[(FLAME, 0.0, 0.12), (FLAME, 0.12, 0.4), (FLAME, 0.4, 0.7), (FLAME, 0.7, 1.0)],
		cap_top=FLAME_TIP, material=flame_mat, location=(0.0, 0.0, HOOD_TOP), sharp_angle=80.0)
	kit.socket("FlameTip", (0.0, 0.0, HOOD_TOP + 0.016))
	kit.save(os.path.join(HERE, "Prop_Lighter_01.blend"))


build()
