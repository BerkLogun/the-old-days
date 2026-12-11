"""Runs INSIDE Blender: builds map chunks from the generator's npz files and exports them as GLB.

One chunk (the DESIGN.md form):
	blender -b --factory-startup --python-exit-code 1 --python build_chunk.py -- \
		<chunk.npz> <manifest.json> <chunk_i_j> <out.glb> <out.blend>
Several chunks in one Blender process (what export.py uses; saves the start-up per chunk):
	blender -b --factory-startup --python-exit-code 1 --python build_chunk.py -- --batch <jobs.json>
	jobs.json: {"manifest": "<manifest.json>", "jobs": [{"npz": .., "chunk": "chunk_0_0", "glb": .., "blend": ..}, ...]}

For every object the manifest lists for the chunk, one Blender object:
	- vertices (chunk-local metres, x east / y north / z up), faces, per-vertex UVs
	  (layer "UVMap"), per-face material indices into the object's "materials" list;
	- materials named exactly like the game materials (M_Map*), viewport colour only:
	  assets/import/model_post_import.gd swaps them for assets/materials/M_Map*.tres;
	- collision objects ("collision": true) are named "<Name>-colonly" so Godot imports
	  them as a trimesh StaticBody3D that is not drawn (no UVs, no materials).
Render objects are shaded smooth with sharp edges above SHARP_ANGLE (terrain looks
continuous, curbs and walls stay crisp). The glTF options match
assets/source/scripts/export_all.py (GLB, +Y up, modifiers applied, no images,
cameras, lights, animations, extras or tangents).

Prints one line per chunk: "[build_chunk] chunk_0_0: 5 objects, 1234 vertices, 2345 triangles, 0.4 s".
Exit code 1 (via --python-exit-code) on any error.
"""

import json
import math
import os
import sys
import time

import bpy
import numpy as np

COLLISION_HINT = "-colonly"
SHARP_ANGLE = math.radians(35.0)
# Viewport colours for previews only (the game uses assets/materials/M_Map*.tres).
VIEWPORT_COLORS = {
	"M_MapTerrain": (0.55, 0.47, 0.33, 1.0),
	"M_MapAsphalt": (0.24, 0.24, 0.25, 1.0),
	"M_MapSidewalk": (0.62, 0.6, 0.56, 1.0),
	"M_MapCurb": (0.72, 0.7, 0.66, 1.0),
	"M_MapPath": (0.6, 0.52, 0.4, 1.0),
	"M_MapGrass": (0.38, 0.48, 0.24, 1.0),
	"M_MapPlaza": (0.66, 0.62, 0.55, 1.0),
	"M_MapRoof": (0.5, 0.42, 0.38, 1.0),
	"M_MapFacade": (0.86, 0.78, 0.66, 1.0),
	"M_MapTree": (0.3, 0.42, 0.2, 1.0),
	"M_MapFacadeFar": (0.86, 0.78, 0.66, 1.0),
}


def parse_args(argv):
	args = argv[argv.index("--") + 1:] if "--" in argv else []
	if len(args) == 2 and args[0] == "--batch":
		spec = json.load(open(args[1], encoding="utf-8"))
		return spec["manifest"], spec["jobs"]
	if len(args) == 5:
		npz, manifest, chunk, glb, blend = args
		return manifest, [{"npz": npz, "chunk": chunk, "glb": glb, "blend": blend}]
	raise SystemExit("usage: build_chunk.py -- <npz> <manifest> <chunk_i_j> <out.glb> <out.blend> | --batch <jobs.json>")


def chunk_entry(manifest, chunk_name):
	for c in manifest["chunks"]:
		if "chunk_%d_%d" % (c["i"], c["j"]) == chunk_name:
			return c
	raise SystemExit("chunk %s is not in the manifest" % chunk_name)


def reset_scene():
	"""An empty scene, without re-reading factory settings (fast between chunks)."""
	for obj in list(bpy.data.objects):
		bpy.data.objects.remove(obj, do_unlink=True)
	for coll in (bpy.data.meshes, bpy.data.materials, bpy.data.cameras, bpy.data.lights, bpy.data.images):
		for block in list(coll):
			coll.remove(block)
	for coll in list(bpy.data.collections):
		bpy.data.collections.remove(coll)


def get_material(name):
	mat = bpy.data.materials.get(name)
	if mat is None:
		mat = bpy.data.materials.new(name)
		if mat.name != name:
			raise RuntimeError("material name %s became %s" % (name, mat.name))
		color = VIEWPORT_COLORS.get(name, (0.8, 0.8, 0.8, 1.0))
		mat.diffuse_color = color
		tree = getattr(mat, "node_tree", None)
		if tree is not None:
			bsdf = tree.nodes.get("Principled BSDF")
			if bsdf is not None:
				bsdf.inputs["Base Color"].default_value = color
				bsdf.inputs["Roughness"].default_value = 1.0
	return mat


def build_mesh(name, verts, faces, uvs, mat_idx, materials):
	"""A Blender mesh from numpy arrays (foreach_set: fast for big terrain meshes)."""
	verts = np.ascontiguousarray(verts, dtype=np.float32).reshape(-1, 3)
	faces = np.ascontiguousarray(faces, dtype=np.int32).reshape(-1, 3)
	if len(faces) and (faces.min() < 0 or faces.max() >= len(verts)):
		raise RuntimeError("%s: face index out of range" % name)
	if not np.all(np.isfinite(verts)):
		raise RuntimeError("%s: non-finite vertex" % name)
	mesh = bpy.data.meshes.new(name)
	mesh.vertices.add(len(verts))
	mesh.vertices.foreach_set("co", verts.ravel())
	mesh.loops.add(len(faces) * 3)
	mesh.loops.foreach_set("vertex_index", faces.ravel())
	mesh.polygons.add(len(faces))
	mesh.polygons.foreach_set("loop_start", np.arange(0, len(faces) * 3, 3, dtype=np.int32))
	for m in materials:
		mesh.materials.append(get_material(m))
	if mat_idx is not None and len(materials) > 1:
		mat_idx = np.ascontiguousarray(mat_idx, dtype=np.int32).ravel()
		if len(mat_idx) != len(faces) or (len(mat_idx) and (mat_idx.min() < 0 or mat_idx.max() >= len(materials))):
			raise RuntimeError("%s: bad material indices" % name)
		mesh.polygons.foreach_set("material_index", mat_idx)
	if uvs is not None:
		uvs = np.ascontiguousarray(uvs, dtype=np.float32).reshape(-1, 2)
		if len(uvs) != len(verts):
			raise RuntimeError("%s: %d uvs for %d vertices" % (name, len(uvs), len(verts)))
		layer = mesh.uv_layers.new(name="UVMap")
		layer.data.foreach_set("uv", uvs[faces.ravel()].ravel())
	mesh.update(calc_edges=True)
	mesh.validate(clean_customdata=False)
	return mesh


def build_chunk(manifest, job):
	started = time.monotonic()
	reset_scene()
	entry = chunk_entry(manifest, job["chunk"])
	data = np.load(job["npz"])
	scene = bpy.context.scene
	total_v = total_f = 0
	for obj_spec in entry["objects"]:
		name = obj_spec["name"]
		verts = data[name + "/v"]
		faces = data[name + "/f"]
		collision = bool(obj_spec.get("collision", False))
		if collision:
			mesh = build_mesh(name, verts, faces, None, None, [])
			obj_name = name + COLLISION_HINT
		else:
			uvs = data[name + "/uv"] if (name + "/uv") in data.files else None
			mat_idx = data[name + "/m"] if (name + "/m") in data.files else None
			materials = list(obj_spec.get("materials") or [])
			if not materials:
				raise RuntimeError("%s/%s: render object without materials" % (job["chunk"], name))
			mesh = build_mesh(name, verts, faces, uvs, mat_idx, materials)
			mesh.shade_smooth()
			mesh.set_sharp_from_angle(angle=SHARP_ANGLE)
			obj_name = name
		obj = bpy.data.objects.new(obj_name, mesh)
		if obj.name != obj_name:
			raise RuntimeError("object name %s became %s" % (obj_name, obj.name))
		scene.collection.objects.link(obj)
		total_v += len(verts)
		total_f += len(faces)
	for path in (job["glb"], job["blend"]):
		os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
	bpy.ops.wm.save_as_mainfile(filepath=os.path.abspath(job["blend"]), compress=True)
	bpy.ops.export_scene.gltf(
		filepath=os.path.abspath(job["glb"]),
		export_format="GLB",
		export_yup=True,
		export_apply=True,
		export_image_format="NONE",
		export_materials="EXPORT",
		export_cameras=False,
		export_lights=False,
		export_extras=False,
		export_tangents=False,
		export_skins=True,
		export_animations=False,
	)
	print("[build_chunk] %s: %d objects, %d vertices, %d triangles, %.2f s" % (
		job["chunk"], len(entry["objects"]), total_v, total_f, time.monotonic() - started), flush=True)


def main():
	manifest_path, jobs = parse_args(sys.argv)
	manifest = json.load(open(manifest_path, encoding="utf-8"))
	for job in jobs:
		build_chunk(manifest, job)


if __name__ == "__main__":
	main()
