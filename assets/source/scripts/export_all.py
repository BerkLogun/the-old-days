"""Exports the open .blend to assets/models/<category>/<Name>.glb, after validating it.

	blender -b assets/source/blender/props/Prop_Cigarette_01.blend --python-exit-code 1 \
		--python assets/source/scripts/export_all.py

tools/export_assets.sh runs this for every .blend (and then lets Godot import them).
Textures are not embedded: the game uses its own materials (assets/materials/M_*.tres),
matched by material name when Godot imports the model.
"""

import os
import sys

import bpy

sys.path.append(os.path.dirname(__file__))
import olddays_kit as kit  # noqa: E402
import validate  # noqa: E402


def export() -> str:
	path = bpy.data.filepath
	stem = os.path.splitext(os.path.basename(path))[0]
	out_dir = kit.project_path("assets", "models", validate.category_of(path))
	os.makedirs(out_dir, exist_ok=True)
	out = os.path.join(out_dir, stem + ".glb")
	bpy.ops.export_scene.gltf(
		filepath=out,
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
	print("Exported", os.path.relpath(out, kit.ROOT))
	return out


if __name__ == "__main__":
	if validate.validate():
		print("Not exported: fix the problems above.")
		sys.exit(1)
	export()
