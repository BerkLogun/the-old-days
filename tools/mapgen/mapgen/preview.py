"""Top-down previews (Pillow only, deterministic):

	preview_source.png     processed source features: buildings by height source, roads by
	                       class, green/areas, trees, area outline, chunk grid, origin,
	                       50 m scale bar, north arrow, legend, OSM attribution
	preview_generated.png  orthographic top-down render of the generated render meshes from
	                       the chunk npz: flat colour per material, lit by the face normal and
	                       tinted by height (terrain elevation, building height above ground)
	preview_compare.png    both side by side (same extent and scale, so they line up)

Both previews share one view (area bbox + margin, north up, same metres per pixel).
"""

from __future__ import annotations

import math
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFont

MAX_MAP_PX = 1400
MAX_PX_PER_M = 4.0
LEGEND_W = 230
PAD = 16
BG = (238, 234, 222)
ATTRIBUTION = "© OpenStreetMap contributors"

HEIGHT_COLOURS = {
	"real": (196, 64, 52),        # osm:height
	"levels": (232, 152, 52),     # osm:building:levels
	"estimated": (150, 150, 168),  # type/global default
}
ROAD_COLOURS = {
	"motorway": (214, 86, 86), "trunk": (226, 120, 90), "primary": (240, 160, 80), "secondary": (244, 196, 92),
	"tertiary": (246, 226, 132), "residential": (255, 255, 255), "unclassified": (250, 250, 244),
	"living_street": (236, 236, 236), "service": (222, 222, 222), "other": (205, 205, 205),
}
PATH_COLOUR = (190, 110, 84)
PEDESTRIAN_COLOUR = (236, 214, 196)
AREA_COLOURS = {
	"park": (176, 218, 150), "grass": (196, 228, 164), "garden": (186, 222, 160), "playground": (210, 236, 190),
	"pitch": (150, 206, 150), "forest": (126, 180, 112), "scrub": (168, 196, 128), "water": (156, 194, 232),
	"parking": (214, 214, 214), "plaza": (226, 220, 206), "construction": (214, 200, 170), "other": (224, 218, 200),
}
TREE_COLOUR = (52, 120, 52)
MATERIAL_COLOURS = {
	"M_MapTerrain": (176, 158, 116),
	"M_MapAsphalt": (88, 88, 94),
	"M_MapSidewalk": (178, 172, 160),
	"M_MapCurb": (150, 146, 140),
	"M_MapPath": (176, 140, 100),
	"M_MapGrass": (104, 150, 72),
	"M_MapPlaza": (196, 186, 166),
	"M_MapRoof": (176, 96, 76),
	"M_MapFacade": (214, 200, 176),
	"M_MapTree": (58, 106, 52),
}
DRAW_ORDER = ("Terrain", "Green", "Paths", "Roads", "Sidewalks", "Urban", "Buildings", "Trees")
LIGHT = np.array([-0.45, 0.55, 0.70])
LIGHT = LIGHT / np.linalg.norm(LIGHT)


def _font(size: int = 13):
	try:
		return ImageFont.load_default(size=size)
	except TypeError:  # Pillow without FreeType sizes
		return ImageFont.load_default()


class View:
	"""Local metric (x east, y north) -> pixel mapping shared by both previews."""

	def __init__(self, x0: float, y0: float, x1: float, y1: float):
		span = max(x1 - x0, y1 - y0, 1.0)
		self.s = min(MAX_PX_PER_M, MAX_MAP_PX / span)
		self.x0, self.y0, self.x1, self.y1 = x0, y0, x1, y1
		self.w = int(math.ceil((x1 - x0) * self.s)) + 2 * PAD
		self.h = int(math.ceil((y1 - y0) * self.s)) + 2 * PAD

	def px(self, x, y):
		return (PAD + (np.asarray(x) - self.x0) * self.s, PAD + (self.y1 - np.asarray(y)) * self.s)

	def pts(self, coords) -> list[tuple[float, float]]:
		a = np.asarray(coords, dtype=np.float64)[:, :2]
		cx, cy = self.px(a[:, 0], a[:, 1])
		return list(zip(np.round(cx, 2).tolist(), np.round(cy, 2).tolist()))

	@property
	def size(self) -> tuple[int, int]:
		return self.w + LEGEND_W, self.h


def make_view(d) -> View:
	margin = 40.0
	cfg = getattr(d, "cfg", None)
	if cfg is not None:
		margin = float(getattr(getattr(cfg, "area", None), "margin_m", margin) or margin)
	if d.area is not None:
		x0, y0, x1, y1 = d.area.bounds
	elif d.chunks:
		S = d.chunk_size
		x0 = min(c.i for c in d.chunks) * S
		y0 = min(c.j for c in d.chunks) * S
		x1 = (max(c.i for c in d.chunks) + 1) * S
		y1 = (max(c.j for c in d.chunks) + 1) * S
		margin = 0.0
	else:
		x0, y0, x1, y1 = -50.0, -50.0, 50.0, 50.0
	return View(x0 - margin, y0 - margin, x1 + margin, y1 + margin)


# --------------------------------------------------------------------------- drawing helpers


def _fill_polygon(img: Image.Image, draw: ImageDraw.ImageDraw, view: View, poly, fill, outline=None, width=1):
	"""Polygon with holes: holes are cut with a mask, so what is underneath stays visible."""
	ext = view.pts(poly.exterior.coords)
	if len(ext) < 3:
		return
	if not poly.interiors:
		draw.polygon(ext, fill=fill, outline=outline, width=width if outline else 0)
		return
	xs = [p[0] for p in ext]
	ys = [p[1] for p in ext]
	bx0, by0 = max(int(min(xs)) - 1, 0), max(int(min(ys)) - 1, 0)
	bx1, by1 = min(int(max(xs)) + 2, img.width), min(int(max(ys)) + 2, img.height)
	if bx1 <= bx0 or by1 <= by0:
		return
	mask = Image.new("L", (bx1 - bx0, by1 - by0), 0)
	md = ImageDraw.Draw(mask)
	md.polygon([(x - bx0, y - by0) for x, y in ext], fill=255)
	for ring in poly.interiors:
		md.polygon([(x - bx0, y - by0) for x, y in view.pts(ring.coords)], fill=0)
	img.paste(Image.new("RGB", mask.size, fill), (bx0, by0), mask)
	if outline:
		draw.line(ext, fill=outline, width=width)
		for ring in poly.interiors:
			draw.line(view.pts(ring.coords), fill=outline, width=width)


def _polygons(geom):
	if geom is None or geom.is_empty:
		return
	if geom.geom_type == "Polygon":
		yield geom
	elif hasattr(geom, "geoms"):
		for g in geom.geoms:
			yield from _polygons(g)


def _draw_frame(img: Image.Image, view: View, d, title: str, legend: list[tuple[str, tuple, str]], extra_lines=()):
	"""Area outline, chunk grid, origin, scale bar, north arrow, legend panel, attribution."""
	draw = ImageDraw.Draw(img)
	font = _font(13)
	small = _font(11)
	S = d.chunk_size
	# chunk grid
	gi0 = math.floor(view.x0 / S)
	gi1 = math.ceil(view.x1 / S)
	gj0 = math.floor(view.y0 / S)
	gj1 = math.ceil(view.y1 / S)
	top, bottom = view.px(0, view.y1)[1], view.px(0, view.y0)[1]
	left, right = view.px(view.x0, 0)[0], view.px(view.x1, 0)[0]
	for i in range(gi0, gi1 + 1):
		x = float(view.px(i * S, 0)[0])
		if left <= x <= right:
			draw.line([(x, top), (x, bottom)], fill=(90, 90, 160), width=1)
	for j in range(gj0, gj1 + 1):
		y = float(view.px(0, j * S)[1])
		if top <= y <= bottom:
			draw.line([(left, y), (right, y)], fill=(90, 90, 160), width=1)
	for i in range(gi0, gi1):
		for j in range(gj0, gj1):
			x, y = view.px(i * S, (j + 1) * S)
			x, y = max(float(x), left) + 3, max(float(y), top) + 2
			draw.text((x, y), f"{i},{j}", fill=(70, 70, 150), font=small)
	# area outline: the built extent (magenta) and, inside it, the configured area (core, dark)
	for poly in _polygons(d.area):
		draw.line(view.pts(poly.exterior.coords), fill=(200, 0, 160), width=2)
	core = getattr(d, "core_area", None)
	if core is not None and d.area is not None and not core.equals(d.area):
		for poly in _polygons(core):
			draw.line(view.pts(poly.exterior.coords), fill=(40, 0, 60), width=1)
	# origin
	ox, oy = (float(v) for v in view.px(0.0, 0.0))
	draw.line([(ox - 8, oy), (ox + 8, oy)], fill=(0, 0, 0), width=2)
	draw.line([(ox, oy - 8), (ox, oy + 8)], fill=(0, 0, 0), width=2)
	draw.ellipse([ox - 3, oy - 3, ox + 3, oy + 3], outline=(255, 255, 255))
	draw.text((ox + 6, oy + 4), "origin", fill=(0, 0, 0), font=small)
	# scale bar 50 m
	bar = 50.0 * view.s
	bx, by = PAD + 10, view.h - PAD - 22
	draw.rectangle([bx - 4, by - 16, bx + bar + 30, by + 10], fill=(255, 255, 255))
	draw.rectangle([bx, by, bx + bar / 2, by + 5], fill=(0, 0, 0))
	draw.rectangle([bx + bar / 2, by, bx + bar, by + 5], fill=(255, 255, 255), outline=(0, 0, 0))
	draw.text((bx, by - 15), "0", fill=(0, 0, 0), font=small)
	draw.text((bx + bar - 6, by - 15), "50 m", fill=(0, 0, 0), font=small)
	# north arrow
	nx, ny = view.w - PAD - 26, PAD + 14
	draw.polygon([(nx, ny), (nx - 9, ny + 26), (nx, ny + 19), (nx + 9, ny + 26)], fill=(0, 0, 0))
	draw.text((nx - 4, ny + 28), "N", fill=(0, 0, 0), font=font)
	# legend panel
	lx = view.w
	draw.rectangle([lx, 0, lx + LEGEND_W, view.h], fill=(250, 249, 245))
	draw.line([(lx, 0), (lx, view.h)], fill=(160, 160, 160))
	y = PAD
	draw.text((lx + 12, y), title, fill=(0, 0, 0), font=_font(15))
	y += 22
	draw.text((lx + 12, y), f"{d.map_id}", fill=(60, 60, 60), font=small)
	y += 16
	draw.text((lx + 12, y), f"{1 / view.s:.2f} m/px, chunk {S:g} m", fill=(60, 60, 60), font=small)
	y += 22
	for label, colour, kind in legend:
		if kind == "header":
			y += 4
			draw.text((lx + 12, y), label, fill=(0, 0, 0), font=font)
			y += 18
			continue
		if y > view.h - 60:
			break
		if kind == "line":
			draw.line([(lx + 14, y + 6), (lx + 36, y + 6)], fill=colour, width=4)
		elif kind == "dot":
			draw.ellipse([lx + 20, y + 2, lx + 29, y + 11], fill=colour)
		elif kind == "outline":
			draw.rectangle([lx + 14, y + 1, lx + 36, y + 11], outline=colour, width=2)
		else:
			draw.rectangle([lx + 14, y + 1, lx + 36, y + 11], fill=colour, outline=(80, 80, 80))
		draw.text((lx + 44, y - 1), label, fill=(20, 20, 20), font=small)
		y += 16
	y = max(y + 8, view.h - 20 - 14 * len(extra_lines) - 20)
	for line in extra_lines:
		draw.text((lx + 12, y), line, fill=(60, 60, 60), font=small)
		y += 14
	extra = sorted({str((f.get("provenance") or {}).get("source")) for f in d.features} - {"openstreetmap", "None"})
	draw.text((lx + 12, view.h - 22), ATTRIBUTION, fill=(0, 0, 0), font=small)
	if "microsoft_ml_footprints" in extra:
		draw.text((lx + 12, view.h - 36), "Building fill © Microsoft (ODbL)", fill=(0, 0, 0), font=small)


# --------------------------------------------------------------------------- source preview


def render_source(d, view: View | None = None) -> Image.Image:
	from shapely.geometry import shape
	from .report import height_class
	view = view or make_view(d)
	img = Image.new("RGB", view.size, BG)
	draw = ImageDraw.Draw(img)
	feats = sorted(d.features, key=lambda f: str(f.get("id")))
	roads_w = {}
	cfg = getattr(d, "cfg", None)
	if cfg is not None:
		roads_w = dict(getattr(getattr(cfg, "roads", None), "widths_m", {}) or {})
	counts = {"real": 0, "levels": 0, "estimated": 0}
	# areas first
	for f in feats:
		if f.get("kind") not in ("area", "water"):
			continue
		at = (f.get("props") or {}).get("area_type") or ("water" if f.get("kind") == "water" else "other")
		col = AREA_COLOURS.get(at, AREA_COLOURS["other"])
		for poly in _polygons(_shape(f)):
			_fill_polygon(img, draw, view, poly, col, outline=tuple(max(c - 40, 0) for c in col))
	# roads (true width), paths
	for kind in ("road", "path"):
		for f in feats:
			if f.get("kind") != kind:
				continue
			p = f.get("props") or {}
			g = _shape(f)
			if g is None:
				continue
			w = float(p.get("width") or roads_w.get(p.get("highway"), 4.0 if kind == "road" else 1.5))
			if g.geom_type in ("Polygon", "MultiPolygon"):
				poly_geom = g
			else:
				poly_geom = g.buffer(w / 2, cap_style="flat", join_style="round")
			col = ROAD_COLOURS.get(p.get("highway"), ROAD_COLOURS["other"]) if kind == "road" else PATH_COLOUR
			outline = (120, 120, 120) if kind == "road" else None
			if kind == "path" and g.geom_type in ("Polygon", "MultiPolygon"):
				col, outline = PEDESTRIAN_COLOUR, PATH_COLOUR      # pedestrian areas / squares
			for poly in _polygons(poly_geom):
				_fill_polygon(img, draw, view, poly, col, outline=outline)
	for f in feats:
		if f.get("kind") == "railway":
			g = _shape(f)
			for ln in _lines(g):
				draw.line(view.pts(ln.coords), fill=(80, 80, 80), width=2)
	# buildings
	for f in feats:
		if f.get("kind") != "building":
			continue
		hc = height_class((f.get("props") or {}).get("height_source"))
		counts[hc] += 1
		for poly in _polygons(_shape(f)):
			_fill_polygon(img, draw, view, poly, HEIGHT_COLOURS[hc], outline=(60, 40, 40))
	# trees
	r = max(1.5, 1.2 * view.s)
	ntrees = 0
	for f in feats:
		if f.get("kind") != "tree":
			continue
		g = _shape(f)
		if g is None or g.geom_type != "Point":
			continue
		x, y = (float(v) for v in view.px(g.x, g.y))
		draw.ellipse([x - r, y - r, x + r, y + r], fill=TREE_COLOUR)
		ntrees += 1
	legend = [("Buildings (height)", None, "header"),
		(f"osm height ({counts['real']})", HEIGHT_COLOURS["real"], "box"),
		(f"from levels ({counts['levels']})", HEIGHT_COLOURS["levels"], "box"),
		(f"estimated ({counts['estimated']})", HEIGHT_COLOURS["estimated"], "box"),
		("Roads (true width)", None, "header")]
	present = sorted({(f.get("props") or {}).get("highway") for f in feats if f.get("kind") == "road"} - {None})
	for hw in present:
		legend.append((hw, ROAD_COLOURS.get(hw, ROAD_COLOURS["other"]), "box"))
	if any(f.get("kind") == "path" for f in feats):
		legend.append(("paths / footways", PATH_COLOUR, "box"))
	if any(f.get("kind") == "path" and (f.get("geometry") or {}).get("type", "").endswith("Polygon") for f in feats):
		legend.append(("pedestrian areas", PEDESTRIAN_COLOUR, "box"))
	areas = sorted({(f.get("props") or {}).get("area_type") or "other" for f in feats if f.get("kind") == "area"})
	if areas:
		legend.append(("Areas", None, "header"))
		for at in areas:
			legend.append((at, AREA_COLOURS.get(at, AREA_COLOURS["other"]), "box"))
	legend += [("Other", None, "header"), (f"tree, OSM ({ntrees})", TREE_COLOUR, "dot"),
		("built extent", (200, 0, 160), "line"), ("configured area", (40, 0, 60), "line"), ("chunk grid", (90, 90, 160), "line")]
	_draw_frame(img, view, d, "Source (processed OSM)", legend,
		extra_lines=("sidewalks are generated, not shown",))
	return img


def _shape(f):
	from shapely.geometry import shape
	try:
		g = f.get("geometry")
		return shape(g) if g else None
	except Exception:  # noqa: BLE001
		return None


def _lines(g):
	if g is None or g.is_empty:
		return
	if g.geom_type == "LineString":
		yield g
	elif hasattr(g, "geoms"):
		for x in g.geoms:
			yield from _lines(x)


# --------------------------------------------------------------------------- generated preview


def _gather(d, name: str):
	"""Triangles (T,3,3) local metric and their material names for one object kind over all
	chunks (every render cell "<name>_<a>_<b>" of it; manifest entry "kind")."""
	tris, mats = [], []
	for ch in d.chunks:
		for o in ch.objects.values():
			if (o.entry.get("kind") or o.name) == name:
				tris_o, mats_o = _object_tris(o)
				if tris_o is not None:
					tris.append(tris_o)
					mats.append(mats_o)
	if not tris:
		return None, None
	return np.concatenate(tris), np.concatenate(mats)


def _object_tris(o):
	"""(triangles (T,3,3) local metric, material names) of one render object, or (None, None)."""
	if not o.ok or not len(o.f) or o.collision or not np.all(np.isfinite(o.v)):
		return None, None
	f = o.valid_faces()
	if not len(f):
		return None, None
	names = o.materials or ["M_MapTerrain"]
	if o.m is not None and o.m.shape == (len(o.f),):
		keep = np.all((np.asarray(o.f) >= 0) & (np.asarray(o.f) < len(o.v)), axis=1)
		idx = np.clip(np.asarray(o.m, dtype=np.int64)[keep], 0, len(names) - 1)
	else:
		idx = np.zeros(len(f), dtype=np.int64)
	return o.local_v[f], np.asarray(names, dtype=object)[idx]


def render_generated(d, view: View | None = None) -> Image.Image:
	view = view or make_view(d)
	img = Image.new("RGB", view.size, (30, 30, 34))
	draw = ImageDraw.Draw(img)
	surf = d.terrain_surface() if hasattr(d, "terrain_surface") else None
	tz = None
	if surf is not None and len(surf.t):
		tz = (float(surf.t[:, :, 2].min()), float(surf.t[:, :, 2].max()))
	used: dict[str, int] = {}
	ntri = 0
	for name in DRAW_ORDER:
		t, m = _gather(d, name)
		if t is None:
			continue
		n = np.cross(t[:, 1] - t[:, 0], t[:, 2] - t[:, 0])
		nl = np.linalg.norm(n, axis=1)
		up = (nl > 1e-12) & (n[:, 2] > 0.02 * nl)
		t, m, n, nl = t[up], m[up], n[up], nl[up]
		if not len(t):
			continue
		nrm = n / nl[:, None]
		lam = np.clip(nrm @ LIGHT, 0.0, 1.0)
		shade = 0.45 + 0.55 * lam
		zc = t[:, :, 2].mean(axis=1)
		if name == "Terrain" and tz is not None and tz[1] > tz[0]:
			shade = shade * (0.8 + 0.4 * (zc - tz[0]) / (tz[1] - tz[0]))
		if name in ("Buildings", "Trees") and surf is not None:
			c = t[:, :, :2].mean(axis=1)
			g = surf.height_at(c[:, 0], c[:, 1])
			hag = np.where(np.isfinite(g), zc - g, 0.0)
			# taller = lighter: 0 m -> 0.7, 30 m+ -> 1.25
			shade = shade * (0.7 + 0.55 * np.clip(hag / 30.0, 0.0, 1.0))
		order = np.lexsort((np.arange(len(t)), t[:, :, 2].max(axis=1)))
		base = np.array([MATERIAL_COLOURS.get(x, (255, 0, 255)) for x in m], dtype=np.float64)
		col = np.clip(base * shade[:, None], 0, 255).astype(np.uint8)
		px, py = view.px(t[:, :, 0], t[:, :, 1])
		px = np.round(px, 2)
		py = np.round(py, 2)
		for k in order.tolist():
			c = tuple(col[k].tolist())
			draw.polygon([(px[k, 0], py[k, 0]), (px[k, 1], py[k, 1]), (px[k, 2], py[k, 2])], fill=c, outline=c)
		for x in m.tolist():
			used[x] = used.get(x, 0) + 1
		ntri += len(t)
	legend = [("Materials (top-down)", None, "header")]
	for mname in sorted(used):
		legend.append((mname.replace("M_Map", ""), MATERIAL_COLOURS.get(mname, (255, 0, 255)), "box"))
	legend += [("Shading", None, "header"),
		("lit from north-west", (200, 200, 200), "box"),
		("terrain: brighter = higher", (200, 180, 130), "box"),
		("roofs: brighter = taller", (230, 150, 120), "box"),
		("Other", None, "header"), ("built extent", (200, 0, 160), "line"), ("configured area", (40, 0, 60), "line"), ("chunk grid", (90, 90, 160), "line")]
	_draw_frame(img, view, d, "Generated meshes", legend, extra_lines=(f"{ntri} visible triangles",
		f"{len(d.chunks)} chunks"))
	return img


def compose(left: Image.Image, right: Image.Image) -> Image.Image:
	gap = 12
	head = 26
	w = left.width + right.width + gap
	h = max(left.height, right.height) + head
	out = Image.new("RGB", (w, h), (255, 255, 255))
	out.paste(left, (0, head))
	out.paste(right, (left.width + gap, head))
	d = ImageDraw.Draw(out)
	f = _font(15)
	d.text((PAD, 5), "Source data", fill=(0, 0, 0), font=f)
	d.text((left.width + gap + PAD, 5), "Generated output", fill=(0, 0, 0), font=f)
	return out


def write_previews(d, out_dir: Path) -> dict[str, Path]:
	out_dir = Path(out_dir)
	out_dir.mkdir(parents=True, exist_ok=True)
	view = make_view(d)
	files: dict[str, Path] = {}
	src = render_source(d, view) if d.features_doc is not None else None
	gen = render_generated(d, view) if d.chunks else None
	if src is not None:
		files["source"] = _save(src, out_dir / "preview_source.png")
	if gen is not None:
		files["generated"] = _save(gen, out_dir / "preview_generated.png")
	if src is not None and gen is not None:
		files["compare"] = _save(compose(src, gen), out_dir / "preview_compare.png")
	return files


def _save(img: Image.Image, path: Path) -> Path:
	tmp = path.with_name(path.name + ".tmp")
	img.save(tmp, format="PNG", optimize=False, compress_level=6)
	tmp.replace(path)
	return path
