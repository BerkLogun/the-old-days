"""Renders the open .blend from three sides into one PNG, for reviewing an asset.

	blender -b assets/source/blender/props/Prop_Cigarette_01.blend \
		--python assets/source/scripts/render_preview.py -- preview.png [view size px] [min z]

Nothing is saved to the .blend. The views: front three-quarter, back three-quarter,
and from above. Props show their front (-Y), characters theirs (+Y). With min z,
only what is above that height is framed (e.g. 1.5 for a character's head).
"""

import math
import os
import sys

import bpy
import numpy as np
from mathutils import Vector

ARGS = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
OUT = os.path.abspath(ARGS[0] if ARGS else "preview.png")
SIZE = int(ARGS[1]) if len(ARGS) > 1 else 420
MIN_Z = float(ARGS[2]) if len(ARGS) > 2 else -1e9
CHARACTER = os.sep + "characters" + os.sep in bpy.data.filepath
VIEWS = [(-35.0, 18.0), (145.0, 18.0), (-35.0, 62.0)]  # (around Z from -Y, elevation)
if CHARACTER:
	VIEWS = [(yaw + 180.0, pitch * 0.6) for yaw, pitch in VIEWS]


def bounds():
	lo = Vector((1e9, 1e9, 1e9))
	hi = -lo
	for obj in bpy.context.scene.objects:
		if obj.type != "MESH" or obj.hide_render:
			continue
		for v in obj.data.vertices:
			p = obj.matrix_world @ v.co
			if p.z < MIN_Z:
				continue
			lo = Vector(map(min, lo, p))
			hi = Vector(map(max, hi, p))
	return lo, hi


def hide_colliders():
	for obj in bpy.context.scene.objects:
		if obj.type == "MESH" and obj.name.endswith("-convcolonly"):
			obj.hide_render = True


def setup():
	scene = bpy.context.scene
	scene.render.engine = "BLENDER_EEVEE"
	scene.render.resolution_x = SIZE
	scene.render.resolution_y = SIZE
	scene.render.film_transparent = False
	scene.view_settings.view_transform = "Standard"
	world = bpy.data.worlds.new("Preview")
	world.color = (0.2, 0.21, 0.23)
	world.node_tree.nodes["Background"].inputs["Color"].default_value = (0.2, 0.21, 0.23, 1.0)
	world.node_tree.nodes["Background"].inputs["Strength"].default_value = 0.9
	scene.world = world
	sun = bpy.data.objects.new("PreviewSun", bpy.data.lights.new("PreviewSun", "SUN"))
	sun.data.energy = 3.0
	sun.data.color = (1.0, 0.95, 0.88)
	sun.rotation_euler = (math.radians(50), 0.0, math.radians(-40))
	scene.collection.objects.link(sun)
	cam = bpy.data.objects.new("PreviewCamera", bpy.data.cameras.new("PreviewCamera"))
	cam.data.lens = 85.0
	scene.collection.objects.link(cam)
	scene.camera = cam
	return cam


def main():
	hide_colliders()
	cam = setup()
	lo, hi = bounds()
	centre = (lo + hi) * 0.5
	radius = (hi - lo).length * 0.5
	distance = radius / math.tan(cam.data.angle * 0.5) * 1.15
	tiles = []
	for i, (yaw, pitch) in enumerate(VIEWS):
		a, e = math.radians(yaw), math.radians(pitch)
		offset = Vector((math.sin(a) * math.cos(e), -math.cos(a) * math.cos(e), math.sin(e)))
		cam.location = centre + offset * distance
		cam.rotation_euler = (centre - cam.location).to_track_quat("-Z", "Y").to_euler()
		tile = OUT + ".%d.png" % i
		bpy.context.scene.render.filepath = tile
		bpy.ops.render.render(write_still=True)
		img = bpy.data.images.load(tile)
		px = np.array(img.pixels[:], np.float32).reshape(SIZE, SIZE, 4)
		tiles.append(px)
		bpy.data.images.remove(img)
		os.remove(tile)
	strip = np.concatenate(tiles, axis=1)
	out = bpy.data.images.new("preview", strip.shape[1], SIZE, alpha=False)
	out.pixels.foreach_set(strip.ravel())
	out.filepath_raw = OUT
	out.file_format = "PNG"
	out.save()
	print("Preview", OUT)


main()
