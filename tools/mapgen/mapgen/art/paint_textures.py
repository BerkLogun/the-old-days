"""Paints the generated-map textures and writes their Godot materials.

	tools/mapgen/.venv/bin/python tools/mapgen/mapgen/art/paint_textures.py

Writes assets/textures/mapgen/T_Map*.png (+ .import) and assets/materials/M_Map*.tres
(every name in common.MATERIALS). Deterministic: fixed seeds, numpy only, the same
bytes on every run. Style and palette follow the hand-made environment kit
(assets/source/blender/environment/facade_kit.py, street_kit.py): the same paving,
asphalt, plaster and window colours, the same 5x7 pixel font for shop signs.

Two kinds of material (DESIGN.md "Materials and textures"):

- retro_world (world-projected, no UVs needed, `meters_per_tile`): terrain, asphalt,
  sidewalk, curb, path, grass, plaza, roof. Each texture is seamlessly tileable.
- retro_model (authored UVs): T_MapFacade, the facade atlas geometry/buildings.py maps
  every wall bay onto, and T_MapTree (bark + canopy) for geometry/vegetation.py.

The facade atlas (256 x 256) holds one picture per 3 m x 3 m bay ("module"), in four
plaster colours of 1980s-90s Izmir apartment blocks. Layout (pixels, y down):

	colour quadrants: colour k at (128 * (k % 2), 96 * (k // 2)), 128 x 96 each,
	  4 x 3 modules of 32 x 32 px:  slot s at (+32 * (s % 4), +32 * (s // 4))
	    0 wall, 1 window (net curtain), 2 window (shutter half down + air conditioner),
	    3 window (old bronze frame, pots), 4 balcony, 5 glazed-in balcony,
	    6 stairwell window, 7 small (bathroom) window,
	    8 entrance, 9 ground window with grille, 10 ground wall,
	    11 a colour-independent module (see SHARED_SLOTS)
	shops: y 192..255, four 64 x 64 modules (sharper: they are seen up close)

FACADE_MODULES maps every module name to its pixel rect; module_uv_rect() turns one
into a UV rect (Blender convention: v = 0 at the bottom of the image).
"""

from __future__ import annotations

import ast
import hashlib
import sys
from pathlib import Path

import numpy as np

if __package__ in (None, ""):
	sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
	from mapgen import common  # noqa: E402
else:
	from .. import common

TEXTURE_DIR = common.PROJECT_ROOT / "assets" / "textures" / "mapgen"
MATERIAL_DIR = common.PROJECT_ROOT / "assets" / "materials"
KIT_SCRIPT = common.PROJECT_ROOT / "assets" / "source" / "scripts" / "olddays_kit.py"
PLASTER_SOURCE = common.PROJECT_ROOT / "assets" / "textures" / "environment" / "T_Plaster.png"

# --- Facade atlas layout (shared with geometry/buildings.py) ------------------------

FACADE_SIZE = 256
MODULE_PX = 32
SHOP_PX = 64
PLASTER_COLOURS = {
	# Tints over the off-white plaster, like apartment_block.gd's plaster_color.
	"cream": (0.96, 0.91, 0.76),
	"ochre": (0.97, 0.82, 0.56),
	"pink": (0.95, 0.76, 0.66),
	"greywhite": (0.88, 0.89, 0.87),
}
COLOUR_NAMES = tuple(PLASTER_COLOURS)
COLOUR_SLOTS = ("wall", "window_net", "window_shutter", "window_bronze", "balcony", "balcony_glazed",
	"stair", "small_window", "entrance", "ground_window", "ground_wall")
# Slot 11 of each colour quadrant holds a module that has no plaster colour.
SHARED_SLOTS = ("unfinished", "plinth", "garage", "trim")
SHOPS = ("shop_bakkal", "shop_terzi", "shop_emlak", "shop_eczane")
# Which shops are open (shop window) and which have the steel shutter down.
SHOP_OPEN = {"shop_bakkal": True, "shop_terzi": False, "shop_emlak": False, "shop_eczane": True}
# Sub-rects of the "trim" module (pixels inside it, y down): x, y, w, h.
TRIM_PARTS = {"coping": (0, 0, 32, 8), "canopy": (0, 8, 32, 8), "metal": (0, 16, 16, 8),
	"dark_metal": (16, 16, 16, 8), "solar": (0, 24, 24, 8), "tank": (24, 24, 8, 8)}


def _facade_modules() -> dict[str, tuple[int, int, int, int]]:
	rects = {}
	for k, colour in enumerate(COLOUR_NAMES):
		qx, qy = 128 * (k % 2), 96 * (k // 2)
		for s, slot in enumerate(COLOUR_SLOTS):
			rects["%s/%s" % (colour, slot)] = (qx + 32 * (s % 4), qy + 32 * (s // 4), MODULE_PX, MODULE_PX)
		rects[SHARED_SLOTS[k]] = (qx + 96, qy + 64, MODULE_PX, MODULE_PX)
	for i, shop in enumerate(SHOPS):
		rects[shop] = (SHOP_PX * i, 192, SHOP_PX, SHOP_PX)
	tx, ty = rects["trim"][:2]
	for name, (x, y, w, h) in TRIM_PARTS.items():
		rects["trim/" + name] = (tx + x, ty + y, w, h)
	return rects


FACADE_MODULES = _facade_modules()


def px_to_uv(rect, size=FACADE_SIZE, inset=0.5):
	"""Pixel rect (x, y, w, h), y down -> UV rect (u0, v0, u1, v1), v up (Blender).
	inset (pixels) keeps nearest-filtered samples off the neighbouring module."""
	x, y, w, h = rect
	return ((x + inset) / size, 1.0 - (y + h - inset) / size, (x + w - inset) / size, 1.0 - (y + inset) / size)


def module_uv_rect(name: str, inset=0.5):
	return px_to_uv(FACADE_MODULES[name], FACADE_SIZE, inset)


# --- Tree atlas layout (shared with geometry/vegetation.py) -------------------------

TREE_SIZE = 128
TREE_PARTS = {
	"bark_pine": (0, 0, 16, 128),
	"bark_plane": (16, 0, 16, 128),
	"leaves_plane": (32, 0, 96, 32),
	"leaves_olive": (32, 32, 96, 32),
	"leaves_pine": (32, 64, 96, 32),
	"leaves_cypress": (32, 96, 96, 32),
}


def tree_uv_rect(name: str, inset=0.5):
	return px_to_uv(TREE_PARTS[name], TREE_SIZE, inset)


# --- World textures and materials ---------------------------------------------------

# name -> (texture size px, metres per tile, shader)
WORLD_TEXTURES = {
	"T_MapTerrain": (128, 8.0),
	"T_MapAsphalt": (128, 8.0),
	"T_MapSidewalk": (128, 4.0),
	"T_MapCurb": (64, 2.0),
	"T_MapPath": (128, 4.0),
	"T_MapGrass": (128, 6.0),
	"T_MapPlaza": (128, 4.0),
	"T_MapRoof": (128, 8.0),
}
MATERIAL_TEXTURES = {
	"M_MapTerrain": "T_MapTerrain", "M_MapAsphalt": "T_MapAsphalt", "M_MapSidewalk": "T_MapSidewalk",
	"M_MapCurb": "T_MapCurb", "M_MapPath": "T_MapPath", "M_MapGrass": "T_MapGrass",
	"M_MapPlaza": "T_MapPlaza", "M_MapRoof": "T_MapRoof", "M_MapFacade": "T_MapFacade",
	"M_MapTree": "T_MapTree", "M_MapFacadeFar": "T_MapFacadeFar",
}
MODEL_MATERIALS = ("M_MapFacade", "M_MapTree", "M_MapFacadeFar")


# --- Canvas -------------------------------------------------------------------------

def _load_font() -> tuple[dict, str]:
	"""The 5x7 pixel font of olddays_kit.py (read from its source: the kit imports bpy)."""
	tree = ast.parse(KIT_SCRIPT.read_text(encoding="utf-8"))
	font, accented = None, ""
	for node in tree.body:
		if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
			if node.targets[0].id == "FONT":
				font = ast.literal_eval(node.value)
			elif node.targets[0].id == "ACCENTED_ABOVE":
				accented = ast.literal_eval(node.value)
	if font is None:
		raise common.StageError("no FONT in %s" % KIT_SCRIPT)
	return font, accented


FONT, ACCENTED_ABOVE = _load_font()


class Canvas:
	"""An RGB float image painted with numpy, y down (the olddays_kit.Canvas API).

	Painting that crosses an edge wraps around when wrap=True, so tileable textures
	have no seams."""

	def __init__(self, width: int, height: int, color=(1.0, 1.0, 1.0), seed: int = 7):
		self.w = width
		self.h = height
		self.px = np.ones((height, width, 3), np.float32) * np.array(color, np.float32)
		self.rng = np.random.default_rng(seed)

	def _idx(self, x, y, w, h, wrap):
		if wrap:
			return np.ix_(np.arange(y, y + h) % self.h, np.arange(x, x + w) % self.w)
		x0, y0 = max(x, 0), max(y, 0)
		return np.ix_(np.arange(y0, min(y + h, self.h)), np.arange(x0, min(x + w, self.w)))

	def rect(self, x, y, w, h, color, wrap=False):
		self.px[self._idx(x, y, w, h, wrap)] = np.array(color, np.float32)

	def mul(self, x, y, w, h, factor, wrap=False):
		idx = self._idx(x, y, w, h, wrap)
		self.px[idx] = self.px[idx] * np.asarray(factor, np.float32)

	def blend(self, x, y, w, h, color, alpha, wrap=False):
		idx = self._idx(x, y, w, h, wrap)
		self.px[idx] = self.px[idx] * (1.0 - alpha) + np.array(color, np.float32) * alpha

	def gradient_v(self, x, y, w, h, top, bottom):
		t = np.linspace(0.0, 1.0, h, dtype=np.float32)[:, None, None]
		self.px[y:y + h, x:x + w] = np.array(top, np.float32) * (1.0 - t) + np.array(bottom, np.float32) * t

	def noise(self, x, y, w, h, amount, grain=1):
		"""Brightness noise; grain > 1 makes blotches grain px wide (tileable when
		w and h are multiples of grain)."""
		small = self.rng.normal(0.0, amount, (h // grain + 1, w // grain + 1, 1))
		big = np.repeat(np.repeat(small, grain, 0), grain, 1)[:h, :w]
		self.px[y:y + h, x:x + w] *= 1.0 + big.astype(np.float32)

	def colour_noise(self, x, y, w, h, amount):
		"""Per-channel noise (slight hue variation, like real materials)."""
		self.px[y:y + h, x:x + w] *= 1.0 + self.rng.normal(0.0, amount, (h, w, 3)).astype(np.float32)

	def field(self, w, h, cell):
		"""Smooth value noise in -1..1 that wraps around (w, h multiples of cell)."""
		gh, gw = h // cell, w // cell
		grid = self.rng.uniform(-1.0, 1.0, (gh, gw)).astype(np.float32)
		ys = (np.arange(h, dtype=np.float32) + 0.5) / cell - 0.5
		xs = (np.arange(w, dtype=np.float32) + 0.5) / cell - 0.5
		y0 = np.floor(ys).astype(int)
		x0 = np.floor(xs).astype(int)
		fy = (ys - y0)[:, None]
		fx = (xs - x0)[None, :]
		fy = fy * fy * (3 - 2 * fy)
		fx = fx * fx * (3 - 2 * fx)
		a = grid[np.ix_(y0 % gh, x0 % gw)]
		b = grid[np.ix_(y0 % gh, (x0 + 1) % gw)]
		c = grid[np.ix_((y0 + 1) % gh, x0 % gw)]
		d = grid[np.ix_((y0 + 1) % gh, (x0 + 1) % gw)]
		return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy

	def blotch(self, x, y, w, h, amount, cell):
		self.px[y:y + h, x:x + w] *= (1.0 + amount * self.field(w, h, cell))[:, :, None]

	def speckle(self, x, y, w, h, color, density):
		mask = self.rng.random((h, w)) < density
		self.px[y:y + h, x:x + w][mask] = np.array(color, np.float32)

	def disc(self, cx, cy, radius, color, ring=None, wrap=False, alpha=1.0):
		ys, xs = np.mgrid[0:self.h, 0:self.w]
		dx = xs + 0.5 - cx
		dy = ys + 0.5 - cy
		if wrap:
			dx = (dx + self.w / 2) % self.w - self.w / 2
			dy = (dy + self.h / 2) % self.h - self.h / 2
		d = np.hypot(dx, dy)
		mask = d <= radius
		if ring is not None:
			mask &= d > ring
		self.px[mask] = self.px[mask] * (1.0 - alpha) + np.array(color, np.float32) * alpha

	def line(self, points, color, wrap=True):
		for px, py in points:
			self.rect(int(px), int(py), 1, 1, color, wrap=wrap)

	def crack(self, x, y, length, color, wrap=True, drift=(-1, 2)):
		"""A 1 px random-walk crack going down (or sideways)."""
		pts = []
		for _ in range(length):
			pts.append((x, y))
			x += int(self.rng.integers(drift[0], drift[1]))
			y += 1
		self.line(pts, color, wrap)

	def text(self, x, y, string, color, scale=1, spacing=1):
		cx = x
		for ch in string:
			glyph = FONT.get(ch)
			if glyph is None:
				cx += 3 * scale
				continue
			top = y - (2 * scale if ch in ACCENTED_ABOVE else 0)
			for row, bits in enumerate(glyph):
				for col, bit in enumerate(bits):
					if bit == "#":
						self.rect(cx + col * scale, top + row * scale, scale, scale, color)
			cx += (len(glyph[0]) + spacing) * scale
		return cx - x - spacing * scale

	@staticmethod
	def text_width(string, scale=1, spacing=1):
		w = 0
		for ch in string:
			glyph = FONT.get(ch)
			w += ((len(glyph[0]) if glyph else 2) + spacing) * scale
		return w - spacing * scale

	def paste(self, x, y, pixels):
		h, w = pixels.shape[:2]
		self.px[y:y + h, x:x + w] = pixels

	def to_uint8(self) -> np.ndarray:
		return np.round(np.clip(self.px, 0.0, 1.0) * 255.0).astype(np.uint8)

	def save(self, path: Path) -> None:
		from PIL import Image
		path = Path(path)
		path.parent.mkdir(parents=True, exist_ok=True)
		Image.fromarray(self.to_uint8(), "RGB").save(path, format="PNG", optimize=False, compress_level=9)


def _shade(color, f):
	return tuple(min(1.0, v * f) for v in color)


# --- World (tileable) textures ------------------------------------------------------

def paint_asphalt() -> Canvas:
	"""8 m of worn town asphalt (16 px/m, like T_Street's road): aggregate, oily
	patches, two repair patches and a few cracks. No markings:
	the texture is projected in world space, so lines could not follow the road."""
	n = 128
	c = Canvas(n, n, (0.27, 0.27, 0.28), seed=11)
	c.noise(0, 0, n, n, 0.1)
	c.speckle(0, 0, n, n, (0.4, 0.4, 0.4), 0.06)
	c.speckle(0, 0, n, n, (0.2, 0.2, 0.21), 0.04)
	c.noise(0, 0, n, n, 0.05, grain=4)
	c.blotch(0, 0, n, n, 0.08, 32)
	# Repair patches: darker, smoother asphalt with a hard edge.
	for x, y, w, h in ((14, 20, 26, 17), (84, 78, 15, 21)):
		idx = c._idx(x, y, w, h, True)
		c.px[idx] = c.px[idx] * 0.75 + np.array((0.22, 0.22, 0.23), np.float32) * 0.25
		c.mul(x, y, w, 1, 0.9, wrap=True)
	# Oil stains and cracks.
	for cx, cy, r in ((30, 96, 7), (100, 20, 5), (110, 110, 6)):
		c.disc(cx, cy, r, (0.17, 0.17, 0.18), wrap=True, alpha=0.5)
	for x, y, length in ((40, 60, 30), (100, 40, 22), (8, 100, 26)):
		c.crack(x, y, length, (0.15, 0.15, 0.15))
	return c


def paint_sidewalk() -> Canvas:
	"""4 m of the street kit's paving: 0.5 m grey concrete slabs, a few replaced
	with redder ones or cracked, chewing gum."""
	n = 128
	c = Canvas(n, n, (0.38, 0.37, 0.35), seed=12)  # joints
	for ty in range(0, n, 16):
		for tx in range(0, n, 16):
			shade = float(c.rng.uniform(0.6, 0.7))
			tint = (shade, shade * 0.98, shade * 0.94)
			if c.rng.random() < 0.035:
				tint = (shade * 0.95, shade * 0.72, shade * 0.62)
			c.rect(tx + 1, ty + 1, 15, 15, tint)
			c.rect(tx + 1, ty + 1, 15, 1, _shade(tint, 1.04))
			if c.rng.random() < 0.12:
				cx = tx + int(c.rng.integers(3, 12))
				for i in range(15):
					c.rect(cx + (i // 4) * (1 if tx % 32 else -1), ty + 1 + i, 1, 1, (0.4, 0.39, 0.37))
	c.noise(0, 0, n, n, 0.05)
	c.noise(0, 0, n, n, 0.03, grain=8)
	c.blotch(0, 0, n, n, 0.05, 32)
	c.speckle(0, 0, n, n, (0.25, 0.24, 0.23), 0.01)
	return c


def paint_curb() -> Canvas:
	"""2 m of concrete kerb stone (the street kit's kerb face), joints every metre,
	dirtier towards the road."""
	n = 64
	c = Canvas(n, n, (0.6, 0.59, 0.56), seed=13)
	c.noise(0, 0, n, n, 0.06)
	c.noise(0, 0, n, n, 0.04, grain=4)
	c.speckle(0, 0, n, n, (0.45, 0.44, 0.42), 0.04)
	for jx in (0, 32):
		c.rect(jx, 0, 1, n, (0.36, 0.35, 0.33))
	# Dust and tyre scuffs, banded so a 10 cm face shows a little of each.
	c.px *= (1.0 - 0.1 * (0.5 + 0.5 * c.field(n, n, 16)))[:, :, None]
	return c


def paint_path() -> Canvas:
	"""4 m of park footpath: compacted reddish earth with fine gravel, worn smooth
	in the middle, a few larger stones."""
	n = 128
	c = Canvas(n, n, (0.6, 0.5, 0.38), seed=14)
	c.blotch(0, 0, n, n, 0.08, 32)
	c.blotch(0, 0, n, n, 0.05, 8)
	c.noise(0, 0, n, n, 0.06)
	c.speckle(0, 0, n, n, (0.72, 0.68, 0.6), 0.08)
	c.speckle(0, 0, n, n, (0.42, 0.35, 0.27), 0.06)
	for _ in range(26):
		x, y = int(c.rng.integers(0, n)), int(c.rng.integers(0, n))
		s = float(c.rng.uniform(0.62, 0.78))
		c.rect(x, y, 2, 2, (s, s * 0.97, s * 0.92), wrap=True)
		c.rect(x, y + 2, 2, 1, (0.4, 0.33, 0.25), wrap=True)
	return c


def paint_grass() -> Canvas:
	"""6 m of Aegean park grass in summer: patchy green, sun-dried yellow patches,
	bare earth showing through, a few clover-dark clumps."""
	n = 128
	c = Canvas(n, n, (0.36, 0.44, 0.2), seed=15)
	dry = 0.5 + 0.5 * c.field(n, n, 32)
	dry = np.clip((dry - 0.45) * 2.2, 0.0, 1.0)[:, :, None]
	c.px = c.px * (1.0 - dry) + np.array((0.6, 0.56, 0.32), np.float32) * dry
	c.blotch(0, 0, n, n, 0.1, 16)
	# Blades: short vertical 2 px strokes, light and dark.
	for col, count in (((0.5, 0.56, 0.28), 900), ((0.24, 0.32, 0.13), 900), ((0.7, 0.66, 0.42), 300)):
		xs = c.rng.integers(0, n, count)
		ys = c.rng.integers(0, n, count)
		for x, y in zip(xs, ys):
			c.blend(int(x), int(y), 1, 2, col, 0.7, wrap=True)
	earth = np.clip((c.field(n, n, 16) - 0.55) * 3.0, 0.0, 1.0)[:, :, None]
	c.px = c.px * (1.0 - earth) + np.array((0.52, 0.42, 0.3), np.float32) * earth
	c.noise(0, 0, n, n, 0.05)
	return c


def paint_plaza() -> Canvas:
	"""4 m of interlocking concrete pavers ("kilit parke"), the grey and faded-red
	paving of squares and car parks around 2000: rows of 25 x 12.5 cm stones in a
	stretcher bond, a few faded red ones replaced among the grey."""
	n = 128
	c = Canvas(n, n, (0.33, 0.32, 0.3), seed=16)  # sand joints
	for row in range(0, n // 4):
		y = row * 4
		offset = 4 if row % 2 else 0
		for k in range(n // 8):
			x = (k * 8 + offset) % n
			shade = float(c.rng.uniform(0.55, 0.66))
			col = (shade, shade * 0.99, shade * 0.95)
			if c.rng.random() < 0.04:
				col = (shade * 0.95, shade * 0.7, shade * 0.62)
			c.rect(x, y, 7, 3, col, wrap=True)
			c.rect(x, y, 7, 1, _shade(col, 1.05), wrap=True)
	c.noise(0, 0, n, n, 0.04)
	c.blotch(0, 0, n, n, 0.07, 32)
	c.speckle(0, 0, n, n, (0.26, 0.25, 0.24), 0.006)
	return c


def paint_terrain() -> Canvas:
	"""8 m of the ground between things: reddish-brown Aegean earth like
	ground_dirt.png, dry yellow grass in tufts, pebbles, faint wheel-worn patches."""
	n = 128
	c = Canvas(n, n, (0.5, 0.41, 0.3), seed=17)
	c.blotch(0, 0, n, n, 0.1, 32)
	c.blotch(0, 0, n, n, 0.06, 8)
	c.noise(0, 0, n, n, 0.07)
	grass = np.clip((c.field(n, n, 16) + 0.15) * 1.6, 0.0, 1.0)
	tufts = c.rng.random((n, n)) < 0.35 * grass
	c.px[tufts] = c.px[tufts] * 0.35 + np.array((0.66, 0.6, 0.38), np.float32) * 0.65
	dark = c.rng.random((n, n)) < 0.1 * grass
	c.px[dark] = c.px[dark] * 0.5 + np.array((0.42, 0.4, 0.24), np.float32) * 0.5
	c.speckle(0, 0, n, n, (0.66, 0.62, 0.56), 0.012)
	c.speckle(0, 0, n, n, (0.34, 0.27, 0.2), 0.03)
	return c


def paint_roof() -> Canvas:
	"""8 m of flat roof: grey cement screed in cast bays, bitumen sealing poured
	along the cracks and joints, rust-brown water stains, a patch of new tar."""
	n = 128
	c = Canvas(n, n, (0.56, 0.55, 0.52), seed=18)
	c.noise(0, 0, n, n, 0.05)
	c.blotch(0, 0, n, n, 0.07, 16)
	c.speckle(0, 0, n, n, (0.44, 0.43, 0.41), 0.05)
	c.speckle(0, 0, n, n, (0.66, 0.65, 0.62), 0.03)
	tar = (0.2, 0.2, 0.21)
	for j in (0, 64):  # screed bay joints, sealed with bitumen
		c.blend(j, 0, 1, n, tar, 0.6, wrap=True)
		c.blend(0, j, n, 1, tar, 0.6, wrap=True)
	for x, y, length in ((30, 10, 26), (90, 70, 18)):
		pts = []
		for _ in range(length):
			pts.append((x, y))
			pts.append((x + 1, y))
			x += int(c.rng.integers(-1, 2))
			y += 1
		c.line(pts, tar)
	for cx, cy, r in ((96, 30, 12), (40, 100, 9)):
		c.disc(cx, cy, r, (0.5, 0.42, 0.33), wrap=True, alpha=0.35)
		c.disc(cx, cy, r, (0.42, 0.36, 0.3), ring=r - 1.2, wrap=True, alpha=0.5)
	c.blend(72, 92, 20, 14, (0.22, 0.22, 0.23), 0.8, wrap=True)
	c.noise(72, 92, 20, 14, 0.08)
	return c


# --- Facade atlas -------------------------------------------------------------------

STONE = (0.5, 0.49, 0.47)
BAND = (0.9, 0.89, 0.86)
PVC = (0.9, 0.9, 0.87)
PVC_DARK = (0.7, 0.7, 0.68)
BRONZE = (0.42, 0.32, 0.21)
MARBLE = (0.93, 0.92, 0.89)
SKY_TOP = (0.55, 0.62, 0.68)
ROOM = (0.15, 0.16, 0.18)
CURTAIN = (0.86, 0.85, 0.8)
SHUTTER_SLATS = ((0.86, 0.8, 0.66), (0.72, 0.66, 0.53))


def _plaster_patch(tint) -> np.ndarray:
	"""The kit's T_Plaster (3 m square) brought down to a 32 px bay (4 x 4 average)
	and tinted: the same dirt streaks and cracks as the hand-made buildings."""
	from PIL import Image
	src = np.asarray(Image.open(PLASTER_SOURCE).convert("RGB"), np.float32) / 255.0
	h, w = src.shape[:2]
	f = h // MODULE_PX
	small = src.reshape(MODULE_PX, f, MODULE_PX, f, 3).mean(axis=(1, 3))
	# Keep a little of the texture's contrast that averaging takes away.
	mean = small.mean(axis=(0, 1), keepdims=True)
	small = mean + (small - mean) * 1.6
	return small * np.array(tint, np.float32)


class Module:
	"""Paints one module in place on the atlas canvas (local coordinates)."""

	def __init__(self, c: Canvas, rect):
		self.c = c
		self.x, self.y, self.w, self.h = rect

	def rect(self, x, y, w, h, color):
		self.c.rect(self.x + x, self.y + y, w, h, color)

	def mul(self, x, y, w, h, f):
		self.c.mul(self.x + x, self.y + y, w, h, f)

	def blend(self, x, y, w, h, color, alpha):
		self.c.blend(self.x + x, self.y + y, w, h, color, alpha)

	def grad(self, x, y, w, h, top, bottom):
		self.c.gradient_v(self.x + x, self.y + y, w, h, top, bottom)

	def noise(self, x, y, w, h, amount, grain=1):
		self.c.noise(self.x + x, self.y + y, w, h, amount, grain)

	def speckle(self, x, y, w, h, color, density):
		self.c.speckle(self.x + x, self.y + y, w, h, color, density)

	def text(self, x, y, s, color):
		return self.c.text(self.x + x, self.y + y, s, color)

	def fill(self, pixels):
		self.c.paste(self.x, self.y, pixels)


# Upper storey geometry (32 px = 3 m, 1 px ~ 9.4 cm; row 0 is the top of the storey).
WIN_X0, WIN_X1 = 8, 24        # 1.5 m wide opening
BOX_Y0, GLASS_Y0, GLASS_Y1 = 3, 6, 20   # shutter box 3..5, glass 6..19 (z 1.1 .. 2.5 m)
BAND_Y = 29                   # slab band rows 29..31


def _band(m: Module):
	"""Painted slab edge at the bottom of an upper storey, lit from above; the
	shadow it throws on the storey below is row 0 of every module."""
	m.rect(0, BAND_Y, 32, 3, BAND)
	m.rect(0, BAND_Y, 32, 1, _shade(BAND, 1.05))
	m.rect(0, 31, 32, 1, _shade(BAND, 0.86))
	m.noise(0, BAND_Y, 32, 3, 0.03)


def _top_shadow(m: Module):
	m.mul(0, 0, 32, 1, 0.84)
	m.mul(0, 1, 32, 1, 0.94)


def _glass(m: Module, x, y, w, h, dark=0.0):
	m.grad(x, y, w, h, tuple(v - dark for v in SKY_TOP), ROOM)
	for i in range(h):  # diagonal sheen
		sx = x + int(w * 0.7) - i // 2
		if x <= sx < x + w - 1:
			m.blend(sx, y + i, 1, 1, (0.85, 0.88, 0.9), 0.35)


def _net_curtain(m: Module, x, y, w, h, drape=(0.62, 0.2, 0.17)):
	m.blend(x, y, w, h, CURTAIN, 0.75)
	for i in range(0, w, 2):
		m.mul(x + i, y, 1, h, 0.9)
	m.rect(x, y - 2, 1, h + 2, drape)
	m.rect(x + w - 1, y - 2, 1, h + 2, drape)


def _pvc_frame(m: Module, x, y, w, h, frame=PVC, mullion=True):
	m.rect(x, y, w, 1, frame)
	m.rect(x, y + h - 1, w, 1, _shade(frame, 0.85))
	m.rect(x, y, 1, h, frame)
	m.rect(x + w - 1, y, 1, h, frame)
	if mullion:
		m.rect(x + w // 2, y, 1, h, frame)


def _shutter_box(m: Module, x0, x1, y0):
	m.rect(x0, y0, x1 - x0, 3, (0.89, 0.88, 0.84))
	m.rect(x0, y0 + 2, x1 - x0, 1, (0.74, 0.73, 0.69))
	m.rect(x0 + 1, y0 + 2, x1 - x0 - 2, 1, (0.32, 0.32, 0.32))  # the slot the shutter runs out of


def _reveal(m: Module, x0, x1, y0, y1):
	"""Shadow inside the window reveal: the wall is 14 cm deep, sun from above-left."""
	m.mul(x0 - 1, y0, 1, y1 - y0, 0.9)
	m.mul(x0, y0, 1, y1 - y0, 0.72)


def _sill(m: Module, x0, x1, y):
	m.rect(x0 - 1, y, x1 - x0 + 2, 1, MARBLE)
	m.mul(x0 - 1, y + 1, x1 - x0 + 2, 1, 0.78)
	m.mul(x0, y + 2, x1 - x0, 1, 0.92)
	# Rain streaks under the sill's ends.
	for sx in (x0, x1 - 1):
		m.mul(sx, y + 2, 1, 5, 0.93)


def _window(m: Module, kind: str):
	x0, x1, g0, g1 = WIN_X0, WIN_X1, GLASS_Y0, GLASS_Y1
	w, h = x1 - x0, g1 - g0
	_shutter_box(m, x0, x1, BOX_Y0)
	if kind == "bronze":
		_glass(m, x0, g0, w, h, dark=0.06)
		for px_, col in ((x0 + 2, (0.27, 0.46, 0.2)), (x0 + 7, (0.33, 0.52, 0.22)), (x0 + 12, (0.24, 0.42, 0.18))):
			m.rect(px_, g1 - 5, 3, 2, col)
			m.rect(px_ + 1, g1 - 6, 1, 1, col)
			m.rect(px_, g1 - 3, 3, 2, (0.62, 0.32, 0.18))
		m.rect(x0, g0, w, 1, BRONZE)
		m.rect(x0, g1 - 1, w, 1, BRONZE)
		for fx in (x0, x0 + 5, x0 + 10, x1 - 1):
			m.rect(fx, g0, 1, h, BRONZE)
	else:
		_glass(m, x0, g0, w, h)
		if kind == "net":
			_net_curtain(m, x0 + 1, g0 + 5, w - 2, h - 6)
		else:  # roller shutter half down, net curtain with green drapes below it
			_net_curtain(m, x0 + 1, g0 + 8, w - 2, h - 9, drape=(0.35, 0.42, 0.25))
			for row in range(g0, g0 + 7):
				m.rect(x0, row, w, 1, SHUTTER_SLATS[(row - g0) % 2])
			m.rect(x0, g0 + 7, w, 1, (0.55, 0.5, 0.4))
		_pvc_frame(m, x0, g0, w, h)
		m.rect(x0 + w // 2 - 2, g0 + h // 2, 1, 2, (0.6, 0.6, 0.58))  # handle
	_reveal(m, x0, x1, g0, g1)
	_sill(m, x0, x1, g1)


def _air_conditioner(m: Module, x, y):
	m.rect(x, y, 7, 4, (0.9, 0.9, 0.88))
	m.rect(x, y + 3, 7, 1, (0.7, 0.7, 0.68))
	m.rect(x + 1, y + 1, 3, 1, (0.6, 0.6, 0.6))
	m.rect(x + 5, y + 1, 1, 2, (0.5, 0.5, 0.5))
	m.mul(x, y + 4, 7, 1, 0.8)
	m.rect(x + 1, y + 4, 1, 3, (0.4, 0.38, 0.35))  # condensate stain / pipe


def paint_upper(m: Module, plaster: np.ndarray, kind: str):
	m.fill(plaster)
	if kind == "window_net":
		_window(m, "net")
	elif kind == "window_shutter":
		_window(m, "shutter")
		_air_conditioner(m, 24, 20)
	elif kind == "window_bronze":
		_window(m, "bronze")
	elif kind == "small_window":
		m.rect(13, 7, 6, 6, PVC)
		m.rect(14, 8, 4, 4, (0.72, 0.75, 0.74))
		m.noise(14, 8, 4, 4, 0.06)
		_reveal(m, 13, 19, 7, 13)
		_sill(m, 13, 19, 13)
		# A drain pipe down the wall beside it.
		m.rect(27, 0, 1, 29, (0.8, 0.8, 0.78))
		m.rect(28, 0, 1, 29, (0.62, 0.62, 0.6))
	elif kind == "stair":
		# Tall reeded-glass stairwell window at the half landing, no shutter.
		x0, x1, y0, y1 = 12, 20, 3, 25
		m.rect(x0, y0, x1 - x0, y1 - y0, PVC)
		m.grad(x0 + 1, y0 + 1, x1 - x0 - 2, y1 - y0 - 2, (0.64, 0.7, 0.72), (0.44, 0.49, 0.51))
		for gx in range(x0 + 1, x1 - 1, 2):
			m.mul(gx, y0 + 1, 1, y1 - y0 - 2, 1.1)
		m.rect(x0, (y0 + y1) // 2, x1 - x0, 1, PVC)
		_reveal(m, x0, x1, y0, y1)
		_sill(m, x0, x1, y1)
	elif kind in ("balcony", "balcony_glazed"):
		_balcony(m, plaster, glazed=kind == "balcony_glazed")
	_band(m)
	_top_shadow(m)
	m.noise(0, 0, 32, 32, 0.015)


def _balcony(m: Module, plaster: np.ndarray, glazed: bool):
	"""A 1.2 m deep balcony seen from the street, painted flat: the shaded recess
	with the balcony door and a window, the solid plastered parapet in front (with
	its concrete coping), the slab edge below. The glazed variant has the
	aluminium sliding windows Izmir residents put on top of the parapet."""
	x0, x1 = 1, 31
	recess = plaster[0:BAND_Y] * 0.62
	m.c.px[m.y:m.y + BAND_Y, m.x + x0:m.x + x1] = recess[:, x0:x1]
	# The balcony door (left) and a window (right) in the back wall.
	_glass(m, 5, 5, 7, 15, dark=0.05)
	_net_curtain(m, 6, 9, 5, 10)
	_pvc_frame(m, 5, 5, 7, 15, mullion=False)
	_glass(m, 15, 6, 12, 8)
	_net_curtain(m, 16, 9, 10, 5)
	_pvc_frame(m, 15, 6, 12, 8)
	m.mul(4, 5, 24, 15, 0.8)  # in the balcony's shade
	m.rect(5, 3, 23, 2, _shade((0.89, 0.88, 0.84), 0.8))  # shutter boxes, shaded
	# The underside of the balcony above.
	m.rect(x0, 0, x1 - x0, 2, _shade(BAND, 0.6))
	# Parapet: plaster, 1 m high (rows 18..28), coping on top, a little lighter (sunlit).
	py = 18
	m.c.px[m.y + py:m.y + BAND_Y, m.x + x0:m.x + x1] = plaster[py:BAND_Y, x0:x1] * 1.04
	m.rect(x0 - 1, py - 1, x1 - x0 + 2, 2, (0.82, 0.81, 0.78))
	m.rect(x0 - 1, py - 1, x1 - x0 + 2, 1, (0.92, 0.91, 0.88))
	m.mul(x0, py + 1, x1 - x0, 1, 0.88)
	# Side walls of the balcony, edge-on: a darker line each side.
	m.mul(x0, 0, 1, BAND_Y, 0.8)
	m.mul(x1 - 1, 0, 1, BAND_Y, 0.8)
	if glazed:
		g0, g1 = 3, py - 1
		_glass(m, x0 + 1, g0, x1 - x0 - 2, g1 - g0, dark=0.02)
		m.mul(x0 + 1, g0 + 6, x1 - x0 - 2, g1 - g0 - 6, 0.9)
		for fx in range(x0, x1, 7):
			m.rect(fx, g0, 1, g1 - g0, (0.78, 0.79, 0.8))
		m.rect(x0, g0, x1 - x0, 1, (0.78, 0.79, 0.8))
		m.rect(x1 - 1, g0, 1, g1 - g0, (0.78, 0.79, 0.8))
	else:
		# Laundry on a line and a pot of geraniums on the parapet.
		for i, col in enumerate(((0.9, 0.9, 0.88), (0.35, 0.45, 0.7), (0.85, 0.3, 0.25), (0.92, 0.92, 0.9))):
			m.rect(6 + i * 4, 12, 3, 3 + (i % 2), col)
		m.rect(5, 11, 20, 1, (0.4, 0.4, 0.4))
		m.rect(24, py - 3, 3, 2, (0.75, 0.15, 0.15))
		m.rect(24, py - 2, 3, 1, (0.3, 0.5, 0.2))


PLINTH_Y = 27  # ground floor: stone plinth rows 27..31 (0.45 m)


def _plinth(m: Module, x0=0, x1=32):
	stone = m.c.px[m.y + PLINTH_Y:m.y + 32, m.x + x0:m.x + x1]
	stone[:] = np.array(STONE, np.float32)
	bx = x0
	row_ys = (PLINTH_Y + 1, PLINTH_Y + 3)
	for r, ry in enumerate(row_ys):
		bx = x0 - (2 if r else 0)
		while bx < x1:
			bw = int(m.c.rng.integers(3, 6))
			s = float(m.c.rng.uniform(0.44, 0.58))
			a = max(bx, x0)
			m.rect(a, ry, max(0, min(bx + bw, x1) - a), 2, (s, s * 0.98, s * 0.95))
			bx += bw + 1
	m.rect(x0, PLINTH_Y, x1 - x0, 1, (0.72, 0.71, 0.68))  # cap stone
	m.noise(x0, PLINTH_Y, x1 - x0, 32 - PLINTH_Y, 0.06)


def paint_ground(m: Module, plaster: np.ndarray, kind: str):
	m.fill(plaster)
	if kind == "ground_window":
		x0, x1, g0, g1 = WIN_X0, WIN_X1, 7, 19
		_shutter_box(m, x0, x1, 4)
		_glass(m, x0, g0, x1 - x0, g1 - g0, dark=0.06)
		_net_curtain(m, x0 + 1, g0 + 4, x1 - x0 - 2, g1 - g0 - 5, drape=(0.5, 0.38, 0.2))
		_pvc_frame(m, x0, g0, x1 - x0, g1 - g0)
		_reveal(m, x0, x1, g0, g1)
		_sill(m, x0, x1, g1)
		# Iron grille in front, painted black, with a curl at the top.
		for gx in range(x0, x1 + 1, 3):
			m.rect(min(gx, x1 - 1), g0 - 1, 1, g1 - g0 + 1, (0.13, 0.13, 0.13))
		for gy in (g0, g1 - 3):
			m.rect(x0 - 1, gy, x1 - x0 + 2, 1, (0.13, 0.13, 0.13))
		_plinth(m)
	elif kind == "entrance":
		_entrance(m)
	else:
		_plinth(m)
	_top_shadow(m)
	m.noise(0, 0, 32, 27, 0.015)


def _entrance(m: Module):
	"""Recessed bronze double door with wired glass and a transom, marble step,
	concrete canopy, house number, name plaque, bells and a lamp."""
	x0, x1, y0 = 9, 23, 5
	m.rect(x0 - 1, y0, x1 - x0 + 2, 32 - y0, (0.3, 0.27, 0.22))  # reveal in shadow
	_glass(m, x0, y0 + 1, x1 - x0, 31 - y0 - 1, dark=0.1)
	for gy in range(y0 + 1, 31, 2):  # wire mesh
		for gx in range(x0 + (gy // 2) % 2, x1, 2):
			m.blend(gx, gy, 1, 1, (0.45, 0.47, 0.48), 0.5)
	m.rect(x0, y0, x1 - x0, 1, BRONZE)
	m.rect(x0, y0 + 5, x1 - x0, 1, BRONZE)  # transom bar
	m.rect(x0, y0, 1, 32 - y0, BRONZE)
	m.rect(x1 - 1, y0, 1, 32 - y0, BRONZE)
	m.rect((x0 + x1) // 2, y0 + 5, 1, 32 - y0 - 5, BRONZE)
	m.rect(x0, 26, x1 - x0, 5, (0.5, 0.42, 0.3))  # kick plates
	m.rect(x0 + 1, 26, x1 - x0 - 2, 1, (0.62, 0.53, 0.4))
	m.rect((x0 + x1) // 2 - 2, 15, 1, 6, (0.8, 0.74, 0.6))  # push bars
	m.rect((x0 + x1) // 2 + 2, 15, 1, 6, (0.8, 0.74, 0.6))
	m.rect(x0 - 2, 31, x1 - x0 + 4, 1, MARBLE)  # step
	# Canopy: a concrete slab over the door; its edge, and its shadow on the door.
	m.rect(5, 1, 22, 3, BAND)
	m.rect(5, 1, 22, 1, _shade(BAND, 1.05))
	m.rect(5, 3, 22, 1, _shade(BAND, 0.8))
	m.mul(6, 4, 20, 3, 0.7)
	# Number plate (blue), name plaque (marble), bells, lamp.
	m.rect(4, 9, 3, 2, (0.12, 0.26, 0.6))
	m.rect(5, 9, 1, 1, (0.95, 0.95, 0.95))
	m.rect(2, 13, 5, 4, MARBLE)
	m.rect(3, 14, 3, 1, (0.25, 0.25, 0.25))
	m.rect(3, 15, 2, 1, (0.35, 0.35, 0.35))
	m.rect(25, 14, 2, 4, (0.7, 0.7, 0.68))
	m.rect(25, 15, 1, 1, (0.25, 0.25, 0.25))
	m.rect(25, 17, 1, 1, (0.25, 0.25, 0.25))
	m.rect(25, 8, 3, 2, (0.95, 0.93, 0.82))
	_plinth(m, 0, x0 - 2)
	_plinth(m, x1 + 2, 32)


def paint_unfinished(m: Module):
	"""A storey of an unfinished building (very common then): grey concrete frame,
	red hollow-brick infill, an empty window hole."""
	m.rect(0, 0, 32, 32, (0.68, 0.37, 0.27))
	for row in range(0, 28, 2):
		m.rect(0, row + 1, 32, 1, (0.6, 0.56, 0.5))  # mortar beds
		off = 0 if (row // 2) % 2 else 2
		for jx in range(off, 32, 4):
			m.rect(jx, row, 1, 1, (0.6, 0.56, 0.5))
	m.c.colour_noise(m.x, m.y, 32, 28, 0.05)
	m.rect(0, 0, 3, 32, (0.6, 0.6, 0.58))  # columns and slab: raw concrete
	m.rect(29, 0, 3, 32, (0.6, 0.6, 0.58))
	m.rect(0, 28, 32, 4, (0.62, 0.62, 0.6))
	m.noise(0, 0, 3, 32, 0.08)
	m.noise(29, 0, 3, 32, 0.08)
	m.noise(0, 28, 32, 4, 0.08)
	m.rect(9, 6, 14, 14, (0.1, 0.1, 0.1))  # empty hole
	m.rect(9, 6, 14, 1, (0.55, 0.55, 0.52))  # lintel
	m.mul(0, 28, 32, 1, 0.82)
	m.speckle(3, 26, 26, 2, (0.45, 0.42, 0.38), 0.3)  # mortar drips


def paint_plinth(m: Module):
	"""Rough-cut grey stone of basements and foundations, 3 m square, tileable."""
	m.rect(0, 0, 32, 32, (0.36, 0.35, 0.33))  # joints
	for ry in range(0, 32, 4):
		bx = -int(m.c.rng.integers(0, 4))
		while bx < 32:
			bw = int(m.c.rng.integers(3, 7))
			s = float(m.c.rng.uniform(0.44, 0.58))
			a = max(bx, 0)
			w = min(bx + bw, 32) - a
			if w > 0:
				m.rect(a, ry, w, 3, (s, s * 0.98, s * 0.95))
				m.rect(a, ry, w, 1, (s * 1.08, s * 1.06, s * 1.02))
			bx += bw + 1
	m.noise(0, 0, 32, 32, 0.06)


def paint_garage(m: Module):
	"""A garage bay: painted up-and-over steel door in a plain concrete-grey wall."""
	wall = (0.7, 0.69, 0.66)
	m.rect(0, 0, 32, 32, wall)
	m.noise(0, 0, 32, 32, 0.04)
	m.noise(0, 0, 32, 32, 0.03, grain=4)
	door = (0.38, 0.46, 0.42)
	x0, x1, y0 = 3, 29, 8
	m.rect(x0 - 1, y0 - 1, x1 - x0 + 2, 1, (0.5, 0.5, 0.48))
	for row in range(y0, 31):
		m.rect(x0, row, x1 - x0, 1, door if (row - y0) % 3 else _shade(door, 0.78))
	m.rect(x0, 31, x1 - x0, 1, (0.3, 0.3, 0.3))
	m.rect(15, 24, 2, 1, (0.75, 0.75, 0.72))  # handle
	m.speckle(x0, y0, x1 - x0, 32 - y0, (0.5, 0.36, 0.25), 0.03)  # rust
	m.mul(x0, y0, x1 - x0, 2, 0.8)
	m.mul(0, 0, 32, 1, 0.84)


def paint_trim(m: Module):
	"""Small parts: parapet coping, canopy slab edge, galvanised and dark metal,
	a solar water heater's collector glass and its tank."""
	c = m.c
	x, y = m.x, m.y
	c.rect(x, y, 32, 8, (0.74, 0.73, 0.7))
	c.noise(x, y, 32, 8, 0.05, grain=2)
	c.rect(x, y + 7, 32, 1, (0.58, 0.57, 0.54))
	c.rect(x, y + 8, 32, 8, BAND)
	c.noise(x, y + 8, 32, 8, 0.03)
	c.rect(x, y + 16, 16, 8, (0.6, 0.62, 0.62))
	c.noise(x, y + 16, 16, 8, 0.05)
	c.rect(x + 16, y + 16, 16, 8, (0.16, 0.18, 0.17))
	c.rect(x, y + 24, 24, 8, (0.14, 0.2, 0.3))  # collector: dark blue glass, silver frame and fins
	for fx in range(x + 2, x + 23, 3):
		c.rect(fx, y + 25, 1, 6, (0.24, 0.3, 0.4))
	c.rect(x, y + 24, 24, 1, (0.75, 0.76, 0.78))
	c.rect(x, y + 31, 24, 1, (0.75, 0.76, 0.78))
	c.rect(x + 24, y + 24, 8, 8, (0.82, 0.82, 0.8))  # tank
	c.rect(x + 24, y + 30, 8, 2, (0.62, 0.62, 0.6))


# Shops: 64 px = 3 m (1 px ~ 4.7 cm), row 0 at the top of the storey.
SHOP_SIGN = (1, 12)     # rows of the sign board
SHOP_BOX = (12, 16)     # kepenk housing
SHOP_OPEN_Y = 16        # the opening runs from here to the ground


def _shop_frame(m: Module, sign: str, bg, fg):
	"""Marble-clad piers, the sign board, the steel shutter's housing."""
	m.rect(0, 0, 64, 64, (0.8, 0.8, 0.78))
	m.noise(0, 0, 64, 64, 0.03)
	for vx in (1, 62):  # veins in the marble
		m.rect(vx, 20, 1, 9, (0.68, 0.68, 0.66))
		m.rect(vx + (1 if vx < 32 else -1), 40, 1, 7, (0.7, 0.7, 0.68))
	s0, s1 = SHOP_SIGN
	m.rect(2, s0, 60, s1 - s0, _shade(bg, 0.7))
	m.rect(3, s0 + 1, 58, s1 - s0 - 2, bg)
	tw = Canvas.text_width(sign)
	accent = any(ch in ACCENTED_ABOVE for ch in sign)
	m.text(3 + (58 - tw) // 2, s0 + (3 if accent else 2), sign, fg)
	m.noise(2, s0, 60, s1 - s0, 0.03)
	m.mul(2, s1, 60, 1, 0.7)
	b0, b1 = SHOP_BOX
	m.rect(3, b0, 58, b1 - b0, (0.62, 0.64, 0.65))
	m.rect(3, b0, 58, 1, (0.75, 0.77, 0.78))
	m.rect(3, b1 - 1, 58, 1, (0.4, 0.41, 0.42))
	m.rect(1, 63, 62, 1, MARBLE)  # threshold


def _kepenk(m: Module, x0, x1, y0, y1):
	"""The rolling steel shutter, down: ribs, bottom bar with handles, rust, dust."""
	ribs = ((0.66, 0.69, 0.71), (0.55, 0.58, 0.6), (0.4, 0.42, 0.44))
	for row in range(y0, y1 - 3):
		m.rect(x0, row, x1 - x0, 1, ribs[(row - y0) % 3])
	m.rect(x0, y1 - 3, x1 - x0, 3, (0.35, 0.36, 0.37))
	m.rect(x0 + 10, y1 - 2, 5, 1, (0.2, 0.2, 0.2))
	m.rect(x1 - 15, y1 - 2, 5, 1, (0.2, 0.2, 0.2))
	m.speckle(x0, y0, x1 - x0, y1 - y0, (0.45, 0.3, 0.2), 0.02)
	n = 16
	m.c.px[m.y + y1 - 3 - n:m.y + y1 - 3, m.x + x0:m.x + x1] *= np.linspace(1.0, 0.84, n, dtype=np.float32)[:, None, None]
	# A torn notice taped to it.
	m.rect(x0 + 34, y0 + 14, 7, 9, (0.93, 0.92, 0.86))
	for ly in range(y0 + 16, y0 + 22, 2):
		m.rect(x0 + 35, ly, 5, 1, (0.3, 0.3, 0.35))


def _shop_window(m: Module, x0, x1, y0, y1, dark=0.12):
	_glass(m, x0, y0, x1 - x0, y1 - y0, dark=dark)
	frame = (0.7, 0.71, 0.72)
	m.rect(x0, y0, x1 - x0, 1, frame)
	m.rect(x0, y0, 1, y1 - y0, frame)
	m.rect(x1 - 1, y0, 1, y1 - y0, frame)
	return frame


def paint_shop(m: Module, name: str):
	x0, x1, y0, y1 = 3, 61, SHOP_OPEN_Y, 63
	m.mul(2, y0, 1, y1 - y0, 0.75)
	if name == "shop_bakkal":
		_shop_frame(m, "BAKKAL", (0.75, 0.12, 0.1), (1.0, 1.0, 0.95))
		frame = _shop_window(m, x0, x1, y0, y1)
		# Shelves of goods behind the window, crates of fruit and the door.
		m.grad(x0 + 2, y0 + 4, 36, y1 - y0 - 6, (0.33, 0.31, 0.27), (0.2, 0.19, 0.17))
		goods = [(0.75, 0.2, 0.15), (0.9, 0.75, 0.2), (0.2, 0.4, 0.7), (0.85, 0.85, 0.8), (0.3, 0.55, 0.25),
			(0.9, 0.5, 0.15), (0.6, 0.15, 0.4)]
		for shelf in range(5):
			sy = y0 + 6 + shelf * 7
			m.rect(x0 + 2, sy + 5, 36, 1, (0.55, 0.5, 0.42))
			px_ = x0 + 3
			while px_ < x0 + 37:
				gw = int(m.c.rng.integers(2, 4))
				gh = int(m.c.rng.integers(2, 5))
				m.rect(px_, sy + 5 - gh, min(gw, x0 + 38 - px_), gh, goods[int(m.c.rng.integers(0, len(goods)))])
				px_ += gw + 1
		m.rect(x0 + 1, y1 - 8, 38, 8, (0.35, 0.28, 0.2))  # crates out front
		for i in range(9):
			m.rect(x0 + 2 + i * 4, y1 - 9, 3, 2, (0.85, 0.3, 0.1) if i % 3 else (0.9, 0.75, 0.1))
		m.rect(x0 + 39, y0, 1, y1 - y0, frame)
		m.rect(x0 + 42, y0 + 20, 1, 6, (0.85, 0.85, 0.85))  # door handle
		m.rect(x0 + 45, y0 + 8, 8, 4, (0.85, 0.15, 0.1))  # "open" card
		m.rect(x0 + 46, y0 + 9, 6, 1, (1.0, 1.0, 1.0))
	elif name == "shop_eczane":
		_shop_frame(m, "ECZANE", (0.96, 0.96, 0.95), (0.82, 0.1, 0.1))
		frame = _shop_window(m, x0, x1, y0, y1, dark=0.04)
		m.grad(x0 + 2, y0 + 3, 34, y1 - y0 - 4, (0.86, 0.87, 0.86), (0.6, 0.62, 0.6))  # bright inside
		for shelf in range(5):
			sy = y0 + 6 + shelf * 7
			m.rect(x0 + 2, sy + 5, 34, 1, (0.7, 0.72, 0.7))
			for k in range(0, 32, 3):
				col = ((0.95, 0.95, 0.95), (0.3, 0.55, 0.75), (0.9, 0.9, 0.85), (0.4, 0.65, 0.4))[(k + shelf) % 4]
				m.rect(x0 + 3 + k, sy + 2, 2, 3, col)
		m.rect(x0 + 36, y0, 1, y1 - y0, frame)
		m.rect(x0 + 39, y0 + 20, 1, 6, (0.85, 0.85, 0.85))
		m.rect(x0 + 44, y0 + 6, 10, 10, (0.95, 0.95, 0.95))  # "NÖBETÇİ" duty notice
		m.rect(x0 + 45, y0 + 8, 8, 1, (0.8, 0.1, 0.1))
		m.rect(x0 + 45, y0 + 11, 8, 1, (0.3, 0.3, 0.3))
		m.rect(x0 + 45, y0 + 13, 6, 1, (0.3, 0.3, 0.3))
	elif name == "shop_terzi":
		_shop_frame(m, "TERZİ", (0.95, 0.85, 0.45), (0.1, 0.15, 0.4))
		_kepenk(m, x0, x1, y0, y1)
	else:
		_shop_frame(m, "EMLAK", (0.12, 0.3, 0.6), (1.0, 1.0, 1.0))
		_kepenk(m, x0, x1, y0, y1)
	m.noise(0, 0, 64, 64, 0.012)


def paint_facade() -> Canvas:
	c = Canvas(FACADE_SIZE, FACADE_SIZE, (0.5, 0.5, 0.5), seed=21)
	for colour in COLOUR_NAMES:
		plaster = _plaster_patch(PLASTER_COLOURS[colour])
		for slot in COLOUR_SLOTS:
			m = Module(c, FACADE_MODULES["%s/%s" % (colour, slot)])
			if slot.startswith("ground") or slot == "entrance":
				paint_ground(m, plaster, slot)
			else:
				paint_upper(m, plaster, slot)
	paint_unfinished(Module(c, FACADE_MODULES["unfinished"]))
	paint_plinth(Module(c, FACADE_MODULES["plinth"]))
	paint_garage(Module(c, FACADE_MODULES["garage"]))
	paint_trim(Module(c, FACADE_MODULES["trim"]))
	for shop in SHOPS:
		paint_shop(Module(c, FACADE_MODULES[shop]), shop)
	return c


# --- Tree atlas ---------------------------------------------------------------------

def paint_tree() -> Canvas:
	"""Bark strips (wrapped round the trunks) and canopy leaf masses, lighter at the
	top where the sun hits them (canopy UVs run bottom -> top)."""
	c = Canvas(TREE_SIZE, TREE_SIZE, (0.3, 0.3, 0.3), seed=31)
	# Pine: red-brown plates with dark fissures.
	x, y, w, h = TREE_PARTS["bark_pine"]
	c.rect(x, y, w, h, (0.42, 0.28, 0.2))
	for ry in range(0, h, 6):
		for rx in range(0, w, 4):
			s = float(c.rng.uniform(0.85, 1.15))
			c.mul(x + rx + (ry // 6) % 2 * 2, y + ry, 3, 5, s)
		c.rect(x, y + ry + 5, w, 1, (0.22, 0.15, 0.11))
	c.noise(x, y, w, h, 0.06)
	# Plane / olive: grey-green with pale flaking patches.
	x, y, w, h = TREE_PARTS["bark_plane"]
	c.rect(x, y, w, h, (0.44, 0.43, 0.36))
	c.noise(x, y, w, h, 0.05, grain=2)
	for _ in range(40):
		px_, py_ = int(c.rng.integers(0, w)), int(c.rng.integers(0, h))
		c.rect(x + px_, y + py_, int(c.rng.integers(2, 4)), int(c.rng.integers(2, 5)),
			(0.62, 0.6, 0.5) if c.rng.random() < 0.6 else (0.34, 0.36, 0.29), wrap=False)
	for gx in range(x + 3, x + w, 5):
		c.mul(gx, y, 1, h, 0.85)
	for name, base, light, dark in (
		("leaves_plane", (0.3, 0.45, 0.17), (0.5, 0.63, 0.27), (0.14, 0.24, 0.09)),
		("leaves_olive", (0.4, 0.46, 0.33), (0.58, 0.64, 0.5), (0.22, 0.27, 0.19)),
		("leaves_pine", (0.2, 0.32, 0.17), (0.34, 0.46, 0.24), (0.09, 0.16, 0.08)),
		("leaves_cypress", (0.13, 0.24, 0.14), (0.24, 0.36, 0.2), (0.06, 0.12, 0.07)),
	):
		x, y, w, h = TREE_PARTS[name]
		c.gradient_v(x, y, w, h, _shade(base, 1.15), _shade(base, 0.72))
		# Leaf clusters: lit blobs (more of them towards the top), darker hollows between
		# (rare and never near-black: on the closed v0.3 crowns they must not read as holes).
		f1 = c.field(96, 48, 6)[:h, :w]
		f2 = c.field(96, 48, 3)[:h, :w]
		t = np.linspace(0.0, 1.0, h, dtype=np.float32)[:, None]
		lit = (f1 * 0.6 + f2 * 0.4) > 0.05 + 0.5 * t
		gap = (f1 * 0.5 + f2 * 0.5) < -0.42 + 0.2 * t
		region = c.px[y:y + h, x:x + w]
		region[lit] = region[lit] * 0.4 + np.array(light, np.float32) * 0.6
		region[gap] = region[gap] * 0.6 + np.array(dark, np.float32) * 0.4
		c.colour_noise(x, y, w, h, 0.04)
		c.speckle(x, y, w, h, _shade(light, 1.1), 0.02)
	return c


# --- Far facade (building LODs, geometry/lod.py) -------------------------------------
# Separate from the atlas above: T_MapFacadeFar is what the far building stand-ins
# (geometry/lod.py, drawn beyond the LOD distance) show. 256 x 256 px, one band of
# FAR_BAND_ROWS storey rows (8 px each) per plaster colour (COLOUR_NAMES order, from the
# top); in each band, from the top: the parapet row (plain wall), 6 upper-storey rows,
# the ground-floor row. 32 bays of 8 px across, u wraps. Every bay/storey cell is a
# 4 x 4 box-filtered copy of an atlas module of the same colour (shops: 8 x 8), so the
# far facade has the near facade's average colours and window rhythm.

FAR_FACADE_SIZE = 256
FAR_CELL_PX = 8
FAR_BAND_ROWS = 8
FAR_UPPER = (("window_net", 0.27), ("window_shutter", 0.2), ("window_bronze", 0.14), ("balcony", 0.2),
	("balcony_glazed", 0.07), ("wall", 0.04), ("small_window", 0.04), ("stair", 0.04))
FAR_GROUND = (("ground_window", 0.45), ("ground_wall", 0.22), ("entrance", 0.1), ("garage", 0.05),
	("shop", 0.18))
# Box filtering washes the windows out, and the far walls have no balcony depth or
# shade: push every cell away from its colour's plain wall by this factor.
FAR_CONTRAST = 1.5


def _box_down(px: np.ndarray, out: int) -> np.ndarray:
	h, w = px.shape[:2]
	return px.reshape(out, h // out, out, w // out, 3).mean(axis=(1, 3))


def paint_facade_far() -> Canvas:
	atlas = paint_facade()
	c = Canvas(FAR_FACADE_SIZE, FAR_FACADE_SIZE, (0.5, 0.5, 0.5), seed=23)
	rng = np.random.default_rng(23)

	def module(name: str) -> np.ndarray:
		x, y, w, h = FACADE_MODULES[name]
		return _box_down(atlas.px[y:y + h, x:x + w], FAR_CELL_PX)

	def pick(options) -> str:
		names = [n for n, _w in options]
		weights = np.array([w for _n, w in options], np.float64)
		return names[int(rng.choice(len(names), p=weights / weights.sum()))]

	bays = FAR_FACADE_SIZE // FAR_CELL_PX
	for k, colour in enumerate(COLOUR_NAMES):
		y0 = k * FAR_BAND_ROWS * FAR_CELL_PX
		plain = module(colour + "/wall").mean(axis=(0, 1))
		for b in range(bays):
			x = b * FAR_CELL_PX
			for row in range(FAR_BAND_ROWS):
				if row == 0:
					name = colour + "/wall"
				elif row == FAR_BAND_ROWS - 1:
					name = pick(FAR_GROUND)
					if name == "shop":
						name = SHOPS[int(rng.integers(0, len(SHOPS)))]
					elif name != "garage":
						name = colour + "/" + name
				else:
					name = colour + "/" + pick(FAR_UPPER)
				y = y0 + row * FAR_CELL_PX
				cell = plain + (module(name) - plain) * FAR_CONTRAST
				c.px[y:y + FAR_CELL_PX, x:x + FAR_CELL_PX] = np.clip(cell, 0.0, 1.0)
	return c


# --- Godot files --------------------------------------------------------------------

def texture_res_path(name: str) -> str:
	return "res://assets/textures/mapgen/%s.png" % name


def import_file_text(name: str) -> str:
	"""The .import sidecar, as Godot writes it for the environment textures:
	lossless, mipmaps on, never VRAM-compressed. No uid line: Godot adds one."""
	res = texture_res_path(name)
	dest = "res://.godot/imported/%s.png-%s.ctex" % (name, hashlib.md5(res.encode("utf-8")).hexdigest())
	return "\n".join([
		"[remap]", "",
		'importer="texture"',
		'type="CompressedTexture2D"',
		'path="%s"' % dest,
		"metadata={",
		'"vram_texture": false',
		"}", "",
		"[deps]", "",
		'source_file="%s"' % res,
		'dest_files=["%s"]' % dest, "",
		"[params]", "",
		"compress/mode=0",
		"compress/high_quality=false",
		"compress/lossy_quality=0.7",
		"compress/uastc_level=0",
		"compress/rdo_quality_loss=0.0",
		"compress/hdr_compression=1",
		"compress/normal_map=0",
		"compress/channel_pack=0",
		"mipmaps/generate=true",
		"mipmaps/limit=-1",
		"roughness/mode=0",
		'roughness/src_normal=""',
		"process/channel_remap/red=0",
		"process/channel_remap/green=1",
		"process/channel_remap/blue=2",
		"process/channel_remap/alpha=3",
		"process/fix_alpha_border=true",
		"process/premult_alpha=false",
		"process/normal_map_invert_y=false",
		"process/hdr_as_srgb=false",
		"process/hdr_clamp_exposure=false",
		"process/size_limit=0",
		"detect_3d/compress_to=0",
		"",
	])


def material_text(material: str) -> str:
	texture = MATERIAL_TEXTURES[material]
	head = [
		'[gd_resource type="ShaderMaterial" load_steps=3 format=3]', "",
	]
	if material in MODEL_MATERIALS:
		return "\n".join(head + [
			'[ext_resource type="Shader" path="res://shaders/retro_model.gdshader" id="1_shader"]',
			'[ext_resource type="Texture2D" path="%s" id="2_tex"]' % texture_res_path(texture), "",
			"[resource]",
			'resource_name = "%s"' % material,
			'shader = ExtResource("1_shader")',
			'shader_parameter/albedo_texture = ExtResource("2_tex")',
			"shader_parameter/albedo_color = Color(1, 1, 1, 1)",
			"",
		])
	mpt = WORLD_TEXTURES[texture][1]
	return "\n".join(head + [
		'[ext_resource type="Shader" path="res://shaders/retro_world.gdshader" id="1_shader"]',
		'[ext_resource type="Texture2D" path="%s" id="2_tex"]' % texture_res_path(texture), "",
		"[resource]",
		'resource_name = "%s"' % material,
		'shader = ExtResource("1_shader")',
		'shader_parameter/albedo_texture = ExtResource("2_tex")',
		"shader_parameter/albedo_tint = Color(1, 1, 1, 1)",
		"shader_parameter/meters_per_tile = %s" % repr(float(mpt)),
		"",
	])


PAINTERS = {
	"T_MapTerrain": paint_terrain,
	"T_MapAsphalt": paint_asphalt,
	"T_MapSidewalk": paint_sidewalk,
	"T_MapCurb": paint_curb,
	"T_MapPath": paint_path,
	"T_MapGrass": paint_grass,
	"T_MapPlaza": paint_plaza,
	"T_MapRoof": paint_roof,
	"T_MapFacade": paint_facade,
	"T_MapTree": paint_tree,
	"T_MapFacadeFar": paint_facade_far,
}


def _write_text(path: Path, text: str) -> None:
	path.parent.mkdir(parents=True, exist_ok=True)
	if path.exists() and path.read_text(encoding="utf-8") == text:
		return
	path.write_text(text, encoding="utf-8")


def run(texture_dir: Path = TEXTURE_DIR, material_dir: Path = MATERIAL_DIR, import_files: bool = True) -> list[Path]:
	"""Paints every texture and writes the materials. Returns the files written."""
	assert set(MATERIAL_TEXTURES) == set(common.MATERIALS), "materials out of sync with common.MATERIALS"
	written = []
	for name, painter in PAINTERS.items():
		canvas = painter()
		size = canvas.w
		assert canvas.w == canvas.h and size <= 256 and size & (size - 1) == 0, name
		png = Path(texture_dir) / (name + ".png")
		canvas.save(png)
		written.append(png)
		if import_files:
			imp = png.with_name(png.name + ".import")
			_write_text(imp, import_file_text(name))
			written.append(imp)
	for material in sorted(MATERIAL_TEXTURES):
		tres = Path(material_dir) / (material + ".tres")
		_write_text(tres, material_text(material))
		written.append(tres)
	return written


def main() -> int:
	common.setup_logging()
	for path in run():
		common.log.info("wrote %s", path.relative_to(common.PROJECT_ROOT))
	return 0


if __name__ == "__main__":
	sys.exit(main())
