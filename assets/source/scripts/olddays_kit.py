"""Shared helpers for The Old Days asset generators. Runs inside Blender.

A generator script (e.g. assets/source/blender/props/Prop_Cigarette_01.py) builds one
asset from code so it can be rebuilt and tweaked: it paints its texture, builds its
meshes with UVs, adds SOCKET_ empties and saves the .blend next to itself. After
that the .blend is the source; export_all.py turns it into a .glb for Godot.

Conventions (docs/ASSET_PIPELINE.md): metres, real sizes, Blender +Z up, materials
named M_Name (Godot maps them to res://assets/materials/M_Name.tres), textures
T_Name.png under assets/textures/, markers as empties named SOCKET_Name.
"""

import math
import os

import bmesh
import bpy
import numpy as np

ROOT = os.path.normpath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))


def project_path(*parts: str) -> str:
	return os.path.join(ROOT, *parts)


# --- Scene -----------------------------------------------------------------------

def reset() -> None:
	"""Starts from an empty scene in metres."""
	bpy.ops.wm.read_factory_settings(use_empty=True)
	scene = bpy.context.scene
	scene.unit_settings.system = "METRIC"
	scene.unit_settings.scale_length = 1.0


def save(blend_path: str) -> None:
	bpy.context.preferences.filepaths.save_version = 0  # no .blend1 backups
	bpy.ops.wm.save_as_mainfile(filepath=blend_path, compress=True)
	print("Saved", os.path.relpath(blend_path, ROOT))


def empty(name: str, location=(0.0, 0.0, 0.0), rotation=(0.0, 0.0, 0.0), parent=None):
	obj = bpy.data.objects.new(name, None)
	obj.empty_display_type = "PLAIN_AXES"
	obj.empty_display_size = 0.01
	obj.location = location
	obj.rotation_euler = rotation
	obj.parent = parent
	bpy.context.scene.collection.objects.link(obj)
	return obj


def socket(name: str, location, parent=None):
	"""A marker the game reads (Godot gets a Marker3D called name)."""
	return empty("SOCKET_" + name, location, parent=parent)


# --- Textures ----------------------------------------------------------------------

class Canvas:
	"""An RGB float image painted with numpy, y down like an image editor."""

	def __init__(self, width: int, height: int, color=(1.0, 1.0, 1.0)):
		self.w = width
		self.h = height
		self.px = np.ones((height, width, 3), np.float32) * np.array(color, np.float32)
		self.rng = np.random.default_rng(7)

	def rect(self, x, y, w, h, color):
		self.px[y:y + h, x:x + w] = color

	def gradient_v(self, x, y, w, h, top, bottom):
		t = np.linspace(0.0, 1.0, h, dtype=np.float32)[:, None, None]
		self.px[y:y + h, x:x + w] = np.array(top) * (1.0 - t) + np.array(bottom) * t

	def gradient_h(self, x, y, w, h, left, right):
		t = np.linspace(0.0, 1.0, w, dtype=np.float32)[None, :, None]
		self.px[y:y + h, x:x + w] = np.array(left) * (1.0 - t) + np.array(right) * t

	def noise(self, x, y, w, h, amount, grain=1):
		"""Adds brightness noise; grain > 1 makes blotches grain px wide."""
		small = self.rng.normal(0.0, amount, (h // grain + 1, w // grain + 1, 1))
		big = np.repeat(np.repeat(small, grain, 0), grain, 1)[:h, :w]
		self.px[y:y + h, x:x + w] *= 1.0 + big.astype(np.float32)

	def speckle(self, x, y, w, h, color, density):
		mask = self.rng.random((h, w)) < density
		self.px[y:y + h, x:x + w][mask] = color

	def disc(self, cx, cy, radius, color, ring=None):
		"""A filled circle (or a ring when ring = inner radius)."""
		ys, xs = np.mgrid[0:self.h, 0:self.w]
		d = np.hypot(xs + 0.5 - cx, ys + 0.5 - cy)
		mask = d <= radius
		if ring is not None:
			mask &= d > ring
		self.px[mask] = color

	def text(self, x, y, string, color, scale=1, spacing=1, tall=1):
		"""Draws string with the 5x7 pixel font below (tall stretches it
		vertically); returns the width."""
		cx = x
		for ch in string:
			glyph = FONT.get(ch)
			if glyph is None:
				cx += 3 * scale
				continue
			top = y - (2 * scale * tall if ch in ACCENTED_ABOVE else 0)
			for row, bits in enumerate(glyph):
				for col, bit in enumerate(bits):
					if bit == "#":
						self.rect(cx + col * scale, top + row * scale * tall, scale, scale * tall, color)
			cx += (len(glyph[0]) + spacing) * scale
		return cx - x - spacing * scale

	def pixels(self, x, y, rows, color):
		"""Draws a little pixel picture: rows of '#' (paint) and '.' (skip)."""
		for row, bits in enumerate(rows):
			for col, bit in enumerate(bits):
				if bit == "#":
					self.rect(x + col, y + row, 1, 1, color)

	@staticmethod
	def text_width(string, scale=1, spacing=1):
		w = 0
		for ch in string:
			glyph = FONT.get(ch)
			w += ((len(glyph[0]) if glyph else 2) + spacing) * scale
		return w - spacing * scale

	def save(self, path: str):
		"""Writes a PNG (via Blender, so no extra Python packages are needed)."""
		os.makedirs(os.path.dirname(path), exist_ok=True)
		name = os.path.basename(path)
		img = bpy.data.images.new(name, self.w, self.h, alpha=False)
		rgba = np.ones((self.h, self.w, 4), np.float32)
		rgba[:, :, :3] = np.clip(self.px, 0.0, 1.0)
		img.pixels.foreach_set(np.flipud(rgba).ravel())  # Blender stores rows bottom-up.
		img.filepath_raw = path
		img.file_format = "PNG"
		img.save()
		bpy.data.images.remove(img)
		print("Painted", os.path.relpath(path, ROOT))


def srgb(hex_color: str):
	"""'#rrggbb' -> (r, g, b) 0..1. Textures are painted in sRGB, like a paint program."""
	hex_color = hex_color.lstrip("#")
	return tuple(int(hex_color[i:i + 2], 16) / 255.0 for i in (0, 2, 4))


ACCENTED_ABOVE = "ĞİÖÜ"
FONT = {
	"A": [".###.", "#...#", "#...#", "#####", "#...#", "#...#", "#...#"],
	"B": ["####.", "#...#", "#...#", "####.", "#...#", "#...#", "####."],
	"D": ["####.", "#...#", "#...#", "#...#", "#...#", "#...#", "####."],
	"E": ["#####", "#....", "#....", "####.", "#....", "#....", "#####"],
	"G": [".###.", "#...#", "#....", "#.###", "#...#", "#...#", ".###."],
	"H": ["#...#", "#...#", "#...#", "#####", "#...#", "#...#", "#...#"],
	"I": ["###", ".#.", ".#.", ".#.", ".#.", ".#.", "###"],
	"L": ["#....", "#....", "#....", "#....", "#....", "#....", "#####"],
	"N": ["#...#", "##..#", "#.#.#", "#.#.#", "#..##", "#...#", "#...#"],
	"O": [".###.", "#...#", "#...#", "#...#", "#...#", "#...#", ".###."],
	"P": ["####.", "#...#", "#...#", "####.", "#....", "#....", "#...."],
	"R": ["####.", "#...#", "#...#", "####.", "#.#..", "#..#.", "#...#"],
	"S": [".####", "#....", "#....", ".###.", "....#", "....#", "####."],
	"T": ["#####", "..#..", "..#..", "..#..", "..#..", "..#..", "..#.."],
	"0": [".###.", "#...#", "#..##", "#.#.#", "##..#", "#...#", ".###."],
	"1": [".#.", "##.", ".#.", ".#.", ".#.", ".#.", "###"],
	"3": ["####.", "....#", "....#", ".###.", "....#", "....#", "####."],
	"5": ["#####", "#....", "####.", "....#", "....#", "#...#", ".###."],
	"%": ["##..#", "##.#.", "..#..", ".#...", "#.##.", "...##", "....."],
	".": [".", ".", ".", ".", ".", ".", "#"],
	"-": ["...", "...", "...", "###", "...", "...", "..."],
	"C": [".###.", "#...#", "#....", "#....", "#....", "#...#", ".###."],
	"F": ["#####", "#....", "#....", "####.", "#....", "#....", "#...."],
	"J": ["..###", "...#.", "...#.", "...#.", "...#.", "#..#.", ".##.."],
	"K": ["#...#", "#..#.", "#.#..", "##...", "#.#..", "#..#.", "#...#"],
	"M": ["#...#", "##.##", "#.#.#", "#.#.#", "#...#", "#...#", "#...#"],
	"U": ["#...#", "#...#", "#...#", "#...#", "#...#", "#...#", ".###."],
	"V": ["#...#", "#...#", "#...#", "#...#", "#...#", ".#.#.", "..#.."],
	"Y": ["#...#", "#...#", ".#.#.", "..#..", "..#..", "..#..", "..#.."],
	"Z": ["#####", "....#", "...#.", "..#..", ".#...", "#....", "#####"],
	"2": [".###.", "#...#", "....#", "...#.", "..#..", ".#...", "#####"],
	"4": ["...#.", "..##.", ".#.#.", "#..#.", "#####", "...#.", "...#."],
	"6": [".###.", "#....", "#....", "####.", "#...#", "#...#", ".###."],
	"7": ["#####", "....#", "...#.", "..#..", ".#...", ".#...", ".#..."],
	"8": [".###.", "#...#", "#...#", ".###.", "#...#", "#...#", ".###."],
	"9": [".###.", "#...#", "#...#", ".####", "....#", "....#", ".###."],
	"/": ["....#", "...#.", "...#.", "..#..", ".#...", ".#...", "#...."],
	# Turkish capitals. Dots and breves sit above the letter (ACCENTED_ABOVE: drawn two
	# rows higher, so leave room); cedillas hang one row below it.
	"Ç": [".###.", "#...#", "#....", "#....", "#....", "#...#", ".###.", "..#.."],
	"Ş": [".####", "#....", "#....", ".###.", "....#", "....#", "####.", "..#.."],
	"Ğ": ["#...#", ".###.", ".###.", "#...#", "#....", "#.###", "#...#", "#...#", ".###."],
	"İ": [".#.", "...", "###", ".#.", ".#.", ".#.", ".#.", ".#.", "###"],
	"Ö": [".#.#.", ".....", ".###.", "#...#", "#...#", "#...#", "#...#", "#...#", ".###."],
	"Ü": [".#.#.", ".....", "#...#", "#...#", "#...#", "#...#", "#...#", "#...#", ".###."],
}


# --- Materials ---------------------------------------------------------------------

def material(name: str, texture_path: str | None = None, color=(1.0, 1.0, 1.0), emissive=False):
	"""An M_ material for previews in Blender. In the game, M_Name is replaced by
	res://assets/materials/M_Name.tres, so only the name and texture matter here."""
	assert name.startswith("M_"), "Materials are named M_Something: " + name
	mat = bpy.data.materials.new(name)
	tree = mat.node_tree
	tree.nodes.clear()
	out = tree.nodes.new("ShaderNodeOutputMaterial")
	if emissive:
		shader = tree.nodes.new("ShaderNodeEmission")
		shader.inputs["Strength"].default_value = 1.0
		color_input = shader.inputs["Color"]
	else:
		shader = tree.nodes.new("ShaderNodeBsdfPrincipled")
		shader.inputs["Roughness"].default_value = 1.0
		shader.inputs["Specular IOR Level"].default_value = 0.0
		color_input = shader.inputs["Base Color"]
	tree.links.new(shader.outputs[0], out.inputs["Surface"])
	color_input.default_value = (*color, 1.0)
	if texture_path:
		image = bpy.data.images.load(texture_path, check_existing=True)
		image_node = tree.nodes.new("ShaderNodeTexImage")
		image_node.image = image
		image_node.interpolation = "Closest"
		tree.links.new(image_node.outputs["Color"], color_input)
	return mat


# --- Meshes ------------------------------------------------------------------------

class Atlas:
	"""Pixel rectangles of a texture -> UV rectangles (u0, v0, u1, v1)."""

	def __init__(self, width: int, height: int):
		self.w = width
		self.h = height

	def rect(self, x, y, w, h):
		# Images are y down, UVs v up.
		return (x / self.w, 1.0 - (y + h) / self.h, (x + w) / self.w, 1.0 - y / self.h)


def circle(segments: int, front_angle=-90.0):
	"""Unit circle points, counter-clockwise from +Z. The middle of the texture
	(u = 0.5) faces front_angle degrees (default -Y, Blender's front view; it
	becomes +Z in Godot, the side a held item shows to the camera)."""
	start = math.radians(front_angle) - math.pi
	return [(math.cos(start + i * 2.0 * math.pi / segments), math.sin(start + i * 2.0 * math.pi / segments))
		for i in range(segments)]


def superellipse(segments: int, exponent=4.0, front_angle=-90.0):
	"""A rounded square, -1..1 (exponent 2 is a circle; higher is boxier)."""
	pts = []
	for x, y in circle(segments, front_angle):
		px = math.copysign(abs(x) ** (2.0 / exponent), x)
		py = math.copysign(abs(y) ** (2.0 / exponent), y)
		pts.append((px, py))
	return pts


def loft(name, section, rings, bands, cap_bottom=None, cap_top=None, material=None,
		parent=None, location=(0.0, 0.0, 0.0), sharp_angle=50.0):
	"""Sweeps a closed 2D section up through rings to make a lathe-like mesh.

	section: unit points (circle(), superellipse()), counter-clockwise.
	rings: [(z, scale_x, scale_y)] or [(z, scale_x, scale_y, centre_x, centre_y)]
		from bottom to top, in the object's space.
	bands: for each gap between rings, (uv_rect, v_bottom, v_top): the texture
		wraps once around inside uv_rect, v_* are 0..1 inside it.
	cap_bottom / cap_top: a uv_rect to close that end (the section is mapped
		into it as seen from outside), or None to leave it open.
	"""
	assert len(bands) == len(rings) - 1
	mesh = bpy.data.meshes.new(name)
	bm = bmesh.new()
	uv = bm.loops.layers.uv.new("UVMap")
	n = len(section)
	# Texture u runs with the distance around the section.
	lengths = [math.dist(section[i], section[(i + 1) % n]) for i in range(n)]
	arc = [sum(lengths[:i]) / sum(lengths) for i in range(n + 1)]
	rings = [tuple(r) + (0.0, 0.0)[len(r) - 3:] for r in rings]
	verts = [[bm.verts.new((x * sx + cx, y * sy + cy, z)) for x, y in section] for z, sx, sy, cx, cy in rings]
	for r, (rect, vb, vt) in enumerate(bands):
		u0, v0, u1, v1 = rect
		for i in range(n):
			j = (i + 1) % n
			face = bm.faces.new((verts[r][i], verts[r][j], verts[r + 1][j], verts[r + 1][i]))
			coords = ((arc[i], vb), (arc[i + 1], vb), (arc[i + 1], vt), (arc[i], vt))
			for loop, (u, v) in zip(face.loops, coords):
				loop[uv].uv = (u0 + (u1 - u0) * u, v0 + (v1 - v0) * v)
	for ring, rect, flip in ((0, cap_bottom, True), (len(rings) - 1, cap_top, False)):
		if rect is None:
			continue
		loop_verts = verts[ring][::-1] if flip else verts[ring]
		face = bm.faces.new(loop_verts)
		u0, v0, u1, v1 = rect
		for loop in face.loops:
			x, y = section[verts[ring].index(loop.vert)]
			if flip:
				x = -x  # Seen from below: mirror so the cap reads the right way round.
			loop[uv].uv = (u0 + (u1 - u0) * (x * 0.5 + 0.5), v0 + (v1 - v0) * (y * 0.5 + 0.5))
	bm.normal_update()
	bm.to_mesh(mesh)
	bm.free()
	return _finish(mesh, name, material, parent, location, sharp_angle)


def box(name, size, uv_rect, material=None, parent=None, location=(0.0, 0.0, 0.0), origin=(0.0, 0.0, 0.0)):
	"""A box (sx, sy, sz); every face shows the whole uv_rect. origin: which
	point of the box is at the object's origin, -1..1 per axis (0 = centre)."""
	sx, sy, sz = (s * 0.5 for s in size)
	ox, oy, oz = (-o * h for o, h in zip(origin, (sx, sy, sz)))
	mesh = bpy.data.meshes.new(name)
	bm = bmesh.new()
	uv = bm.loops.layers.uv.new("UVMap")
	v = {}
	for x in (-1, 1):
		for y in (-1, 1):
			for z in (-1, 1):
				v[x, y, z] = bm.verts.new((x * sx + ox, y * sy + oy, z * sz + oz))
	quads = [
		[(-1, -1, -1), (1, -1, -1), (1, -1, 1), (-1, -1, 1)],  # front (-Y)
		[(1, 1, -1), (-1, 1, -1), (-1, 1, 1), (1, 1, 1)],  # back
		[(1, -1, -1), (1, 1, -1), (1, 1, 1), (1, -1, 1)],  # right
		[(-1, 1, -1), (-1, -1, -1), (-1, -1, 1), (-1, 1, 1)],  # left
		[(-1, -1, 1), (1, -1, 1), (1, 1, 1), (-1, 1, 1)],  # top
		[(-1, 1, -1), (1, 1, -1), (1, -1, -1), (-1, -1, -1)],  # bottom
	]
	u0, v0, u1, v1 = uv_rect
	for quad in quads:
		face = bm.faces.new([v[k] for k in quad])
		for loop, (u, w) in zip(face.loops, ((0, 0), (1, 0), (1, 1), (0, 1))):
			loop[uv].uv = (u0 + (u1 - u0) * u, v0 + (v1 - v0) * w)
	bm.normal_update()
	bm.to_mesh(mesh)
	bm.free()
	return _finish(mesh, name, material, parent, location, 30.0)


def plate(name, outline, thickness, uv_rect, material=None, parent=None, location=(0.0, 0.0, 0.0)):
	"""A flat shape (outline: (x, y) points in order) with some
	thickness upwards; the top and bottom show uv_rect mapped over its bounds."""
	area = sum(a[0] * b[1] - b[0] * a[1] for a, b in zip(outline, outline[1:] + outline[:1]))
	if area < 0.0:
		outline = outline[::-1]
	xs = [p[0] for p in outline]
	ys = [p[1] for p in outline]
	minx, maxx, miny, maxy = min(xs), max(xs), min(ys), max(ys)
	mesh = bpy.data.meshes.new(name)
	bm = bmesh.new()
	uv = bm.loops.layers.uv.new("UVMap")
	bottom = [bm.verts.new((x, y, 0.0)) for x, y in outline]
	top = [bm.verts.new((x, y, thickness)) for x, y in outline]
	u0, v0, u1, v1 = uv_rect

	def map_uv(co):
		return (u0 + (u1 - u0) * (co.x - minx) / (maxx - minx), v0 + (v1 - v0) * (co.y - miny) / (maxy - miny))

	for face in (bm.faces.new(top), bm.faces.new(bottom[::-1])):
		for loop in face.loops:
			loop[uv].uv = map_uv(loop.vert.co)
	n = len(outline)
	for i in range(n):
		j = (i + 1) % n
		face = bm.faces.new((bottom[i], bottom[j], top[j], top[i]))
		for loop in face.loops:
			loop[uv].uv = map_uv(loop.vert.co)
	bm.normal_update()
	bm.to_mesh(mesh)
	bm.free()
	return _finish(mesh, name, material, parent, location, 30.0)


def _finish(mesh, name, material, parent, location, sharp_angle):
	if material is not None:
		mesh.materials.append(material)
	obj = bpy.data.objects.new(name, mesh)
	obj.location = location
	obj.parent = parent
	bpy.context.scene.collection.objects.link(obj)
	mesh.shade_smooth()
	mesh.set_sharp_from_angle(angle=math.radians(sharp_angle))
	return obj


def triangle_count(obj) -> int:
	return sum(len(p.vertices) - 2 for p in obj.data.polygons)


def transform_mesh(obj, matrix) -> None:
	"""Moves obj's vertices by matrix (in its own space) and keeps the object
	where it is: shape a part with a rotation about a joint, then bake it in."""
	obj.data.transform(matrix)
	obj.data.update()


def bake_transform(obj) -> None:
	"""Applies obj's location/rotation to its vertices (object ends at identity)."""
	from mathutils import Matrix
	obj.data.transform(obj.matrix_basis)
	obj.matrix_basis = Matrix.Identity(4)


def rotation_about(pivot, axis: str, degrees: float):
	"""A matrix rotating about pivot (x, y, z) around the X, Y or Z axis."""
	from mathutils import Matrix, Vector
	p = Vector(pivot)
	return Matrix.Translation(p) @ Matrix.Rotation(math.radians(degrees), 4, axis) @ Matrix.Translation(-p)


def armature(name: str, bones):
	"""An armature from [(bone, head, tail, parent or None)] (world positions)."""
	data = bpy.data.armatures.new(name)
	obj = bpy.data.objects.new(name, data)
	bpy.context.scene.collection.objects.link(obj)
	bpy.context.view_layer.objects.active = obj
	bpy.ops.object.mode_set(mode="EDIT")
	for bone, head, tail, parent in bones:
		eb = data.edit_bones.new(bone)
		eb.head = head
		eb.tail = tail
		if parent:
			eb.parent = data.edit_bones[parent]
	bpy.ops.object.mode_set(mode="OBJECT")
	return obj


def weigh(obj, weights) -> None:
	"""Vertex groups from weights(world position) -> {bone: weight}, normalised.
	Weigh parts before joining them; bind the joined mesh with bind()."""
	groups = {}
	for v in obj.data.vertices:
		w = weights(obj.matrix_world @ v.co)
		total = sum(w.values())
		for bone, value in w.items():
			if value <= 0.0:
				continue
			if bone not in groups:
				groups[bone] = obj.vertex_groups.get(bone) or obj.vertex_groups.new(name=bone)
			groups[bone].add([v.index], value / total, "REPLACE")


def bind(obj, rig) -> None:
	"""Skins obj (already weighed) to rig."""
	obj.parent = rig
	obj.modifiers.new("Armature", "ARMATURE").object = rig


def join(name: str, objects):
	"""Merges objects (meshes) into one called name."""
	bpy.ops.object.select_all(action="DESELECT")
	for obj in objects:
		obj.select_set(True)
	bpy.context.view_layer.objects.active = objects[0]
	bpy.ops.object.join()
	merged = bpy.context.view_layer.objects.active
	merged.name = name
	merged.data.name = name
	return merged


def bone_socket(name: str, rig, bone: str, location):
	"""A SOCKET_ marker that follows bone (world rest position)."""
	from mathutils import Matrix
	obj = empty("SOCKET_" + name)
	obj.parent = rig
	obj.parent_type = "BONE"
	obj.parent_bone = bone
	obj.matrix_world = Matrix.Translation(location)
	return obj


def smoothstep(edge0: float, edge1: float, x: float) -> float:
	t = min(max((x - edge0) / (edge1 - edge0), 0.0), 1.0)
	return t * t * (3.0 - 2.0 * t)


# --- Architecture: meshes built face by face ---------------------------------------
#
# Buildings and street pieces are mostly flat faces. Builder collects polygons, each
# with a texture mapping and a material, and makes one flat-shaded object. A face's
# texture coordinates come from where it lies on its plane, in metres, as seen from
# outside: u to the right, v up (for floors and tops: u along +X, v along +Y).

# Outward direction of a face -> (u axis, v axis) seen from outside.
_FACE_AXES = {
	"-y": ((1.0, 0.0, 0.0), (0.0, 0.0, 1.0)),
	"+y": ((-1.0, 0.0, 0.0), (0.0, 0.0, 1.0)),
	"+x": ((0.0, 1.0, 0.0), (0.0, 0.0, 1.0)),
	"-x": ((0.0, -1.0, 0.0), (0.0, 0.0, 1.0)),
	"+z": ((1.0, 0.0, 0.0), (0.0, 1.0, 0.0)),
	"-z": ((1.0, 0.0, 0.0), (0.0, -1.0, 0.0)),
}


class Tile:
	"""A texture that repeats every metres (a tileable texture with its own material).
	Faces of neighbouring pieces line up when the piece size is a multiple of it."""

	def __init__(self, metres: float, offset=(0.0, 0.0)):
		self.metres = metres
		self.offset = offset

	def __call__(self, u, v, bounds):
		return (u / self.metres + self.offset[0], v / self.metres + self.offset[1])


class Stretch:
	"""The face's extent mapped onto an atlas rectangle (u0, v0, u1, v1)."""

	def __init__(self, rect, turn=False):
		self.rect = rect
		self.turn = turn  # picture turned a quarter: its width runs up the face

	def __call__(self, u, v, bounds):
		s = (u - bounds[0]) / max(bounds[2] - bounds[0], 1e-6)
		t = (v - bounds[1]) / max(bounds[3] - bounds[1], 1e-6)
		if self.turn:
			s, t = t, 1.0 - s
		u0, v0, u1, v1 = self.rect
		return (u0 + (u1 - u0) * s, v0 + (v1 - v0) * t)


class Area:
	"""A fixed area of the face's plane, (u0, v0)-(u1, v1) in metres, mapped onto an
	atlas rectangle: faces cut out of one surface keep one continuous picture."""

	def __init__(self, rect, area):
		self.rect = rect
		self.area = area

	def __call__(self, u, v, bounds):
		a0, b0, a1, b1 = self.area
		u0, v0, u1, v1 = self.rect
		return (u0 + (u1 - u0) * (u - a0) / (a1 - a0), v0 + (v1 - v0) * (v - b0) / (b1 - b0))


class Sides:
	"""Different mappings by which way a face looks: Sides(default, {"+z": top})."""

	def __init__(self, default, by_side):
		self.default = default
		self.by_side = by_side

	def for_side(self, side):
		return self.by_side.get(side, self.default)


class Builder:
	"""Collects polygons and makes one flat-shaded mesh object with them.
	Materials are given once; faces refer to them by index."""

	def __init__(self, *materials):
		self.materials = list(materials)
		self.faces = []  # (points, mapper, material index)

	def poly(self, points, mapper, mat=0, facing=None):
		"""A polygon; points counter-clockwise seen from outside, or give facing
		(an outward direction) to have them turned round when needed."""
		from mathutils import Vector
		points = [Vector(p) for p in points]
		if facing is not None and _newell(points).dot(Vector(facing)) < 0.0:
			points.reverse()
		self.faces.append((points, mapper, mat))

	def quad(self, a, b, c, d, mapper, mat=0):
		self.poly((a, b, c, d), mapper, mat)

	def box(self, lo, hi, mapper, mat=0, sides=None, skip=""):
		"""An axis-aligned box from corner lo to hi. sides: {"-y": (mapper, mat)}
		for faces that differ; skip: faces to leave out ("-z +y"), e.g. ones that
		sit against something."""
		x0, y0, z0 = lo
		x1, y1, z1 = hi
		quads = {
			"-y": ((x0, y0, z0), (x1, y0, z0), (x1, y0, z1), (x0, y0, z1)),
			"+y": ((x1, y1, z0), (x0, y1, z0), (x0, y1, z1), (x1, y1, z1)),
			"+x": ((x1, y0, z0), (x1, y1, z0), (x1, y1, z1), (x1, y0, z1)),
			"-x": ((x0, y1, z0), (x0, y0, z0), (x0, y0, z1), (x0, y1, z1)),
			"+z": ((x0, y0, z1), (x1, y0, z1), (x1, y1, z1), (x0, y1, z1)),
			"-z": ((x0, y1, z0), (x1, y1, z0), (x1, y0, z0), (x0, y0, z0)),
		}
		skipped = skip.split()
		for side, points in quads.items():
			if side in skipped:
				continue
			m, k = (sides or {}).get(side, (mapper, mat))
			self.poly(points, m, k)

	def extrude(self, profile, x0, x1, mapper, mat=0, caps=None, cap_mat=None):
		"""A profile [(y, z), ...] (a closed outline, either winding) swept along X
		from x0 to x1, e.g. a kerb or a coping. caps: mapper for the two ends, or
		None to leave them open."""
		cy = sum(p[0] for p in profile) / len(profile)
		cz = sum(p[1] for p in profile) / len(profile)
		n = len(profile)
		for i in range(n):
			(ya, za), (yb, zb) = profile[i], profile[(i + 1) % n]
			out = (0.0, (ya + yb) * 0.5 - cy, (za + zb) * 0.5 - cz)
			self.poly(((x0, ya, za), (x0, yb, zb), (x1, yb, zb), (x1, ya, za)), mapper, mat, facing=out)
		if caps is not None:
			k = mat if cap_mat is None else cap_mat
			self.poly([(x0, y, z) for y, z in profile], caps, k, facing=(-1.0, 0.0, 0.0))
			self.poly([(x1, y, z) for y, z in profile], caps, k, facing=(1.0, 0.0, 0.0))

	def build(self, name, parent=None, location=(0.0, 0.0, 0.0)):
		from mathutils import Vector
		mesh = bpy.data.meshes.new(name)
		bm = bmesh.new()
		uv = bm.loops.layers.uv.new("UVMap")
		verts = {}

		def vert(p):
			key = (round(p.x, 5), round(p.y, 5), round(p.z, 5))
			if key not in verts:
				verts[key] = bm.verts.new(key)
			return verts[key]

		for points, mapper, mat in self.faces:
			normal = _newell(points)
			axis = max(range(3), key=lambda i: abs(normal[i]))
			side = ("+" if normal[axis] > 0.0 else "-") + "xyz"[axis]
			ua, va = (Vector(a) for a in _FACE_AXES[side])
			if isinstance(mapper, Sides):
				mapper = mapper.for_side(side)
			plane = [(p.dot(ua), p.dot(va)) for p in points]
			bounds = (min(c[0] for c in plane), min(c[1] for c in plane),
				max(c[0] for c in plane), max(c[1] for c in plane))
			try:
				face = bm.faces.new([vert(p) for p in points])
			except ValueError:  # the same corners as another face: a two-sided sheet
				face = bm.faces.new([bm.verts.new(p) for p in points])
			face.material_index = mat
			for loop, (u, v) in zip(face.loops, plane):
				loop[uv].uv = mapper(u, v, bounds)
		bm.normal_update()
		bm.to_mesh(mesh)
		bm.free()
		for m in self.materials:
			mesh.materials.append(m)
		obj = bpy.data.objects.new(name, mesh)
		obj.location = location
		obj.parent = parent
		bpy.context.scene.collection.objects.link(obj)
		mesh.shade_flat()
		return obj


def _newell(points):
	from mathutils import Vector
	n = Vector((0.0, 0.0, 0.0))
	for a, b in zip(points, points[1:] + points[:1]):
		n.x += (a.y - b.y) * (a.z + b.z)
		n.y += (a.z - b.z) * (a.x + b.x)
		n.z += (a.x - b.x) * (a.y + b.y)
	return n.normalized() if n.length > 0.0 else n


COLLISION_SUFFIX = "-convcolonly"


def collider(name, lo, hi, parent=None):
	"""A collision box (lo, hi corners): an untextured mesh named Name-convcolonly,
	which Godot turns into a StaticBody3D with a box-like convex shape and does not
	draw. Keep colliders few and simple; never use the drawn mesh."""
	b = Builder()
	b.box(lo, hi, Stretch((0.0, 0.0, 1.0, 1.0)))
	obj = b.build(name + COLLISION_SUFFIX, parent)
	obj.data.uv_layers.remove(obj.data.uv_layers[0])
	return obj


def rod(name, p0, p1, radius, uv_rect, material=None, segments=6, radius_end=None, parent=None):
	"""A straight tube from p0 to p1 (a pipe, a pole, a bar), open at both ends;
	the texture wraps once around it. radius_end makes it taper."""
	from mathutils import Vector
	a, b = Vector(p0), Vector(p1)
	length = (b - a).length
	r1 = radius if radius_end is None else radius_end
	obj = loft(name, circle(segments), [(0.0, radius, radius), (length, r1, r1)], [(uv_rect, 0.0, 1.0)],
		material=material, parent=None)
	obj.matrix_world = (b - a).to_track_quat("Z", "Y").to_matrix().to_4x4()
	obj.location = a
	bake_transform(obj)
	obj.parent = parent
	return obj
