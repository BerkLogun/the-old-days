"""Builds Furniture_Bench_01.blend and its texture T_Bench.png.

	blender -b --python assets/source/blender/furniture/Furniture_Bench_01.py

A municipal park bench: two cast-iron end frames painted dark green, three seat
slats and two backrest slats of red-brown painted wood, worn pale where people
sit. 1.8 m long, seat 0.44 m high. Origin at ground level in the middle; the
sitting side faces -Y.
"""

import os
import sys

sys.path.append(os.path.join(os.path.dirname(__file__), "..", "..", "scripts"))
import olddays_kit as kit  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
TEXTURE = kit.project_path("assets", "textures", "furniture", "T_Bench.png")

LENGTH = 1.8
SEAT = 0.44

atlas = kit.Atlas(64, 64)
WOOD = atlas.rect(0, 0, 64, 8)
WOOD_WORN = atlas.rect(0, 8, 64, 8)
WOOD_END = atlas.rect(0, 16, 8, 8)
IRON = atlas.rect(8, 16, 8, 8)


def paint():
	c = kit.Canvas(64, 64, (0.5, 0.5, 0.5))
	for y, worn in ((0, False), (8, True)):
		c.rect(0, y, 64, 8, (0.5, 0.22, 0.14))
		for row in range(8):
			c.px[y + row, :] *= float(c.rng.uniform(0.85, 1.1))  # grain along the slat
		c.noise(0, y, 64, 8, 0.05)
		if worn:
			c.px[y + 2:y + 6, 8:56] = c.px[y + 2:y + 6, 8:56] * 0.6 + kit.np.array((0.62, 0.5, 0.4)) * 0.4
		c.speckle(0, y, 64, 8, (0.62, 0.56, 0.48), 0.02)  # paint chipped to bare wood
		c.rect(0, y + 7, 64, 1, (0.3, 0.13, 0.08))
	c.rect(0, 16, 8, 8, (0.55, 0.42, 0.3))
	c.rect(8, 16, 8, 8, (0.12, 0.2, 0.15))
	c.noise(8, 16, 8, 8, 0.1)
	c.save(TEXTURE)


def build():
	mat = kit.material("M_Bench", TEXTURE)
	frame = kit.Builder(mat)
	iron = kit.Stretch(IRON)
	half = LENGTH * 0.5
	for x in (-half + 0.12, half - 0.12):
		x0, x1 = x - 0.025, x + 0.025
		# Front leg, back leg + backrest support, seat rail, a foot bar: convex pieces.
		frame.extrude([(-0.26, 0.0), (-0.2, 0.0), (-0.2, SEAT - 0.04), (-0.26, SEAT - 0.04)], x0, x1, iron, caps=iron)
		frame.extrude([(0.14, 0.0), (0.2, 0.0), (0.33, 0.86), (0.28, 0.86)], x0, x1, iron, caps=iron)
		frame.extrude([(-0.28, SEAT - 0.08), (0.2, SEAT - 0.08), (0.2, SEAT - 0.04), (-0.28, SEAT - 0.04)], x0, x1,
			iron, caps=iron)
		frame.extrude([(-0.2, 0.08), (0.15, 0.08), (0.15, 0.12), (-0.2, 0.12)], x0, x1, iron, caps=iron)
		# Armrest.
		frame.extrude([(-0.3, 0.62), (0.22, 0.6), (0.22, 0.64), (-0.3, 0.66)], x0 - 0.01, x1 + 0.01, iron, caps=iron)
		frame.extrude([(-0.27, SEAT - 0.04), (-0.23, SEAT - 0.04), (-0.25, 0.64), (-0.29, 0.64)], x0, x1, iron,
			caps=iron)
	frame.build("Frame")
	slats = kit.Builder(mat)
	wood = kit.Sides(kit.Stretch(WOOD), {"+z": kit.Stretch(WOOD_WORN)})
	ends = kit.Stretch(WOOD_END)
	for y in (-0.25, -0.12, 0.01):
		slats.extrude([(y, SEAT - 0.04), (y + 0.11, SEAT - 0.04), (y + 0.11, SEAT), (y, SEAT)], -half, half, wood,
			caps=ends)
	# Backrest slats lean back along the support (rising 0.86 over 0.13 m back).
	for z in (0.56, 0.72):
		y = 0.2 + (z - 0.0) * 0.13 / 0.86
		lean = 0.11 * 0.13 / 0.86
		slats.extrude([(y + 0.035, z), (y + 0.035 + lean, z + 0.11), (y - 0.0 + lean, z + 0.11), (y, z)],
			-half, half, kit.Stretch(WOOD), caps=ends)
	slats.build("Slats")
	kit.collider("Seat", (-half, -0.28, 0.0), (half, 0.2, SEAT))
	kit.collider("Back", (-half, 0.2, SEAT), (half, 0.33, 0.86))


def main():
	kit.reset()
	paint()
	build()
	kit.save(os.path.join(HERE, "Furniture_Bench_01.blend"))


main()
