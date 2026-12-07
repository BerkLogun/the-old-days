## Generates the small placeholder textures in res://assets/textures/.
##
## Run from the project root:
##   godot --headless --script res://tools/generate_placeholder_textures.gd
## Output is deterministic (fixed seeds), so re-running only overwrites the
## files with identical content.
extends SceneTree

const OUTPUT_DIR := "res://assets/textures/"
const SIZE := 32


func _init() -> void:
	_write("ground_dirt", _noise_texture(Color("8a7558"), Color("6b5a43"), 0.10, 11, Color("9c8a6a"), 0.05))
	_write("concrete", _noise_texture(Color("9a9890"), Color("807e77"), 0.06, 22, Color("6e6c66"), 0.03))
	_write("plaster", _noise_texture(Color("d2c2a2"), Color("c0ad8b"), 0.05, 33, Color("e0d3b8"), 0.02))
	_write("asphalt", _noise_texture(Color("4a4a4e"), Color("3a3a3e"), 0.08, 44, Color("707074"), 0.06))
	_write("smoke_puff", _smoke_puff(16, 55))
	quit()


## Soft, slightly lumpy white puff with alpha, for smoke particles.
func _smoke_puff(size: int, seed_value: int) -> Image:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var image := Image.create_empty(size, size, false, Image.FORMAT_RGBA8)
	var center := Vector2(size, size) * 0.5 - Vector2(0.5, 0.5)
	for y in size:
		for x in size:
			var d := Vector2(x, y).distance_to(center) / (size * 0.5)
			var alpha := clampf(1.0 - d * d, 0.0, 1.0) * rng.randf_range(0.7, 1.0)
			image.set_pixel(x, y, Color(1, 1, 1, alpha))
	return image


## Two-tone value noise with sparse speckles; wraps seamlessly because the
## noise lattice is sampled modulo the texture size.
func _noise_texture(base: Color, dark: Color, contrast: float, seed_value: int,
		speck: Color, speck_chance: float) -> Image:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	const CELL := 4
	var lattice_size := SIZE / CELL
	var lattice: Array[float] = []
	for i in lattice_size * lattice_size:
		lattice.append(rng.randf())

	var image := Image.create_empty(SIZE, SIZE, false, Image.FORMAT_RGB8)
	for y in SIZE:
		for x in SIZE:
			var fx := float(x) / CELL
			var fy := float(y) / CELL
			var x0 := int(fx) % lattice_size
			var y0 := int(fy) % lattice_size
			var x1 := (x0 + 1) % lattice_size
			var y1 := (y0 + 1) % lattice_size
			var tx := fx - floorf(fx)
			var ty := fy - floorf(fy)
			var top := lerpf(lattice[y0 * lattice_size + x0], lattice[y0 * lattice_size + x1], tx)
			var bottom := lerpf(lattice[y1 * lattice_size + x0], lattice[y1 * lattice_size + x1], tx)
			var value := lerpf(top, bottom, ty)
			var color := dark.lerp(base, value)
			color = color.lightened(rng.randf_range(-contrast, contrast)) if rng.randf() < 0.5 \
					else color.darkened(rng.randf_range(0.0, contrast))
			if rng.randf() < speck_chance:
				color = speck
			image.set_pixel(x, y, color)
	return image


func _write(texture_name: String, image: Image) -> void:
	var path := OUTPUT_DIR + texture_name + ".png"
	var error := image.save_png(path)
	if error != OK:
		push_error("Failed to write %s: %s" % [path, error_string(error)])
	else:
		print("Wrote ", path)
