"""Builds Prop_Cigarette_01.blend and its texture T_Cigarette.png.

	blender -b --python assets/source/blender/props/Prop_Cigarette_01.py

A king-size filter cigarette: 84 mm long, 8 mm across, 22 mm cork filter. It lies
along +Y (the game's forward) with the filter end at the origin.

Game contract (game/items/cigarette/cigarette.tscn, cigarette_model.gd):
  Body           empty; its local +Z runs along the cigarette
    Filter       mesh
    Paper        mesh, origin at the filter end: scaled along Z as it burns down
    Ember        mesh, origin where it meets the paper; shown only when lit
      SOCKET_Tip the burning end (the lighter's flame goes here)
"""

import math
import os
import sys

sys.path.append(os.path.join(os.path.dirname(__file__), "..", "..", "scripts"))
import olddays_kit as kit  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
TEXTURE = kit.project_path("assets", "textures", "props", "T_Cigarette.png")

RADIUS = 0.004
FILTER = 0.022
PAPER = 0.062
SEGMENTS = 8

atlas = kit.Atlas(64, 64)
PAPER_SIDE = atlas.rect(0, 0, 32, 48)
FILTER_SIDE = atlas.rect(32, 0, 32, 48)
TOBACCO_END = atlas.rect(0, 48, 16, 16)
FILTER_END = atlas.rect(16, 48, 16, 16)
EMBER_SIDE = atlas.rect(32, 48, 16, 16)
EMBER_END = atlas.rect(48, 48, 16, 16)


def paint():
	c = kit.Canvas(64, 64)
	paper = kit.srgb("#ecebe4")
	# Paper: faintly laid, with the glued seam at the back (u = 0 / 1).
	c.rect(0, 0, 32, 48, paper)
	c.noise(0, 0, 32, 48, 0.025)
	for x in range(0, 32, 4):
		c.px[0:48, x] *= 0.985
	c.rect(0, 0, 1, 48, kit.srgb("#dcdad0"))
	c.rect(31, 0, 1, 48, kit.srgb("#dcdad0"))
	# Two thin gold lines just above the filter.
	gold = kit.srgb("#b8923a")
	c.rect(0, 44, 32, 1, gold)
	c.rect(0, 42, 32, 1, gold)
	# Filter: cork-print paper.
	c.rect(32, 0, 32, 48, kit.srgb("#c98d4f"))
	c.noise(32, 0, 32, 48, 0.07, grain=2)
	c.speckle(32, 0, 32, 48, kit.srgb("#9a6232"), 0.16)
	c.speckle(32, 0, 32, 48, kit.srgb("#e0aa6a"), 0.08)
	c.rect(32, 0, 32, 1, kit.srgb("#e8e2d2"))  # tipping paper edge, against the white paper
	c.rect(32, 2, 32, 1, gold)
	# Tobacco at the open end.
	c.rect(0, 48, 16, 16, kit.srgb("#7a4c26"))
	c.speckle(0, 48, 16, 16, kit.srgb("#a4733e"), 0.25)
	c.speckle(0, 48, 16, 16, kit.srgb("#4a2c14"), 0.2)
	c.disc(8, 56, 8.2, paper, ring=7.0)
	# Filter end: white fibres in a paper ring.
	c.rect(16, 48, 16, 16, kit.srgb("#e9e4d4"))
	c.noise(16, 48, 16, 16, 0.05)
	c.disc(24, 56, 8.2, kit.srgb("#c98d4f"), ring=7.0)
	# Ember side: glowing at the paper, grey ash further out.
	c.gradient_v(32, 48, 16, 16, kit.srgb("#7d7974"), kit.srgb("#ff8a2a"))
	c.rect(32, 60, 16, 4, kit.srgb("#ffb040"))
	c.rect(32, 57, 16, 3, kit.srgb("#e2521a"))
	c.speckle(32, 48, 16, 9, kit.srgb("#4a4744"), 0.25)
	c.speckle(32, 48, 16, 9, kit.srgb("#ff7a20"), 0.08)
	# Ember end: ash with a hot centre.
	c.rect(48, 48, 16, 16, kit.srgb("#6c6864"))
	c.disc(56, 56, 6.5, kit.srgb("#c8401a"))
	c.disc(56, 56, 4.5, kit.srgb("#ff7a22"))
	c.disc(56, 56, 2.2, kit.srgb("#ffd070"))
	c.speckle(48, 48, 16, 16, kit.srgb("#4e4a46"), 0.12)
	c.save(TEXTURE)


def build():
	kit.reset()
	paint()
	cig = kit.material("M_Cigarette", TEXTURE)
	ember_mat = kit.material("M_CigaretteEmber", TEXTURE, emissive=True)
	ring = kit.circle(SEGMENTS)

	# Local +Z of Body points along world +Y (forward in the game).
	body = kit.empty("Body", rotation=(math.radians(-90.0), 0.0, 0.0))
	kit.loft("Filter", ring, [(0.0, RADIUS * 1.02, RADIUS * 1.02), (FILTER, RADIUS * 1.02, RADIUS * 1.02)],
		[(FILTER_SIDE, 0.0, 1.0)], cap_bottom=FILTER_END, material=cig, parent=body)
	kit.loft("Paper", ring, [(0.0, RADIUS, RADIUS), (PAPER, RADIUS, RADIUS)],
		[(PAPER_SIDE, 0.0, 1.0)], cap_top=TOBACCO_END, material=cig, parent=body, location=(0.0, 0.0, FILTER))
	ember = kit.loft("Ember", ring,
		[(-0.0008, RADIUS * 1.03, RADIUS * 1.03), (0.0016, RADIUS * 1.03, RADIUS * 1.03), (0.0048, RADIUS * 0.85, RADIUS * 0.85)],
		[(EMBER_SIDE, 0.0, 0.45), (EMBER_SIDE, 0.45, 1.0)], cap_top=EMBER_END, material=ember_mat,
		parent=body, location=(0.0, 0.0, FILTER + PAPER))
	kit.socket("Tip", (0.0, 0.0, 0.0048), parent=ember)
	kit.save(os.path.join(HERE, "Prop_Cigarette_01.blend"))


build()
