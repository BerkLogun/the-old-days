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
			for row, bits in enumerate(glyph):
				for col, bit in enumerate(bits):
					if bit == "#":
						self.rect(cx + col * scale, y + row * scale * tall, scale, scale * tall, color)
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
