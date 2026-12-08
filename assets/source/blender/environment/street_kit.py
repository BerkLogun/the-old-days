"""Builds the street kit: sidewalk, road, bollard, street lamp and garden walls, one
Env_*.blend each, and their shared texture T_Street.png.

	blender -b --python assets/source/blender/environment/street_kit.py

A side street of an Izmir neighbourhood around 2000: grey concrete paving slabs with
a few replaced or cracked, a concrete kerb, patched asphalt with a manhole cover,
cast-iron bollards, a galvanised street lamp, and plastered garden walls with a
concrete coping (one with an iron railing on top, one with a torn poster).

Heights (game metres): road surface 0.02, sidewalk 0.11, so the kerb is a 9 cm step
with a chamfer a player walks up (the capsule climbs up to about 0.12 m).
Pieces are 4 m long along X and repeat without seams (game/world/kit_row.gd).
Sidewalk and lamp put their road side towards -Y (Godot +Z).
"""

import math
import os
import sys

sys.path.append(os.path.join(os.path.dirname(__file__), "..", "..", "scripts"))
import olddays_kit as kit  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
TEXTURE = kit.project_path("assets", "textures", "environment", "T_Street.png")
PLASTER_TEXTURE = kit.project_path("assets", "textures", "environment", "T_Plaster.png")

LENGTH = 4.0
HALF = LENGTH * 0.5
ROAD_TOP = 0.02
WALK_TOP = 0.11
BOTTOM = -0.2  # pieces reach below the ground so no gap shows at their edges
KERB = 0.18
CHAMFER = 0.03
WALK_WIDTH = 2.5

atlas = kit.Atlas(256, 256)
PAVING = atlas.rect(0, 0, 128, 72)
KERB_TOP = atlas.rect(0, 72, 128, 6)
KERB_FACE = atlas.rect(0, 78, 128, 6)
ROADS = [atlas.rect(128, 0, 64, 128), atlas.rect(192, 0, 64, 128)]
DARK_METAL = atlas.rect(0, 96, 8, 8)
GALVANISED = atlas.rect(8, 96, 8, 8)
WHITE_BAND = atlas.rect(16, 96, 8, 8)
LAMP_HEAD = atlas.rect(24, 96, 16, 16)
COPING = atlas.rect(0, 112, 64, 8)
POSTER = atlas.rect(64, 96, 24, 32)


# --- Texture -------------------------------------------------------------------------

def paint():
	c = kit.Canvas(256, 256, (0.5, 0.5, 0.5))
	# Paving: 0.5 m concrete slabs (16 px), a few replaced with redder ones or cracked.
	x, y = 0, 0
	c.rect(x, y, 128, 72, (0.38, 0.37, 0.35))  # joints
	for ty in range(0, 72, 16):
		for tx in range(0, 128, 16):
			shade = float(c.rng.uniform(0.6, 0.7))
			tint = (shade, shade * 0.98, shade * 0.94)
			if c.rng.random() < 0.08:
				tint = (shade * 0.95, shade * 0.72, shade * 0.62)
			c.rect(x + tx + 1, y + ty + 1, 15, min(15, 72 - ty - 1), tint)
			if c.rng.random() < 0.12:
				cx = x + tx + int(c.rng.integers(3, 12))
				for i in range(15):
					c.rect(cx + (i // 4) * (1 if tx % 32 else -1), y + ty + 1 + i, 1, 1, (0.4, 0.39, 0.37))
	c.noise(x, y, 128, 72, 0.05)
	c.noise(x, y, 128, 72, 0.03, grain=6)
	c.speckle(x, y, 128, 72, (0.25, 0.24, 0.23), 0.01)  # old chewing gum
	# Kerb: top and face, 1 m stones.
	c.rect(0, 72, 128, 6, (0.66, 0.65, 0.62))
	c.rect(0, 78, 128, 6, (0.55, 0.54, 0.51))
	for jx in range(0, 128, 32):
		c.rect(jx, 72, 1, 12, (0.36, 0.35, 0.33))
	c.noise(0, 72, 128, 12, 0.06)
	c.px[78:84, 0:128] *= kit.np.linspace(1.0, 0.7, 6, dtype=kit.np.float32)[:, None, None]

	# Asphalt, 4 m along (u) by 8 m across (v; the road's edges at top and bottom).
	for i, (x, y) in enumerate(((128, 0), (192, 0))):
		c.rect(x, y, 64, 128, (0.27, 0.27, 0.28))
		c.noise(x, y, 64, 128, 0.1)
		c.speckle(x, y, 64, 128, (0.4, 0.4, 0.4), 0.06)
		c.noise(x, y, 64, 128, 0.05, grain=5)
		for edge in (y, y + 120):  # gutters: darker, dusty
			c.px[edge:edge + 8, x:x + 64] *= 0.8
			c.speckle(x, edge, 64, 8, (0.45, 0.42, 0.38), 0.1)
		c.px[y + 56:y + 72, x:x + 64] *= 0.92  # worn and oily down the middle
		if i == 0:
			c.rect(x + 8, y + 20, 30, 22, (0.21, 0.21, 0.22))  # a patch
			c.noise(x + 8, y + 20, 30, 22, 0.08)
			for k in range(28):
				c.rect(x + 40 + k // 3, y + 80 + k, 1, 1, (0.15, 0.15, 0.15))  # crack
		else:
			c.disc(x + 32, y + 90, 9.5, (0.2, 0.2, 0.2))  # manhole cover
			c.disc(x + 32, y + 90, 8.5, (0.33, 0.32, 0.3))
			for gy in range(-7, 8, 2):
				for gx in range(-7, 8, 2):
					if gx * gx + gy * gy < 50:
						c.rect(x + 32 + gx, y + 90 + gy, 1, 1, (0.24, 0.23, 0.22))
			c.rect(x + 4, y + 10, 18, 40, (0.31, 0.31, 0.32))  # newer strip over a trench
	# Metal paints and the lamp head (frosted glass strip in the middle = underside).
	c.rect(0, 96, 8, 8, (0.16, 0.18, 0.17))
	c.rect(8, 96, 8, 8, (0.6, 0.62, 0.62))
	c.noise(8, 96, 8, 8, 0.06)
	c.rect(16, 96, 8, 8, (0.92, 0.92, 0.9))
	c.gradient_h(24, 96, 16, 16, (0.55, 0.57, 0.58), (0.55, 0.57, 0.58))
	c.rect(29, 96, 6, 16, (0.92, 0.9, 0.8))
	# Coping.
	c.rect(0, 112, 64, 8, (0.7, 0.69, 0.66))
	c.noise(0, 112, 64, 8, 0.06, grain=2)
	c.rect(0, 119, 64, 1, (0.5, 0.49, 0.47))
	# A torn concert poster.
	x, y = 64, 96
	c.rect(x, y, 24, 32, (0.92, 0.85, 0.3))
	c.rect(x + 2, y + 2, 20, 16, (0.75, 0.15, 0.25))
	c.disc(x + 12, y + 10, 5, (0.95, 0.8, 0.6))
	c.text(x + 1, y + 20, "KONS", (0.1, 0.1, 0.1), spacing=0)
	c.rect(x + 2, y + 28, 20, 1, (0.1, 0.1, 0.1))
	c.rect(x + 14, y + 24, 10, 8, (0.86, 0.85, 0.83))  # torn corner: the plaster behind
	c.noise(x, y, 24, 32, 0.05)
	c.save(TEXTURE)


# --- Pieces --------------------------------------------------------------------------

def street_material():
	import bpy
	return bpy.data.materials.get("M_Street") or kit.material("M_Street", TEXTURE)


def plaster_material():
	import bpy
	return bpy.data.materials.get("M_Plaster") or kit.material("M_Plaster", PLASTER_TEXTURE)


def build_sidewalk():
	"""2.5 m of sidewalk across, kerb on the -Y (road) side, a low edge stone on
	the other. Origin at ground level in the middle."""
	b = kit.Builder(street_material())
	w = WALK_WIDTH * 0.5
	kerb = kit.Sides(kit.Stretch(KERB_FACE), {"+z": kit.Stretch(KERB_TOP)})
	b.extrude([(-w, BOTTOM), (-w + KERB, BOTTOM), (-w + KERB, WALK_TOP), (-w + CHAMFER, WALK_TOP),
		(-w, WALK_TOP - CHAMFER)], -HALF, HALF, kerb)
	b.extrude([(w - 0.1, BOTTOM), (w, BOTTOM), (w, WALK_TOP - CHAMFER), (w - CHAMFER, WALK_TOP),
		(w - 0.1, WALK_TOP)], -HALF, HALF, kerb)
	b.quad((-HALF, -w + KERB, WALK_TOP), (HALF, -w + KERB, WALK_TOP), (HALF, w - 0.1, WALK_TOP),
		(-HALF, w - 0.1, WALK_TOP), kit.Stretch(PAVING))
	b.build("Sidewalk")
	kit.collider("Slab", (-HALF, -w + CHAMFER, BOTTOM), (HALF, w - CHAMFER, WALK_TOP))
	# The chamfers are where you step up: ramps in the collider too.
	for sy in (-1, 1):
		y0 = sy * w
		y1 = sy * (w - CHAMFER)
		kit.collider("Kerb" + ("Front" if sy < 0 else "Back"), (-HALF, min(y0, y1), BOTTOM),
			(HALF, max(y0, y1), WALK_TOP - CHAMFER))


def build_road(variant):
	"""8 m of road across (Y), 4 m along X; its top 2 cm above the ground."""
	b = kit.Builder(street_material())
	b.quad((-HALF, -4.0, ROAD_TOP), (HALF, -4.0, ROAD_TOP), (HALF, 4.0, ROAD_TOP), (-HALF, 4.0, ROAD_TOP),
		kit.Stretch(ROADS[variant]))
	b.build("Road")
	kit.collider("Slab", (-HALF, -4.0, BOTTOM), (HALF, 4.0, ROAD_TOP))


def build_bollard():
	"""A cast-iron bollard, 0.88 m, with a reflective white ring."""
	mat = street_material()
	rings = [(0.0, 0.11, 0.11), (0.04, 0.11, 0.11), (0.07, 0.075, 0.075), (0.58, 0.062, 0.062),
		(0.6, 0.07, 0.07), (0.66, 0.07, 0.07), (0.68, 0.06, 0.06), (0.8, 0.055, 0.055), (0.86, 0.04, 0.04),
		(0.88, 0.015, 0.015)]
	bands = [(DARK_METAL, 0.0, 1.0)] * (len(rings) - 1)
	bands[4] = (WHITE_BAND, 0.0, 1.0)
	kit.loft("Bollard", kit.circle(8), rings, bands, cap_top=DARK_METAL, material=mat, sharp_angle=40.0)
	kit.collider("Post", (-0.1, -0.1, 0.0), (0.1, 0.1, 0.88))


def build_lamp():
	"""A galvanised street lamp: a tapered pole 6.6 m tall, an arm reaching 1.6 m
	towards the road (-Y) and a cobra-head lamp. Stands on the sidewalk."""
	mat = street_material()
	kit.loft("Pole", kit.circle(8), [(0.0, 0.12, 0.12), (0.35, 0.12, 0.12), (0.36, 0.09, 0.09), (6.5, 0.05, 0.05),
		(6.6, 0.04, 0.04)], [(GALVANISED, 0.0, 1.0)] * 4, cap_top=GALVANISED, material=mat, sharp_angle=40.0)
	kit.rod("ArmLow", (0.0, 0.0, 6.2), (0.0, -0.45, 6.55), 0.035, GALVANISED, mat)
	kit.rod("Arm", (0.0, -0.45, 6.55), (0.0, -1.55, 6.72), 0.035, GALVANISED, mat)
	head = kit.loft("Head", kit.circle(8), [(0.0, 0.08, 0.05), (0.12, 0.15, 0.08), (0.42, 0.14, 0.075),
		(0.6, 0.07, 0.045)], [(LAMP_HEAD, 0.0, 1.0)] * 3, cap_bottom=GALVANISED, cap_top=GALVANISED,
		material=mat, location=(0.0, -1.5, 6.72))
	head.rotation_euler = (math.radians(95.0), 0.0, 0.0)
	kit.bake_transform(head)
	kit.collider("Pole", (-0.12, -0.12, 0.0), (0.12, 0.12, 3.0))


def build_garden_wall(railing):
	"""4 m of plastered garden wall, 0.9 m high with a concrete coping and a
	pillar at its -X end; with railing, an iron railing on top to 1.8 m."""
	b = kit.Builder(plaster_material(), street_material())
	plaster = kit.Tile(4.0)
	t = 0.1
	top = 0.9
	b.box((-HALF, -t, BOTTOM), (HALF, t, top), plaster, 0, skip="-x +x -z +z")
	b.box((-HALF, -t - 0.03, top), (HALF, t + 0.03, top + 0.06), kit.Stretch(COPING), 1, skip="-x +x")
	pillar_top = 1.9 if railing else 1.05
	b.box((-HALF - 0.15, -0.15, BOTTOM), (-HALF + 0.15, 0.15, pillar_top), plaster, 0, skip="-z +z")
	b.box((-HALF - 0.18, -0.18, pillar_top), (-HALF + 0.18, 0.18, pillar_top + 0.06), kit.Stretch(COPING), 1)
	if not railing:
		b.quad((0.6, -t - 0.005, 0.25), (1.2, -t - 0.005, 0.25), (1.2, -t - 0.005, 0.83), (0.6, -t - 0.005, 0.83),
			kit.Stretch(POSTER), 1)
	b.build("Wall")
	if railing:
		r = kit.Builder(street_material())
		metal = kit.Stretch(DARK_METAL)
		x0, x1 = -HALF + 0.15, HALF - 0.15
		for z in (top + 0.16, 1.76):
			r.box((x0, -0.02, z), (x1, 0.02, z + 0.04), metal, skip="-x +x")
		n = 26
		for i in range(n):
			x = x0 + (x1 - x0) * (i + 0.5) / n
			r.box((x - 0.01, -0.01, top + 0.06), (x + 0.01, 0.01, 1.8), metal, skip="-z +z")
		r.build("Railing")
	kit.collider("Wall", (-HALF, -t - 0.03, BOTTOM), (HALF, t + 0.03, 1.8 if railing else top + 0.06))
	kit.collider("Pillar", (-HALF - 0.18, -0.18, BOTTOM), (-HALF + 0.18, 0.18, pillar_top + 0.06))


PIECES = {
	"Env_Sidewalk_01": build_sidewalk,
	"Env_Road_01": lambda: build_road(0),
	"Env_Road_02": lambda: build_road(1),
	"Env_Bollard_01": build_bollard,
	"Env_StreetLamp_01": build_lamp,
	"Env_GardenWall_01": lambda: build_garden_wall(False),
	"Env_GardenWall_02": lambda: build_garden_wall(True),
}


def main():
	only = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
	kit.reset()
	paint()
	for name, build in PIECES.items():
		if only and name not in only:
			continue
		kit.reset()
		build()
		kit.save(os.path.join(HERE, name + ".blend"))


main()
