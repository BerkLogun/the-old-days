"""Builds Character_Player_Base.blend and its texture T_Character.png.

	blender -b --python assets/source/blender/characters/Character_Player_Base.py

The player: a young man, 1.76 m, in a T-shirt, jeans and sneakers. One skinned
mesh on one humanoid rig. Built from lofted parts (shaped cross-sections swept
along each limb), each weighed to its bones with soft blends at the joints.

Faces +Y (the game's forward), his right is +X. Rest pose: standing, arms
hanging 6 degrees out from the body.

Game contract (game/player/player.tscn, player_animator.gd):
  Armature        bones hips, spine, chest, neck, head, upperarm/forearm/hand.L/.R,
                  thigh/shin/foot.L/.R (fixed names; the animator poses them)
  Body            the skinned mesh. Material M_CharacterShirt is the T-shirt, tinted
                  per player; M_Character is everything else.
  SOCKET_HandR/L  on the hand bones: where held items go
  SOCKET_Mouth    on the head bone: lips (cigarettes, cans, breathed-out smoke)
"""

import math
import os
import sys

sys.path.append(os.path.join(os.path.dirname(__file__), "..", "..", "scripts"))
import olddays_kit as kit  # noqa: E402
from olddays_kit import smoothstep  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
TEXTURE = kit.project_path("assets", "textures", "characters", "T_Character.png")

SHOULDER_X = 0.178
SHOULDER_Z = 1.43
ARM_OUT_DEGREES = 6.0
ELBOW_Z = 1.13
WRIST_Z = 0.87
HAND_TIP_Z = 0.705
HAND_GRIP_Z = 0.80
HIP_X = 0.095

atlas = kit.Atlas(256, 256)
HEAD = atlas.rect(0, 0, 128, 64)
HAIR = atlas.rect(128, 0, 64, 32)
NOSE = atlas.rect(192, 0, 32, 32)
EAR = atlas.rect(224, 0, 32, 32)
SHOE = atlas.rect(128, 32, 64, 32)
HAND = atlas.rect(192, 32, 64, 32)
SHIRT = atlas.rect(0, 64, 128, 64)
SLEEVE = atlas.rect(128, 64, 64, 64)
SKIN = atlas.rect(192, 64, 64, 64)
PELVIS = atlas.rect(0, 128, 128, 64)
LEG = atlas.rect(128, 128, 128, 64)
SHOE_END = atlas.rect(0, 192, 32, 32)
SKIN_SMALL = atlas.rect(32, 192, 32, 32)

SKIN_COLOR = kit.srgb("#cf9a76")
HAIR_COLOR = kit.srgb("#2b1d13")
DENIM = kit.srgb("#3a4966")


# --- Texture ---------------------------------------------------------------------------

def paint_head(c):
	"""128 x 64, wrapped around the head: u 0.5 is the face, v up is the crown."""
	x0, y0 = 0, 0
	c.rect(x0, y0, 128, 64, SKIN_COLOR)
	c.noise(x0, y0, 128, 64, 0.025)
	# Light shading: the sides and back a little darker than the face.
	for x in range(128):
		facing = 0.5 + 0.5 * math.cos((x + 0.5) / 128.0 * 2.0 * math.pi - math.pi)
		c.px[y0:y0 + 64, x0 + x] *= 0.9 + 0.1 * facing
	# Hair: crown all round, down the back to the nape, short at the temples.
	strands = c.rng.normal(0.0, 0.08, (64, 128, 1)).astype("float32")
	for x in range(128):
		u = (x + 0.5) / 128.0
		front = abs(u - 0.5)  # 0 at the face, 0.5 at the back
		if front < 0.12:
			bottom = 13 + int(2 * math.cos(front * 26))  # hairline, a little lower in the middle
		elif front < 0.2:
			bottom = 22  # temples, sideburns
		elif front < 0.3:
			bottom = 36  # over the ears
		else:
			bottom = 47  # back of the head, to the nape
		c.px[y0:y0 + bottom, x0 + x] = HAIR_COLOR
		c.px[y0:y0 + bottom, x0 + x] *= 1.0 + strands[:bottom, x] + (0.2 if x % 3 == 0 else 0.0)
	# Ears (the ear meshes carry most of it).
	for ex in (32, 96):
		c.rect(ex - 2, 31, 5, 11, kit.srgb("#b98063"))
		c.rect(ex - 1, 33, 3, 7, kit.srgb("#a86f55"))
	face = 64
	brow = kit.srgb("#3a2618")
	shade = kit.srgb("#b8836a")
	# Eye sockets and brows.
	for side in (-1, 1):
		ex = face + side * 7
		c.rect(ex - 4, 29, 8, 6, shade)
		c.rect(ex - 4, 27, 8, 2, brow)
		c.rect(ex - 3 if side < 0 else ex - 4, 26, 6, 1, brow)
		c.rect(ex - 3, 31, 6, 2, kit.srgb("#e6ddd2"))  # whites
		c.rect(ex - 1, 31, 2, 2, kit.srgb("#3b2a1e"))  # iris
		c.rect(ex - 3, 30, 6, 1, kit.srgb("#5a3a2a"))  # upper lid
	# Nose: a shaded ridge and nostrils (the nose mesh gives it shape).
	c.rect(face - 2, 33, 1, 10, shade)
	c.rect(face + 1, 33, 1, 10, kit.srgb("#dcaa86"))
	c.rect(face - 3, 43, 2, 1, kit.srgb("#8a5644"))
	c.rect(face + 1, 43, 2, 1, kit.srgb("#8a5644"))
	c.rect(face - 4, 44, 8, 1, shade)
	# Stubble along the jaw and chin, then the mouth over it; cheek warmth.
	c.speckle(face - 14, 46, 28, 15, kit.srgb("#b07e64"), 0.08)
	c.rect(face - 6, 49, 1, 1, shade)
	c.rect(face + 5, 49, 1, 1, shade)
	c.rect(face - 5, 48, 10, 1, kit.srgb("#a86a58"))
	c.rect(face - 5, 49, 10, 1, kit.srgb("#6e3c32"))
	c.rect(face - 4, 50, 8, 1, kit.srgb("#b77866"))
	c.rect(face - 4, 47, 8, 1, kit.srgb("#b98470"))
	for side in (-1, 1):
		c.rect(face + side * 9 - 2, 37, 4, 4, kit.srgb("#d49478"))
	c.rect(face - 6, 58, 12, 6, shade)  # under the chin


def paint():
	c = kit.Canvas(256, 256, kit.srgb("#808080"))
	paint_head(c)
	# Hair cap.
	c.rect(128, 0, 64, 32, HAIR_COLOR)
	c.noise(128, 0, 64, 32, 0.1)
	for x in range(128, 192, 2):
		c.px[0:32, x] *= 1.2
	# Nose and ears: skin with shading.
	c.gradient_v(192, 0, 32, 32, kit.srgb("#d8a481"), kit.srgb("#a9765d"))
	c.gradient_h(224, 0, 32, 32, kit.srgb("#c08a6a"), kit.srgb("#b07a5e"))
	c.rect(232, 8, 16, 16, kit.srgb("#b07a5e"))
	# Shirt, tinted per player in the game: light greys with folds.
	c.rect(0, 64, 128, 64, (0.93, 0.93, 0.93))
	c.noise(0, 64, 128, 64, 0.03)
	for i in range(6):  # folds at the waist and under the arms
		y = 112 + (i % 3) * 3
		c.rect(10 + i * 19, y, 9, 1, (0.78, 0.78, 0.78))
	for x in (30, 31, 96, 97):
		c.rect(x, 70, 1, 16, (0.8, 0.8, 0.8))
	c.rect(0, 64, 128, 3, (0.7, 0.7, 0.7))  # collar
	c.rect(0, 67, 128, 1, (0.82, 0.82, 0.82))
	c.rect(0, 125, 128, 1, (0.72, 0.72, 0.72))  # hem stitch
	c.rect(0, 64, 128, 1, (0.55, 0.55, 0.55))
	# Sleeves.
	c.rect(128, 64, 64, 64, (0.93, 0.93, 0.93))
	c.noise(128, 64, 64, 64, 0.03)
	c.rect(128, 120, 64, 1, (0.72, 0.72, 0.72))
	c.rect(128, 124, 64, 4, (0.85, 0.85, 0.85))
	for x in range(132, 192, 16):
		c.rect(x, 96, 6, 1, (0.8, 0.8, 0.8))
	# Bare skin (arms, neck) and the hands.
	c.rect(192, 64, 64, 64, SKIN_COLOR)
	c.noise(192, 64, 64, 64, 0.03)
	c.rect(192, 32, 64, 32, SKIN_COLOR)
	c.noise(192, 32, 64, 32, 0.03)
	for x in range(200, 256, 8):  # fingers, towards the tips (bottom of the region)
		c.rect(x, 52, 1, 12, kit.srgb("#a9765d"))
	c.rect(192, 50, 64, 1, kit.srgb("#b8836a"))  # knuckles
	c.rect(192, 32, 64, 2, kit.srgb("#c18a6a"))
	c.rect(32, 192, 32, 32, SKIN_COLOR)
	# Jeans: the seat with belt, loops, fly and back pockets.
	for x0, w, h in ((0, 128, 64), (128, 128, 64)):
		c.rect(x0, 128, w, h, DENIM)
		c.noise(x0, 128, w, h, 0.06)
		for y in range(128, 128 + h, 2):
			c.px[y, x0:x0 + w] *= 0.93  # twill
	c.rect(0, 128, 128, 6, kit.srgb("#3b2a1d"))  # belt
	c.rect(0, 129, 128, 1, kit.srgb("#5a4030"))
	c.rect(61, 128, 6, 6, kit.srgb("#b89c5a"))  # buckle
	c.rect(63, 130, 2, 2, kit.srgb("#3b2a1d"))
	for x in (20, 44, 84, 108):
		c.rect(x, 127, 2, 9, kit.srgb("#2f3c55"))  # loops
	c.rect(64, 134, 1, 24, kit.srgb("#2c3850"))  # fly
	c.rect(60, 134, 1, 20, kit.srgb("#56668a"))
	for px in (6, 106):  # back pockets (u near 0 / 1)
		c.rect(px, 142, 16, 1, kit.srgb("#5c6c90"))
		c.rect(px, 142, 1, 16, kit.srgb("#5c6c90"))
		c.rect(px + 15, 142, 1, 16, kit.srgb("#5c6c90"))
		c.rect(px, 157, 16, 1, kit.srgb("#5c6c90"))
	for x in (32, 96):  # side seams
		c.rect(x, 134, 1, 58, kit.srgb("#56668a"))
		c.rect(128 + x, 128, 1, 64, kit.srgb("#56668a"))
	c.px[150:170, 176:208] *= 1.12  # worn knees (front of the leg, u 0.5)
	c.rect(128, 188, 128, 1, kit.srgb("#56668a"))  # hem stitch
	# Sneakers: u 0.5 on top (laces), sole round u 0 / 1, v from heel (bottom) to toe (top).
	c.rect(128, 32, 64, 32, kit.srgb("#dcd9d2"))
	c.noise(128, 32, 64, 32, 0.03)
	c.rect(128, 32, 8, 32, kit.srgb("#3a3836"))
	c.rect(184, 32, 8, 32, kit.srgb("#3a3836"))
	c.rect(136, 32, 2, 32, kit.srgb("#b9b5ad"))
	c.rect(182, 32, 2, 32, kit.srgb("#b9b5ad"))
	c.rect(138, 32, 44, 5, kit.srgb("#b8b4ac"))  # toe cap
	for y in range(40, 52, 3):  # laces
		c.rect(152, y, 16, 1, kit.srgb("#f2f0ea"))
		c.rect(151, y + 1, 18, 1, kit.srgb("#9a968e"))
	for x in (141, 175):  # a thin side stripe (made-up brand colour)
		for i in range(4):
			c.rect(x + (i if x < 160 else -i), 44 + i * 3, 2, 3, kit.srgb("#2f4a7a"))
	c.rect(154, 58, 12, 6, kit.srgb("#2f4a7a"))  # heel tab
	c.rect(0, 192, 32, 32, kit.srgb("#3a3836"))  # sole ends
	c.disc(16, 208, 12, kit.srgb("#d0ccc4"), ring=None)
	c.disc(16, 208, 12, kit.srgb("#3a3836"), ring=10)
	c.save(TEXTURE)


# --- Mesh ------------------------------------------------------------------------------

def side_name(side: int) -> str:
	return "R" if side > 0 else "L"


def build_torso(mats):
	shirt, skin = mats["shirt"], mats["skin"]
	ring = kit.superellipse(12, exponent=2.6, front_angle=90.0)
	rings = [(0.95, .168, .105), (1.03, .158, .100, 0, .005), (1.12, .160, .103, 0, .010), (1.22, .172, .110, 0, .015),
		(1.31, .182, .114, 0, .015), (1.38, .188, .105, 0, .005), (1.43, .170, .088, 0, -.005),
		(1.47, .110, .070, 0, -.005), (1.495, .062, .058)]
	bands = [(SHIRT, i / 8.0 * 0.95, (i + 1) / 8.0 * 0.95) for i in range(8)]
	torso = kit.loft("Torso", ring, rings, bands, material=shirt)

	def torso_weights(p):
		hips = 1.0 - smoothstep(1.0, 1.08, p.z)
		chest = smoothstep(1.18, 1.28, p.z)
		w = {"hips": hips, "chest": chest, "spine": max(0.0, 1.0 - hips - chest)}
		arm = smoothstep(0.13, 0.19, abs(p.x)) * smoothstep(1.30, 1.40, p.z) * 0.6
		if arm > 0.0:
			w["upperarm." + side_name(1 if p.x > 0 else -1)] = arm
			w["chest"] = w["chest"] * (1.0 - arm)
		neck = smoothstep(1.46, 1.50, p.z) * 0.5
		if neck > 0.0:
			w["neck"] = neck
		return w
	kit.weigh(torso, torso_weights)

	pelvis = kit.loft("Pelvis", ring, [(0.78, .07, .06), (0.82, .135, .095), (0.88, .160, .101), (0.96, .157, .097),
		(1.00, .146, .090)], [(PELVIS, 0.0, 0.3), (PELVIS, 0.3, 0.55), (PELVIS, 0.55, 0.85), (PELVIS, 0.85, 1.0)],
		cap_bottom=atlas.rect(10, 170, 20, 20), material=skin)

	def pelvis_weights(p):
		leg = (1.0 - smoothstep(0.80, 0.93, p.z)) * smoothstep(0.02, 0.08, abs(p.x)) * 0.7
		w = {"hips": 1.0 - leg}
		if leg > 0.0:
			w["thigh." + side_name(1 if p.x > 0 else -1)] = leg
		return w
	kit.weigh(pelvis, pelvis_weights)

	neck = kit.loft("Neck", kit.circle(10, 90.0), [(1.46, .056, .052), (1.52, .052, .050, 0, .005), (1.575, .050, .048, 0, .01)],
		[(SKIN, 0.0, 0.5), (SKIN, 0.5, 1.0)], material=skin)
	kit.weigh(neck, lambda p: {"neck": 1.0 - smoothstep(1.53, 1.57, p.z) * 0.6, "head": smoothstep(1.53, 1.57, p.z) * 0.6,
		"chest": 1.0 - smoothstep(1.46, 1.50, p.z)})
	return [torso, pelvis, neck]


def build_head(mats):
	skin = mats["skin"]
	ring = kit.superellipse(12, exponent=2.3, front_angle=90.0)
	z0, z1 = 1.535, 1.765
	rings = [(1.535, .034, .030, 0, .062), (1.552, .056, .056, 0, .040), (1.58, .069, .080, 0, .020),
		(1.612, .074, .090, 0, .014), (1.642, .077, .094, 0, .010), (1.672, .078, .097), (1.71, .073, .093, 0, -.004),
		(1.742, .057, .074, 0, -.008), (1.765, .022, .030, 0, -.008)]
	bands = [(HEAD, (a[0] - z0) / (z1 - z0), (b[0] - z0) / (z1 - z0)) for a, b in zip(rings, rings[1:])]
	head = kit.loft("Head", ring, rings, bands, cap_bottom=atlas.rect(58, 56, 12, 8), cap_top=atlas.rect(60, 0, 8, 8),
		material=skin)
	# Hair: a cap over the crown, tilted so it sits higher at the front.
	hair = kit.loft("Hair", ring, [(1.688, .0795, .098, 0, -.004), (1.722, .077, .096, 0, -.007), (1.752, .062, .080, 0, -.01),
		(1.775, .028, .038, 0, -.01)], [(HAIR, 0.0, 0.4), (HAIR, 0.4, 0.8), (HAIR, 0.8, 1.0)],
		cap_top=atlas.rect(150, 10, 12, 12), material=skin)
	kit.transform_mesh(hair, kit.rotation_about((0.0, 0.0, 1.72), "X", 14.0))
	nose = kit.loft("Nose", kit.circle(4, 90.0), [(1.594, .012, .010, 0, .094), (1.608, .010, .014, 0, .100),
		(1.640, .006, .007, 0, .096)], [(NOSE, 0.0, 0.4), (NOSE, 0.4, 1.0)], cap_bottom=atlas.rect(200, 26, 8, 6),
		material=skin, sharp_angle=40.0)
	parts = [head, hair, nose]
	for side in (1, -1):
		ear = kit.box("Ear" + side_name(side), (0.014, 0.026, 0.048), EAR, material=skin,
			location=(side * 0.077, -0.004, 1.628))
		kit.bake_transform(ear)
		parts.append(ear)
	for part in parts:
		kit.weigh(part, lambda p: {"head": 1.0})
	return parts


def build_arm(mats, side: int):
	"""Built hanging straight down, then turned out about the shoulder."""
	skin, shirt = mats["skin"], mats["shirt"]
	sx = side * SHOULDER_X
	n = side_name(side)
	ring = kit.circle(8, 90.0)
	sleeve = kit.loft("Sleeve" + n, ring, [(1.265, .051, .052), (1.33, .053, .055), (1.39, .053, .055),
		(1.44, .040, .046, -side * 0.028, 0)], [(SLEEVE, 0.0, 0.3), (SLEEVE, 0.3, 0.65), (SLEEVE, 0.65, 1.0)],
		material=shirt, location=(sx, 0.0, 0.0))
	arm = kit.loft("Arm" + n, ring, [(0.865, .022, .024), (0.93, .028, .030), (1.02, .036, .036), (1.08, .038, .037),
		(ELBOW_Z, .034, .033), (1.20, .040, .040), (1.30, .044, .044)],
		[(SKIN, i / 6.0, (i + 1) / 6.0) for i in range(6)], material=skin, location=(sx, 0.0, 0.0))
	hand_ring = kit.superellipse(8, exponent=2.6, front_angle=90.0)
	hand = kit.loft("Hand" + n, hand_ring, [(HAND_TIP_Z, .009, .018, 0, .004), (0.73, .012, .030, 0, .004),
		(0.775, .015, .040, 0, .002), (0.81, .017, .042), (0.845, .017, .037), (0.878, .021, .027)],
		[(HAND, 0.0, 0.2), (HAND, 0.2, 0.45), (HAND, 0.45, 0.65), (HAND, 0.65, 0.85), (HAND, 0.85, 1.0)],
		cap_bottom=atlas.rect(200, 56, 8, 8), material=skin, location=(sx, 0.0, 0.0))
	thumb = kit.loft("Thumb" + n, kit.circle(6, 90.0), [(0.80, .008, .009, -side * .006, .044), (0.83, .010, .011, -side * .006, .039),
		(0.858, .011, .012, -side * .004, .026)], [(SKIN_SMALL, 0.0, 0.5), (SKIN_SMALL, 0.5, 1.0)],
		cap_bottom=atlas.rect(36, 196, 6, 6), material=skin, location=(sx, 0.0, 0.0))
	for part in (sleeve, arm, hand, thumb):
		kit.bake_transform(part)
	upper, fore, hand_bone = "upperarm." + n, "forearm." + n, "hand." + n
	kit.weigh(sleeve, lambda p: {upper: 1.0, "chest": smoothstep(1.40, 1.46, p.z) * 0.4})

	def arm_weights(p):
		up = smoothstep(ELBOW_Z - 0.03, ELBOW_Z + 0.03, p.z)
		h = 1.0 - smoothstep(WRIST_Z - 0.01, WRIST_Z + 0.03, p.z)
		return {upper: up, fore: max(0.0, 1.0 - up - h), hand_bone: h}
	kit.weigh(arm, arm_weights)
	kit.weigh(hand, lambda p: {hand_bone: 1.0 - smoothstep(0.85, 0.88, p.z) * 0.5, fore: smoothstep(0.85, 0.88, p.z) * 0.5})
	kit.weigh(thumb, lambda p: {hand_bone: 1.0})
	turn = kit.rotation_about((sx, 0.0, SHOULDER_Z), "Y", -side * ARM_OUT_DEGREES)
	for part in (sleeve, arm, hand, thumb):
		kit.transform_mesh(part, turn)
	return [sleeve, arm, hand, thumb], turn


def build_leg(mats, side: int):
	skin = mats["skin"]
	x = side * HIP_X
	n = side_name(side)
	ring = kit.superellipse(10, exponent=2.2, front_angle=90.0)
	rings = [(0.10, .047, .055, 0, .005), (0.14, .045, .052), (0.25, .046, .052, 0, -.004), (0.36, .052, .058, 0, -.010),
		(0.47, .050, .054, 0, .004), (0.56, .058, .062, 0, .004), (0.70, .068, .072, 0, .004), (0.83, .076, .080),
		(0.93, .072, .085, -side * 0.006, -.005)]
	leg = kit.loft("Leg" + n, ring, rings, [(LEG, (a[0] - 0.1) / 0.83, (b[0] - 0.1) / 0.83) for a, b in zip(rings, rings[1:])],
		material=skin, location=(x, 0.0, 0.0))
	kit.bake_transform(leg)
	thigh, shin, foot = "thigh." + n, "shin." + n, "foot." + n

	def leg_weights(p):
		t = smoothstep(0.45, 0.53, p.z)
		w = {thigh: t, shin: 1.0 - t}
		hips = smoothstep(0.86, 0.94, p.z) * 0.3
		if hips > 0.0:
			w["hips"] = hips
		return w
	kit.weigh(leg, leg_weights)
	# Sneaker: lofted heel to toe along +Y (built along Z, then laid down).
	shoe = kit.loft("Shoe" + n, kit.superellipse(10, exponent=2.5),
		[(-0.075, .030, .030, 0, -.055), (-0.065, .040, .045, 0, -.055), (-0.03, .046, .055, 0, -.060), (0.04, .048, .050, 0, -.052),
			(0.11, .050, .040, 0, -.043), (0.16, .047, .032, 0, -.035), (0.195, .036, .024, 0, -.029)],
		[(SHOE, i / 6.0, (i + 1) / 6.0) for i in range(6)], cap_bottom=SHOE_END, cap_top=SHOE_END, material=skin,
		location=(x, 0.0, 0.0))
	shoe.rotation_euler = (math.radians(-90.0), 0.0, 0.0)
	kit.bake_transform(shoe)
	kit.weigh(shoe, lambda p: {foot: 1.0, shin: smoothstep(0.075, 0.1, p.z) * 0.5 if p.y < 0.02 else 0.0})
	return [leg, shoe]


def build():
	kit.reset()
	paint()
	mats = {"skin": kit.material("M_Character", TEXTURE), "shirt": kit.material("M_CharacterShirt", TEXTURE)}
	parts = build_torso(mats) + build_head(mats)
	turns = {}
	for side in (1, -1):
		arm_parts, turns[side] = build_arm(mats, side)
		parts += arm_parts + build_leg(mats, side)
	body = kit.join("Body", parts)

	bones = [
		("hips", (0, 0, 0.95), (0, 0, 1.05), None),
		("spine", (0, 0, 1.05), (0, 0, 1.22), "hips"),
		("chest", (0, 0, 1.22), (0, 0, 1.46), "spine"),
		("neck", (0, 0, 1.47), (0, 0.01, 1.56), "chest"),
		("head", (0, 0.01, 1.56), (0, 0.01, 1.76), "neck"),
	]
	for side in (1, -1):
		n = side_name(side)
		sx = side * SHOULDER_X
		turn = turns[side]

		def at(z):
			return tuple(turn @ kit_vector((sx, 0.0, z)))
		bones += [
			("upperarm." + n, at(SHOULDER_Z), at(ELBOW_Z), "chest"),
			("forearm." + n, at(ELBOW_Z), at(WRIST_Z), "upperarm." + n),
			("hand." + n, at(WRIST_Z), at(HAND_TIP_Z), "forearm." + n),
			("thigh." + n, (side * HIP_X, 0, 0.92), (side * HIP_X, 0.005, 0.49), "hips"),
			("shin." + n, (side * HIP_X, 0.005, 0.49), (side * HIP_X, -0.01, 0.09), "thigh." + n),
			("foot." + n, (side * HIP_X, -0.01, 0.09), (side * HIP_X, 0.15, 0.025), "shin." + n),
		]
	rig = kit.armature("Armature", bones)
	kit.bind(body, rig)
	for side in (1, -1):
		n = side_name(side)
		kit.bone_socket("Hand" + n, rig, "hand." + n, turns[side] @ kit_vector((side * SHOULDER_X, 0.0, HAND_GRIP_Z)))
	kit.bone_socket("Mouth", rig, "head", (0.0, 0.098, 1.575))
	print("Character triangles:", kit.triangle_count(body))
	kit.save(os.path.join(HERE, "Character_Player_Base.blend"))


def kit_vector(v):
	from mathutils import Vector
	return Vector(v)


build()
