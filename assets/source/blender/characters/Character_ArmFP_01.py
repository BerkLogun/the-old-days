"""Builds Character_ArmFP_01.blend: your own right hand and forearm in first person.

	blender -b --python assets/source/blender/characters/Character_ArmFP_01.py

A loose fist (holding something) with the forearm going back and down towards the
camera. Same skin and texture as Character_Player_Base. The left hand in the game is
this one mirrored.

Game contract (game/player/player.tscn, FirstPersonItems):
  Hand   mesh; origin in the middle of the palm, where the item node sits. Forward
         (the fingers) is +Y, the game's forward; the thumb is on the inside (-X).
"""

import math
import os
import sys

sys.path.append(os.path.join(os.path.dirname(__file__), "..", "..", "scripts"))
import olddays_kit as kit  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
TEXTURE = kit.project_path("assets", "textures", "characters", "T_Character.png")

atlas = kit.Atlas(256, 256)
HAND = atlas.rect(192, 32, 64, 32)
SKIN = atlas.rect(192, 64, 64, 64)
SKIN_SMALL = atlas.rect(32, 192, 32, 32)


def lay_forward(obj):
	"""Built along Z (section y = down), turned so Z points forward (+Y)."""
	obj.rotation_euler = (math.radians(-90.0), 0.0, 0.0)
	kit.bake_transform(obj)


def build():
	kit.reset()
	skin = kit.material("M_Character", TEXTURE)
	section = kit.superellipse(10, exponent=2.8)
	# Back of the hand and palm, wrist to knuckles; then the curled fingers,
	# whose middle joints make the front of the fist.
	hand = kit.loft("Hand", section, [(-0.044, .019, .016), (-0.02, .024, .019), (0.012, .026, .020, 0, -.001),
		(0.03, .026, .019), (0.045, .025, .020, 0, .006), (0.055, .024, .019, 0, .015), (0.059, .021, .013, 0, .025)],
		[(SKIN, 0.0, 0.3), (HAND, 0.0, 0.3), (HAND, 0.3, 0.6), (HAND, 0.6, 0.75), (HAND, 0.75, 0.9), (HAND, 0.9, 1.0)],
		cap_top=atlas.rect(204, 56, 8, 6), material=skin)
	lay_forward(hand)
	thumb = kit.loft("Thumb", kit.circle(6), [(-0.022, .010, .010, -.019, .002), (0.008, .0095, .009, -.026, -.002),
		(0.034, .0075, .0075, -.024, -.006)], [(SKIN_SMALL, 0.0, 0.5), (SKIN_SMALL, 0.5, 1.0)],
		cap_top=atlas.rect(36, 196, 6, 6), material=skin)
	lay_forward(thumb)
	# Forearm: from inside the wrist back towards the camera, sloping down 15 degrees.
	forearm = kit.loft("Forearm", kit.circle(8), [(-0.01, .019, .017), (0.06, .023, .021, 0, -.002), (0.14, .027, .025, 0, -.003),
		(0.25, .030, .028, 0, -.003)], [(SKIN, 0.0, 0.3), (SKIN, 0.3, 0.6), (SKIN, 0.6, 1.0)], material=skin,
		location=(0.006, -0.04, -0.002))
	forearm.rotation_euler = (math.radians(90.0), 0.0, 0.0)
	kit.bake_transform(forearm)
	kit.transform_mesh(forearm, kit.rotation_about((0.0, -0.04, 0.0), "X", 15.0))
	arm = kit.join("Hand", [hand, thumb, forearm])
	print("Arm triangles:", kit.triangle_count(arm))
	kit.save(os.path.join(HERE, "Character_ArmFP_01.blend"))


build()
