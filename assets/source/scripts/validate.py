"""Checks the open .blend against the asset rules (docs/ASSET_PIPELINE.md).

	blender -b assets/source/blender/props/Prop_Cigarette_01.blend --python-exit-code 1 \
		--python assets/source/scripts/validate.py

export_all.py runs the same checks before every export and refuses to export a file
that breaks them.
"""

import os
import re
import sys

import bpy

sys.path.append(os.path.dirname(__file__))
import olddays_kit as kit  # noqa: E402

# Folder under assets/source/blender/ -> (file name prefix, triangle budget).
CATEGORIES = {
	"props": ("Prop_", 400),
	"furniture": ("Furniture_", 1000),
	"environment": ("Env_", 1500),
	"vehicles": ("Vehicle_", 2500),
	"characters": ("Character_", 3000),
}
MAX_TEXTURE = 256
## Every character rig has exactly these bones (the game poses them by name).
HUMANOID_BONES = {"hips", "spine", "chest", "neck", "head"} | {
	"%s.%s" % (bone, side) for bone in ("upperarm", "forearm", "hand", "thigh", "shin", "foot") for side in "LR"}
NAME = re.compile(r"^[A-Z][A-Za-z0-9]*$")
FILE_NAME = re.compile(r"^[A-Z][A-Za-z]*_[A-Z][A-Za-z0-9]*(_[A-Za-z0-9]+)*$")


def category_of(blend_path: str) -> str:
	return os.path.basename(os.path.dirname(blend_path))


def validate() -> list[str]:
	path = bpy.data.filepath
	errors = []
	category = category_of(path)
	stem = os.path.splitext(os.path.basename(path))[0]
	if category not in CATEGORIES:
		return ["%s is not in one of %s" % (path, ", ".join(CATEGORIES))]
	prefix, budget = CATEGORIES[category]
	if not stem.startswith(prefix) or not FILE_NAME.match(stem):
		errors.append("File name %s should look like %sName_01" % (stem, prefix))

	triangles = 0
	for obj in bpy.context.scene.objects:
		if obj.type == "EMPTY":
			if not (obj.name.startswith("SOCKET_") and NAME.match(obj.name[7:])) and not NAME.match(obj.name):
				errors.append("Empty %s: name it SOCKET_Name (a marker) or Name" % obj.name)
		elif obj.type == "MESH" and obj.name.endswith(kit.COLLISION_SUFFIX):
			if not NAME.match(obj.name[:-len(kit.COLLISION_SUFFIX)]):
				errors.append("Collider %s: name it Name%s" % (obj.name, kit.COLLISION_SUFFIX))
			if len(obj.data.vertices) > 64:
				errors.append("Collider %s has %d vertices; keep colliders simple boxes" % (obj.name, len(obj.data.vertices)))
		elif obj.type == "MESH":
			if not NAME.match(obj.name):
				errors.append("Mesh %s: name it in PascalCase (no .001 suffixes)" % obj.name)
			if not obj.data.uv_layers:
				errors.append("Mesh %s has no UVs" % obj.name)
			if not obj.material_slots or any(s.material is None for s in obj.material_slots):
				errors.append("Mesh %s has an empty material slot" % obj.name)
			triangles += kit.triangle_count(obj)
			rig = obj.find_armature()
			if rig is not None:
				bones = {b.name for b in rig.data.bones}
				unweighted = [v.index for v in obj.data.vertices
					if sum(g.weight for g in v.groups if obj.vertex_groups[g.group].name in bones) <= 0.0]
				if unweighted:
					errors.append("Mesh %s: %d vertices have no bone weights" % (obj.name, len(unweighted)))
		elif obj.type == "ARMATURE":
			names = {b.name for b in obj.data.bones}
			if category != "characters":
				errors.append("Armature %s: only characters have rigs" % obj.name)
			elif names != HUMANOID_BONES:
				errors.append("Armature %s: bones should be exactly %s (missing %s, extra %s)" % (
					obj.name, ", ".join(sorted(HUMANOID_BONES)), sorted(HUMANOID_BONES - names), sorted(names - HUMANOID_BONES)))
		elif obj.type not in ("CAMERA", "LIGHT"):
			errors.append("%s is a %s; only meshes, empties and armatures are exported" % (obj.name, obj.type))
		if any(abs(s - 1.0) > 1e-4 for s in obj.scale):
			errors.append("%s has scale %s: apply it (Ctrl+A > Scale)" % (obj.name, tuple(obj.scale)))
	if triangles > budget:
		errors.append("%d triangles; the budget for %s is %d" % (triangles, category, budget))

	for mat in bpy.data.materials:
		if mat.users == 0:
			continue
		if not mat.name.startswith("M_") or not NAME.match(mat.name[2:]):
			errors.append("Material %s: name it M_Name" % mat.name)
		elif not os.path.exists(kit.project_path("assets", "materials", mat.name + ".tres")):
			errors.append("Material %s has no assets/materials/%s.tres for the game" % (mat.name, mat.name))
	for image in bpy.data.images:
		if image.users == 0 or image.source != "FILE":
			continue
		file = os.path.normpath(bpy.path.abspath(image.filepath))
		if not file.startswith(kit.project_path("assets", "textures") + os.sep):
			errors.append("Texture %s is not under assets/textures/" % file)
		elif not os.path.exists(file):
			errors.append("Texture %s is missing" % file)
		w, h = image.size
		if w > MAX_TEXTURE or h > MAX_TEXTURE or w & (w - 1) or h & (h - 1):
			errors.append("Texture %s is %dx%d; use powers of two up to %d" % (image.name, w, h, MAX_TEXTURE))

	print("%s: %d triangles (budget %d), %d problems" % (stem, triangles, budget, len(errors)))
	for e in errors:
		print("  - " + e)
	return errors


if __name__ == "__main__":
	if validate():
		sys.exit(1)
