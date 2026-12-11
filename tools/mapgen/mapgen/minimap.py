"""In-game map image of a generated map (Pillow only, deterministic).

	minimap.png   top-down map of the processed REAL features (not the meshes), north up:
	              land inside the map area, parks/green, water, parking, plazas, roads at their
	              (fitted) width with a dark casing, paths, railways, buildings, the area outline and
	              street names (the kit's 5x7 pixel font, upper case, Turkish letters) along the
	              longest straight-ish run of each named street. Limited palette, no antialiasing,
	              so it stays crisp when the game magnifies it by whole screen pixels.
	minimap.json  how the image maps onto the Godot world (see `rect` in write_minimap):
	              {map_id, title, attribution, image, width, height, metres_per_pixel,
	               world_rect: {x_min, x_max, z_min, z_max}, north: "-z", ...}
	              pixel (col, row) covers Godot x in [x_min + col·m, x_min + (col+1)·m) and
	              z in [z_min + row·m, z_min + (row+1)·m) (m = metres_per_pixel): image right = +x
	              (east), image down = +z (south), image up = north = −z.

Written by export (inside the atomic output) through write_minimap(cfg, proc_data, out_dir), or on
its own:
	.venv/bin/python -m mapgen.minimap --config maps/buca_prototype.yaml [--out DIR]
(reads work/<map_id>/processed/features.json; DIR defaults to generated_maps/<map_id>/).
"""

from __future__ import annotations

import argparse
import math
import sys
import unicodedata
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

from . import common
from .common import StageError, log

IMAGE_NAME = "minimap.png"
JSON_NAME = "minimap.json"
FORMAT_VERSION = 1
ATTRIBUTION = "© OpenStreetMap contributors"

MAX_SIDE_PX = 2048
BEST_M_PER_PX = 0.5          # 2 px per metre when the map is small enough
M_PER_PX_STEP = 0.05         # bigger maps: the smallest multiple of this that fits MAX_SIDE_PX
MARGIN_M = 16.0              # dark border around the map area
DEFAULT_ROAD_WIDTH = 6.0
DEFAULT_PATH_WIDTH = 1.8

# Limited palette, warm like the game's menu theme (game/ui/menu_theme.tres).
OUTSIDE = (34, 29, 25)
LAND = (206, 190, 152)
OUTLINE = (201, 176, 135)
AREA_COLOURS = {
	"park": (132, 158, 92), "garden": (132, 158, 92), "playground": (132, 158, 92), "grass": (150, 170, 104),
	"pitch": (112, 146, 84), "forest": (100, 132, 76), "scrub": (150, 170, 104), "water": (104, 140, 160),
	"parking": (186, 176, 156), "plaza": (222, 210, 180), "construction": (184, 164, 128),
}
INSTITUTION = (196, 178, 144)   # named "other" areas: schools, hospitals, commercial
PEDESTRIAN = (222, 210, 180)
ROAD_CASING = (92, 74, 58)
ROAD_COLOURS = {
	"motorway": (232, 190, 108), "trunk": (232, 190, 108), "primary": (232, 190, 108),
	"secondary": (232, 190, 108), "tertiary": (240, 214, 150),
}
ROAD_DEFAULT = (238, 228, 204)
PATH = (150, 112, 80)
RAIL = (70, 60, 52)
BUILDING = (148, 108, 84)
BUILDING_EDGE = (104, 74, 58)
LABEL_TEXT = (40, 30, 24)
LABEL_HALO = (244, 236, 216)
AREA_LABEL_TEXT = (40, 58, 26)
ROAD_RANK = {"motorway": 0, "trunk": 1, "primary": 2, "secondary": 3, "tertiary": 4, "unclassified": 5,
	"residential": 6, "living_street": 7, "pedestrian": 8, "service": 9}
GREEN_LABEL_TYPES = ("park", "garden", "playground", "pitch", "forest", "grass")

# Labels
RUN_TURN_DEG = 15.0          # a straight-ish run ends where the street turns more than this
LABEL_PAD_PX = 6             # free street length beyond the text on each label
LABEL_GAP_PX = 3             # free space kept around every label
REPEAT_PX = 260              # the same street is labelled again only this far away
MAX_LABELS_PER_LINE = 3
ABBREVIATIONS = (("Sokağı", "Sk."), ("Sokak", "Sk."), ("Caddesi", "Cd."), ("Cadde", "Cd."),
	("Bulvarı", "Bulv."), ("Meydanı", "Mey."), ("Mahallesi", "Mah."))

# Glyphs the kit font (assets/source/scripts/olddays_kit.py) does not have.
EXTRA_GLYPHS = {
	"Q": [".###.", "#...#", "#...#", "#...#", "#.#.#", "#..#.", ".##.#"],
	"W": ["#...#", "#...#", "#...#", "#.#.#", "#.#.#", "##.##", "#...#"],
	"X": ["#...#", "#...#", ".#.#.", "..#..", ".#.#.", "#...#", "#...#"],
	"'": ["#", "#", ".", ".", ".", ".", "."],
	",": [".", ".", ".", ".", ".", "#", "#"],
	":": [".", ".", "#", ".", ".", "#", "."],
	"(": [".#", "#.", "#.", "#.", "#.", "#.", ".#"],
	")": ["#.", ".#", ".#", ".#", ".#", ".#", "#."],
	"&": [".##..", "#..#.", "#.#..", ".#...", "#.#.#", "#..#.", ".##.#"],
	"+": [".....", "..#..", "..#..", "#####", "..#..", "..#..", "....."],
}
SPACE_PX = 3


KIT_SCRIPT = common.PROJECT_ROOT / "assets" / "source" / "scripts" / "olddays_kit.py"


def _font():
	"""The kit's 5x7 pixel font (FONT, ACCENTED_ABOVE read from olddays_kit.py's source, like
	art/paint_textures.py does: the kit imports bpy) plus EXTRA_GLYPHS."""
	import ast
	glyphs, accented = None, ""
	for node in ast.parse(KIT_SCRIPT.read_text(encoding="utf-8")).body:
		if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
			if node.targets[0].id == "FONT":
				glyphs = ast.literal_eval(node.value)
			elif node.targets[0].id == "ACCENTED_ABOVE":
				accented = ast.literal_eval(node.value)
	if glyphs is None:
		raise StageError("minimap: no FONT in %s" % KIT_SCRIPT)
	font = dict(EXTRA_GLYPHS)
	font.update(glyphs)
	return font, set(accented)


_FONT_CACHE: list = []


def font():
	if not _FONT_CACHE:
		_FONT_CACHE.append(_font())
	return _FONT_CACHE[0]


# --------------------------------------------------------------------------- text


def turkish_upper(text: str) -> str:
	"""Upper case with the Turkish i: i -> İ, ı -> I (str.upper() would turn i into I)."""
	return text.replace("i", "İ").replace("ı", "I").upper()


def _glyph(ch: str):
	glyphs, _ = font()
	g = glyphs.get(ch)
	if g is None:
		base = unicodedata.normalize("NFD", ch)[:1]   # Â -> A, é -> E
		g = glyphs.get(base.upper()) if base else None
	return g


def text_mask(text: str) -> np.ndarray:
	"""Boolean pixel mask (rows, cols) of upper-cased text in the 5x7 font, 1 px letter spacing.
	Rows: 2 above the cap height (accents), 7 caps, 1 below (cedillas)."""
	_, accented = font()
	text = turkish_upper(text)
	cols = []
	for ch in text:
		g = _glyph(ch)
		if g is None:
			cols.append((None, SPACE_PX, 0))
			continue
		cols.append((g, len(g[0]), -2 if ch in accented else 0))
	width = sum(w for _, w, _ in cols) + max(len(cols) - 1, 0)
	mask = np.zeros((10, max(width, 1)), dtype=bool)
	x = 0
	for g, w, top in cols:
		if g is not None:
			for r, bits in enumerate(g):
				row = 2 + top + r
				if 0 <= row < mask.shape[0]:
					for c, bit in enumerate(bits):
						if bit == "#":
							mask[row, x + c] = True
		x += w + 1
	return mask


def _dilate(mask: np.ndarray) -> np.ndarray:
	p = np.pad(mask, 1)
	out = np.zeros_like(p)
	for dy in (-1, 0, 1):
		for dx in (-1, 0, 1):
			out |= np.roll(np.roll(p, dy, axis=0), dx, axis=1)
	return out


def rotated_mask(mask: np.ndarray, angle_deg: float) -> np.ndarray:
	"""The text mask turned counter-clockwise by angle_deg (supersampled, then thresholded, so
	the letters stay readable instead of losing pixels as nearest-neighbour rotation would)."""
	if abs(angle_deg) < 4.0:
		return mask
	s = 4
	big = np.kron(mask.astype(np.uint8) * 255, np.ones((s, s), dtype=np.uint8))
	big = np.pad(big, s * 2)
	img = Image.fromarray(big, "L").rotate(angle_deg, resample=Image.Resampling.BILINEAR, expand=True)
	w, h = img.size
	w2, h2 = math.ceil(w / s), math.ceil(h / s)
	canvas = Image.new("L", (w2 * s, h2 * s), 0)
	canvas.paste(img, (0, 0))
	small = np.asarray(canvas.resize((w2, h2), Image.Resampling.BOX))
	out = small >= 96
	ys, xs = np.nonzero(out)
	if not len(ys):
		return mask
	return out[ys.min():ys.max() + 1, xs.min():xs.max() + 1]


def abbreviate(name: str) -> str:
	for long, short in ABBREVIATIONS:
		if long in name:
			return name.replace(long, short)
	return name


# --------------------------------------------------------------------------- geometry


class Raster:
	"""Local metric (x east, y north) -> image pixels; pixel (c, r) covers
	x in [x0 + c·m, x0 + (c+1)·m), y in (y1 − (r+1)·m, y1 − r·m]."""

	def __init__(self, x0: float, y1: float, mpp: float, width: int, height: int):
		self.x0, self.y1, self.m, self.w, self.h = x0, y1, mpp, width, height

	@property
	def x1(self) -> float:
		return round(self.x0 + self.w * self.m, 6)

	@property
	def y0(self) -> float:
		return round(self.y1 - self.h * self.m, 6)

	def pts(self, coords) -> list[tuple[float, float]]:
		a = np.asarray(coords, dtype=np.float64)[:, :2]
		# PIL fills pixel (c, r) when its centre (c, r) is inside: shift by half a pixel.
		cx = (a[:, 0] - self.x0) / self.m - 0.5
		cy = (self.y1 - a[:, 1]) / self.m - 0.5
		return list(zip(np.round(cx, 3).tolist(), np.round(cy, 3).tolist()))

	def px(self, x: float, y: float) -> tuple[float, float]:
		return (x - self.x0) / self.m, (self.y1 - y) / self.m


def choose_raster(bounds, margin_m: float = MARGIN_M, max_side: int = MAX_SIDE_PX) -> Raster:
	bx0, by0, bx1, by1 = bounds
	span = max(bx1 - bx0, by1 - by0) + 2 * margin_m
	mpp = BEST_M_PER_PX
	if span / mpp > max_side:
		mpp = math.ceil(span / max_side / M_PER_PX_STEP - 1e-9) * M_PER_PX_STEP
	mpp = round(mpp, 4)
	x0 = round(math.floor((bx0 - margin_m) / mpp) * mpp, 4)
	y1 = round(math.ceil((by1 + margin_m) / mpp) * mpp, 4)
	w = int(math.ceil((bx1 + margin_m - x0) / mpp - 1e-9))
	h = int(math.ceil((y1 - (by0 - margin_m)) / mpp - 1e-9))
	return Raster(x0, y1, mpp, w, h)


def _polygons(geom):
	if geom is None or geom.is_empty:
		return
	if geom.geom_type == "Polygon":
		yield geom
	elif hasattr(geom, "geoms"):
		for g in geom.geoms:
			yield from _polygons(g)


def _lines(geom):
	if geom is None or geom.is_empty:
		return
	if geom.geom_type == "LineString":
		yield geom
	elif hasattr(geom, "geoms"):
		for g in geom.geoms:
			yield from _lines(g)


def _shape(f):
	from shapely.geometry import shape
	try:
		g = f.get("geometry")
		return shape(g) if g else None
	except Exception:  # noqa: BLE001
		return None


def _fill(img: Image.Image, draw: ImageDraw.ImageDraw, r: Raster, geom, fill, outline=None) -> None:
	for poly in _polygons(geom):
		ext = r.pts(poly.exterior.coords)
		if len(ext) < 3:
			continue
		if not poly.interiors:
			draw.polygon(ext, fill=fill, outline=outline)
			continue
		xs = [p[0] for p in ext]
		ys = [p[1] for p in ext]
		bx0, by0 = max(int(min(xs)) - 1, 0), max(int(min(ys)) - 1, 0)
		bx1, by1 = min(int(max(xs)) + 2, img.width), min(int(max(ys)) + 2, img.height)
		if bx1 <= bx0 or by1 <= by0:
			continue
		mask = Image.new("1", (bx1 - bx0, by1 - by0), 0)
		md = ImageDraw.Draw(mask)
		md.polygon([(x - bx0, y - by0) for x, y in ext], fill=1)
		for ring in poly.interiors:
			md.polygon([(x - bx0, y - by0) for x, y in r.pts(ring.coords)], fill=0)
		img.paste(Image.new("RGB", mask.size, fill), (bx0, by0), mask)
		if outline:
			draw.line(ext, fill=outline, width=1)
			for ring in poly.interiors:
				draw.line(r.pts(ring.coords), fill=outline, width=1)


def road_polygon(line, props: dict, default_width: float, extra: float = 0.0):
	"""The road surface (plus `extra` metres all round): width_left/width_right (fitted roads,
	mapgen-fit) when present, else the centred width."""
	from shapely.ops import unary_union
	wl, wr = props.get("width_left"), props.get("width_right")
	if isinstance(wl, (int, float)) and isinstance(wr, (int, float)) and wl >= 0 and wr >= 0 and wl + wr > 0:
		parts = [line.buffer(min(wl, wr) + extra, cap_style="round", join_style="round")]
		for ln in _lines(line):
			if wl + extra > 0:
				parts.append(ln.buffer(wl + extra, single_sided=True, join_style="round"))
			if wr + extra > 0:
				parts.append(ln.buffer(-(wr + extra), single_sided=True, join_style="round"))
		return unary_union(parts)
	w = props.get("width")
	w = float(w) if isinstance(w, (int, float)) and w > 0 else default_width
	return line.buffer(w / 2.0 + extra, cap_style="round", join_style="round")


# --------------------------------------------------------------------------- labels


def straight_runs(coords, turn_deg: float = RUN_TURN_DEG) -> list[tuple[float, list]]:
	"""Split a polyline into straight-ish runs: [(length_m, [points...])], longest first.
	A run ends where a segment's bearing differs from the run's first bearing by more than
	turn_deg (segments shorter than 2 m never end a run)."""
	pts = [tuple(map(float, p[:2])) for p in coords]
	runs = []
	i = 0
	n = len(pts)
	while i < n - 1:
		x0, y0 = pts[i]
		x1, y1 = pts[i + 1]
		b0 = math.atan2(y1 - y0, x1 - x0)
		run = [pts[i], pts[i + 1]]
		length = math.hypot(x1 - x0, y1 - y0)
		j = i + 1
		while j < n - 1:
			ax, ay = pts[j]
			bx, by = pts[j + 1]
			seg = math.hypot(bx - ax, by - ay)
			d = abs((math.atan2(by - ay, bx - ax) - b0 + math.pi) % (2 * math.pi) - math.pi)
			if seg >= 2.0 and math.degrees(d) > turn_deg:
				break
			run.append(pts[j + 1])
			length += seg
			j += 1
		runs.append((length, run))
		i = j
	runs.sort(key=lambda t: (-t[0], t[1][0]))
	return runs


def _point_along(run, dist):
	for (ax, ay), (bx, by) in zip(run, run[1:]):
		seg = math.hypot(bx - ax, by - ay)
		if dist <= seg and seg > 0:
			t = dist / seg
			return ax + (bx - ax) * t, ay + (by - ay) * t
		dist -= seg
	return run[-1]


class Labeller:
	def __init__(self, img: Image.Image, r: Raster):
		self.img = img
		self.r = r
		self.taken = np.zeros((img.height, img.width), dtype=bool)
		self.pixels = np.asarray(img).copy()
		self.placed: list[dict] = []

	def fits(self, mask: np.ndarray, top: int, left: int) -> bool:
		h, w = mask.shape
		g = LABEL_GAP_PX
		if top - g < 0 or left - g < 0 or top + h + g > self.img.height or left + w + g > self.img.width:
			return False
		return not self.taken[top - g:top + h + g, left - g:left + w + g].any()

	def put(self, text: str, mask: np.ndarray, x: float, y: float, angle: float, colour, kind: str) -> bool:
		"""Draw mask (+ 1 px halo) centred on local metric (x, y) if the place is free."""
		halo = _dilate(mask)
		h, w = halo.shape
		cx, cy = self.r.px(x, y)
		top, left = int(round(cy - h / 2.0)), int(round(cx - w / 2.0))
		if not self.fits(halo, top, left):
			return False
		region = self.pixels[top:top + h, left:left + w]
		region[halo] = LABEL_HALO
		inner = np.zeros_like(halo)
		inner[1:-1, 1:-1] = mask
		region[inner] = colour
		self.taken[top:top + h, left:left + w] |= halo
		self.placed.append({"text": text, "kind": kind, "x": round(x, 2), "y": round(y, 2),
			"angle_deg": round(angle, 1)})
		return True

	def image(self) -> Image.Image:
		return Image.fromarray(self.pixels, "RGB")


def _street_lines(features) -> list[tuple[str, int, float, list]]:
	"""(name, best class rank, total length, merged LineStrings) per street name."""
	from shapely.ops import linemerge, unary_union
	by_name: dict[str, list] = {}
	rank: dict[str, int] = {}
	for f in features:
		if f.get("kind") not in ("road", "path"):
			continue
		p = f.get("props") or {}
		name = (p.get("name") or "").strip()
		if not name or p.get("tunnel"):
			continue
		g = _shape(f)
		lines = list(_lines(g))
		if not lines:
			continue
		by_name.setdefault(name, []).extend(lines)
		rk = ROAD_RANK.get(p.get("highway"), 10) if f.get("kind") == "road" else 11
		rank[name] = min(rank.get(name, 99), rk)
	out = []
	for name in sorted(by_name):
		merged = linemerge(list(_lines(unary_union(by_name[name]))))
		lines = sorted(_lines(merged), key=lambda ln: (-ln.length, ln.coords[0]))
		out.append((name, rank[name], sum(ln.length for ln in lines), lines))
	out.sort(key=lambda t: (t[1], -t[2], t[0]))
	return out


def place_street_labels(lab: Labeller, features) -> None:
	m = lab.r.m
	for name, _rank, _total, lines in _street_lines(features):
		spots: list[tuple[float, float]] = []
		for line in lines:
			count = 0
			for length, run in straight_runs(list(line.coords)):
				if count >= MAX_LABELS_PER_LINE:
					break
				(ax, ay), (bx, by) = run[0], run[-1]
				angle = math.degrees(math.atan2(by - ay, bx - ax))   # CCW from east, image up = north
				if angle > 90.0:
					angle -= 180.0
				elif angle <= -90.0:
					angle += 180.0
				length_px = length / m
				for text in dict.fromkeys((name, abbreviate(name))):
					mask = text_mask(text)
					if mask.shape[1] + 2 * LABEL_PAD_PX > length_px:
						continue
					x, y = _point_along(run, length / 2.0)
					if any(math.hypot(x - sx, y - sy) / m < REPEAT_PX for sx, sy in spots):
						break
					if lab.put(text, rotated_mask(mask, angle), x, y, angle, LABEL_TEXT, "street"):
						spots.append((x, y))
						count += 1
						break
				if length_px < 40:
					break


def place_area_labels(lab: Labeller, features) -> None:
	"""Names of parks and named landmarks (schools, hospitals...), horizontal, inside their area."""
	from shapely.geometry import box
	cands = []
	for f in features:
		if f.get("kind") not in ("area", "water"):
			continue
		p = f.get("props") or {}
		name = (p.get("name") or "").strip()
		if not name:
			continue
		g = _shape(f)
		if g is None or g.is_empty:
			continue
		cands.append((-g.area, f.get("id", ""), name, g, p.get("area_type")))
	cands.sort(key=lambda t: (t[0], str(t[1])))
	m = lab.r.m
	for _neg, _fid, name, g, at in cands:
		pt = g.representative_point()
		for text in dict.fromkeys((name, abbreviate(name))):
			mask = text_mask(text)
			hw, hh = mask.shape[1] * m / 2.0, mask.shape[0] * m / 2.0
			if g.intersection(box(pt.x - hw, pt.y - hh, pt.x + hw, pt.y + hh)).area < 0.6 * (4 * hw * hh):
				continue
			colour = AREA_LABEL_TEXT if at in GREEN_LABEL_TYPES else LABEL_TEXT
			if lab.put(text, mask, pt.x, pt.y, 0.0, colour, "area"):
				break


# --------------------------------------------------------------------------- render


def _area(doc: dict, key: str = "area"):
	from shapely.geometry import shape
	try:
		area = shape(doc[key]) if doc.get(key) else None
	except Exception:  # noqa: BLE001
		return None
	return None if area is None or area.is_empty else area


def drawable_bounds(doc: dict):
	"""(x0, y0, x1, y1) of what the map shows: the area, else every feature; None if nothing."""
	from shapely.ops import unary_union
	area = _area(doc)
	if area is not None:
		return area.bounds
	geoms = [g for g in (_shape(f) for f in doc.get("features") or []) if g is not None and not g.is_empty]
	return unary_union(geoms).bounds if geoms else None


def render(doc: dict, *, road_widths: dict | None = None, max_side: int = MAX_SIDE_PX):
	"""(PIL image, Raster, labels) of a processed features document (local metric)."""
	features = sorted(doc.get("features") or [], key=lambda f: str(f.get("id")))
	area = _area(doc)
	bounds = drawable_bounds(doc)
	if bounds is None:
		raise StageError("minimap: no area and no feature geometry")
	r = choose_raster(bounds, max_side=max_side)
	img = Image.new("RGB", (r.w, r.h), OUTSIDE if area is not None else LAND)
	draw = ImageDraw.Draw(img)
	if area is not None:
		_fill(img, draw, r, area, LAND)
	widths = dict(road_widths or {})

	# areas: big first, so small ones (playgrounds in parks) stay on top
	areas = []
	for f in features:
		if f.get("kind") not in ("area", "water"):
			continue
		p = f.get("props") or {}
		at = p.get("area_type") or ("water" if f.get("kind") == "water" else "other")
		if at in AREA_COLOURS:
			col = AREA_COLOURS[at]
		elif at == "other" and p.get("name") and not str(p.get("tag", "")).startswith("landuse=residential"):
			col = INSTITUTION
		else:
			continue
		g = _shape(f)
		if g is not None:
			areas.append((-g.area, str(f.get("id")), g, col))
	for _a, _id, g, col in sorted(areas, key=lambda t: (t[0], t[1])):
		_fill(img, draw, r, g, col)

	# pedestrian areas (path polygons)
	for f in features:
		if f.get("kind") == "path" and (f.get("geometry") or {}).get("type", "").endswith("Polygon"):
			_fill(img, draw, r, _shape(f), PEDESTRIAN)

	# roads: every casing, then every surface (junctions merge), minor first
	roads = []
	for f in features:
		if f.get("kind") != "road":
			continue
		p = f.get("props") or {}
		if p.get("tunnel"):
			continue
		g = _shape(f)
		if g is None or g.is_empty:
			continue
		if g.geom_type.endswith("Polygon"):
			roads.append((p, g, None))
			continue
		default = float(widths.get(p.get("highway"), DEFAULT_ROAD_WIDTH))
		roads.append((p, g, default))
	roads.sort(key=lambda t: (int(t[0].get("layer") or 0), -ROAD_RANK.get(t[0].get("highway"), 10)))
	surfaces = []
	for p, g, default in roads:
		if default is None:
			surf, casing = g, g.buffer(r.m)
		else:
			surf = road_polygon(g, p, default)
			casing = road_polygon(g, p, default, extra=r.m)
		if area is not None:
			# Like the generated ground: no road surface beyond the map area (round caps would poke out).
			surf, casing = surf.intersection(area), casing.intersection(area)
		surfaces.append((p, surf, casing))
	for _p, _s, casing in surfaces:
		_fill(img, draw, r, casing, ROAD_CASING)
	for p, surf, _c in surfaces:
		_fill(img, draw, r, surf, ROAD_COLOURS.get(p.get("highway"), ROAD_DEFAULT))

	# paths (lines): at their width, at least one pixel
	for f in features:
		if f.get("kind") != "path":
			continue
		g = _shape(f)
		if g is None or g.geom_type.endswith("Polygon"):
			continue
		p = f.get("props") or {}
		w = p.get("width")
		w = float(w) if isinstance(w, (int, float)) and w > 0 else DEFAULT_PATH_WIDTH
		if w / r.m >= 2.0:
			_fill(img, draw, r, g.buffer(w / 2.0, cap_style="round", join_style="round"), PATH)
		else:
			for ln in _lines(g):
				draw.line(r.pts(ln.coords), fill=PATH, width=1)

	for f in features:
		if f.get("kind") == "railway" and not (f.get("props") or {}).get("tunnel"):
			for ln in _lines(_shape(f)):
				draw.line(r.pts(ln.coords), fill=RAIL, width=2)

	for f in features:
		if f.get("kind") == "building":
			_fill(img, draw, r, _shape(f), BUILDING, outline=BUILDING_EDGE)

	# The outline is the configured area (`core_area`); the built extent around it (content
	# margin) is land without an outline.
	core = _area(doc, "core_area") or area
	if core is not None:
		for poly in _polygons(core):
			draw.line(r.pts(poly.exterior.coords), fill=OUTLINE, width=2)

	lab = Labeller(img, r)
	place_street_labels(lab, features)
	place_area_labels(lab, features)
	return lab.image(), r, lab.placed


def rect(r: Raster) -> dict:
	"""The Godot-world rectangle the image covers (Godot x = east, z = south = −north)."""
	return {"x_min": r.x0, "x_max": r.x1, "z_min": round(-r.y1, 6), "z_max": round(-r.y0, 6)}


def attribution_for(doc: dict) -> str:
	"""OSM, plus every other footprint source the features use (e.g. Microsoft building fill)."""
	extra = sorted({str((f.get("provenance") or {}).get("source")) for f in doc.get("features") or []}
		- {"openstreetmap", "None"})
	names = {"microsoft_ml_footprints": "Microsoft (building footprints, ODbL)"}
	return "; ".join([ATTRIBUTION] + [names.get(x, x) for x in extra])


def minimap_info(r: Raster, *, map_id: str, title: str, labels: list[dict], attribution: str = ATTRIBUTION) -> dict:
	return {
		"format": FORMAT_VERSION,
		"map_id": map_id,
		"title": title,
		"attribution": attribution,
		"image": IMAGE_NAME,
		"width": r.w,
		"height": r.h,
		"metres_per_pixel": r.m,
		"pixels_per_metre": round(1.0 / r.m, 6),
		"world_rect": rect(r),
		"local_rect": {"x_min": r.x0, "x_max": r.x1, "y_min": r.y0, "y_max": r.y1},
		"north": "-z",
		"axes": "image right = +x (east), image down = +z (south); pixel (c, r) covers "
			"x in [x_min + c*m, x_min + (c+1)*m), z in [z_min + r*m, z_min + (r+1)*m)",
		"labels": [{"text": lb["text"], "kind": lb["kind"], "x": lb["x"], "z": round(-lb["y"], 2),
			"angle_deg": lb["angle_deg"]} for lb in labels],
		"generator": {"name": common.GENERATOR_NAME, "version": common.GENERATOR_VERSION},
	}


def write(doc: dict, out_dir: Path, *, map_id: str, title: str, road_widths: dict | None = None) -> dict[str, Path]:
	out_dir = Path(out_dir)
	out_dir.mkdir(parents=True, exist_ok=True)
	img, r, labels = render(doc, road_widths=road_widths)
	png = out_dir / IMAGE_NAME
	tmp = png.with_name(png.name + ".tmp")
	img.save(tmp, format="PNG", optimize=False, compress_level=9)
	tmp.replace(png)
	info = minimap_info(r, map_id=map_id, title=title, labels=labels, attribution=attribution_for(doc))
	common.write_json(out_dir / JSON_NAME, info)
	log.info("minimap: %dx%d px, %.2f m/px, %d labels -> %s", r.w, r.h, r.m, len(labels), out_dir)
	return {"png": png, "json": out_dir / JSON_NAME}


def _road_widths(cfg) -> dict:
	return dict(getattr(getattr(cfg, "roads", None), "widths_m", {}) or {})


def write_minimap(cfg, proc_data: dict, out_dir: Path) -> dict[str, Path]:
	"""Export hook: minimap.png + minimap.json into out_dir (the atomic output folder).
	Writes nothing (and says so) when there is no processed data to draw."""
	proc_data = proc_data or {}
	map_id = getattr(cfg, "map_id", None) or proc_data.get("map_id") or ""
	if drawable_bounds(proc_data) is None:
		log.warning("minimap: no map area and no feature geometry: no in-game map for %s", map_id)
		return {}
	title = getattr(cfg, "title", "") or map_id
	return write(proc_data, out_dir, map_id=map_id, title=title, road_widths=_road_widths(cfg))


def main(argv: list[str] | None = None) -> int:
	parser = argparse.ArgumentParser(description="Render the in-game map (minimap.png + minimap.json).")
	parser.add_argument("--config", required=True, help="map config YAML (tools/mapgen/maps/*.yaml)")
	parser.add_argument("--processed", help="features.json (default work/<map_id>/processed/features.json)")
	parser.add_argument("--out", help="output folder (default generated_maps/<map_id>/)")
	args = parser.parse_args(argv)
	common.setup_logging(False)
	from . import config as config_mod
	try:
		cfg = config_mod.load_config(Path(args.config))
		src = Path(args.processed) if args.processed else common.map_work_dir(cfg.map_id) / "processed" / "features.json"
		if not src.is_file():
			raise StageError("no %s: run `process` first" % src)
		out = Path(args.out) if args.out else common.map_output_dir(cfg.map_id)
		files = write_minimap(cfg, common.read_json(src), out)
		if not files:
			return 1
		for p in files.values():
			print(p)
	except StageError as e:
		log.error("%s", e)
		return 2
	return 0


if __name__ == "__main__":
	sys.exit(main())
