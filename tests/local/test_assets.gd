extends LocalTest
## Asset contract (docs/ASSET_PIPELINE.md): every item model is a Blender
## export (a scene inherited from a .glb under assets/models), draws with the
## game's M_ materials, has no primitive meshes, stays inside the prop triangle
## budget, and its textures are imported as crisp, uncompressed pixels. The
## player is drawn only with Blender character models: a skeleton with the
## humanoid bones and the hand and mouth markers the code uses. Scenery models
## (street kit, furniture) keep their budgets, have collision, and their
## textures have mipmaps (big surfaces seen from afar); the level uses
## greybox blocks only for the ground and the movement test area.

const MODELS_DIR := "res://assets/models/"
const MATERIALS_DIR := "res://assets/materials/"
const TEXTURE_DIRS: Array[String] = ["res://assets/textures/props/", "res://assets/textures/characters/",
	"res://assets/textures/environment/", "res://assets/textures/furniture/"]
const MIPMAPPED_TEXTURE_DIRS: Array[String] = ["res://assets/textures/environment/", "res://assets/textures/furniture/"]
## Scenery model folders and their triangle budgets (validate.py has the same).
const SCENERY := {"res://assets/models/environment/": 1500, "res://assets/models/furniture/": 1000}
const WORLD_SCENE := "res://game/world/world.tscn"
const GREYBOX_PARENT := "Greybox"
const PROP_TRIANGLES := 400
const CHARACTER_TRIANGLES := 3000
const CHARACTER_MODELS_DIR := "res://assets/models/characters/"
## Same list as HUMANOID_BONES in assets/source/scripts/validate.py.
const HUMANOID_BONES: Array[String] = [
	"hips", "spine", "chest", "neck", "head",
	"upperarm.L", "forearm.L", "hand.L", "thigh.L", "shin.L", "foot.L",
	"upperarm.R", "forearm.R", "hand.R", "thigh.R", "shin.R", "foot.R",
]
const CHARACTER_MARKERS: Array[String] = ["HandR", "HandL", "Mouth"]


func module_name() -> String:
	return "assets"


func run() -> void:
	print("Assets (Blender models, materials, budgets)")
	for item: ItemDefinition in (load(ItemCatalog.PATH) as ItemCatalog).items:
		var scene := item.model_scene
		var file := scene.resource_path.get_file()
		var base := scene.get_state().get_node_instance(0)
		check(base != null and base.resource_path.begins_with(MODELS_DIR) and base.resource_path.ends_with(".glb"),
				"%s is built on a Blender model (%s)" % [file, base.resource_path if base else "none"])
		var root := scene.instantiate()
		var found := {"triangles": 0, "primitives": [], "foreign": []}
		_scan(root, found)
		check(found.primitives.is_empty(), "%s: no primitive meshes%s" % [file, _list(found.primitives)])
		check(found.foreign.is_empty(), "%s: materials come from assets/materials%s" % [file, _list(found.foreign)])
		check(found.triangles <= PROP_TRIANGLES, "%s: %d triangles (budget %d)" % [file, found.triangles, PROP_TRIANGLES])
		root.free()

	_check_player()
	_check_scenery()
	_check_level()

	for dir in TEXTURE_DIRS:
		for file in DirAccess.get_files_at(dir):
			if file.get_extension() != "png":
				continue
			var settings := ConfigFile.new()
			settings.load(dir + file + ".import")
			check(settings.get_value("params", "compress/mode", -1) == 0
					and settings.get_value("params", "detect_3d/compress_to", -1) == 0,
					"%s is imported lossless and stays that way when used in 3D" % file)
			if dir in MIPMAPPED_TEXTURE_DIRS:
				check(settings.get_value("params", "mipmaps/generate", false) == true, "%s has mipmaps" % file)


## Every mesh on the player (body and first-person hands) comes from a
## character model; the body's skeleton has the bones and markers the code uses.
func _check_player() -> void:
	var player := (load(PLAYER_SCENE) as PackedScene).instantiate()
	var found := {"triangles": 0, "primitives": [], "foreign": []}
	_scan(player, found)
	check(found.primitives.is_empty(), "player: no primitive meshes%s" % _list(found.primitives))
	check(found.foreign.is_empty(), "player: materials come from assets/materials%s" % _list(found.foreign))
	var not_character: Array[String] = []
	for mesh: MeshInstance3D in player.find_children("*", "MeshInstance3D", true, false):
		if not _from_model(mesh, CHARACTER_MODELS_DIR):
			not_character.append(str(player.get_path_to(mesh)))
	check(not_character.is_empty(), "player: every mesh is part of a character model%s" % _list(not_character))
	var character := player.get_node("VisualRoot/Character")
	var body := {"triangles": 0, "primitives": [], "foreign": []}
	_scan(character, body)
	check(body.triangles <= CHARACTER_TRIANGLES, "character: %d triangles (budget %d)" % [body.triangles, CHARACTER_TRIANGLES])
	var skeletons := character.find_children("*", "Skeleton3D", true, false)
	check(skeletons.size() == 1, "character has one Skeleton3D")
	if skeletons.size() == 1:
		var skeleton := skeletons[0] as Skeleton3D
		var missing: Array[String] = []
		for bone in HUMANOID_BONES:
			if skeleton.find_bone(bone) == -1:
				missing.append(bone)
		check(missing.is_empty() and skeleton.get_bone_count() == HUMANOID_BONES.size(),
				"skeleton has exactly the humanoid bones%s" % _list(missing))
		for marker in CHARACTER_MARKERS:
			check(skeleton.find_child(marker, true, false) is Marker3D, "character has the %s marker on a bone" % marker)
	player.free()


## Every street kit and furniture model: no primitive meshes, game materials,
## inside its budget, and something to collide with.
func _check_scenery() -> void:
	for dir: String in SCENERY:
		var models := 0
		var problems: Array[String] = []
		for file in DirAccess.get_files_at(dir):
			if file.get_extension() != "glb":
				continue
			models += 1
			var root := (load(dir + file) as PackedScene).instantiate()
			var found := {"triangles": 0, "primitives": [], "foreign": []}
			_scan(root, found)
			if not found.primitives.is_empty() or not found.foreign.is_empty():
				problems.append("%s: primitives %s, foreign materials %s" % [file, found.primitives, found.foreign])
			if found.triangles > SCENERY[dir]:
				problems.append("%s: %d triangles" % [file, found.triangles])
			if root.find_children("*", "CollisionShape3D", true, false).is_empty():
				problems.append("%s: no collider" % file)
			root.free()
		check(models > 0 and problems.is_empty(), "%s: %d models are Blender-built, in budget (%d), with colliders%s"
				% [dir.trim_prefix(MODELS_DIR), models, SCENERY[dir], _list(problems)])


## Greybox blocks are left only for the ground and the movement test area.
func _check_level() -> void:
	var world := (load(WORLD_SCENE) as PackedScene).instantiate()
	var stray: Array[String] = []
	for block in world.find_children("*", "GreyboxBlock", true, false):
		if block.get_parent().name != GREYBOX_PARENT:
			stray.append(str(world.get_path_to(block)))
	check(stray.is_empty(), "the level has greybox blocks only under %s%s" % [GREYBOX_PARENT, _list(stray)])
	world.free()


## Whether [param node] belongs to a scene instanced from a .glb in [param dir].
func _from_model(node: Node, dir: String) -> bool:
	while node != null:
		if node.scene_file_path.begins_with(dir) and node.scene_file_path.ends_with(".glb"):
			return true
		node = node.get_parent()
	return false


func _scan(node: Node, found: Dictionary) -> void:
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		var mesh := (node as MeshInstance3D).mesh
		if mesh is PrimitiveMesh:
			found.primitives.append(node.name)
		for surface in mesh.get_surface_count():
			found.triangles += mesh.surface_get_array_index_len(surface) / 3
			var material := (node as MeshInstance3D).get_active_material(surface)
			if material == null or not material.resource_path.begins_with(MATERIALS_DIR):
				found.foreign.append("%s/%d" % [node.name, surface])
	for child in node.get_children():
		_scan(child, found)


func _list(names: Array) -> String:
	return "" if names.is_empty() else " (%s)" % ", ".join(names)
