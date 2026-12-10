class_name VoiceMicIcon
## The "talking" microphone shown beside a remote player's name plate
## (Player.set_voice_indicator). Pixel art drawn from a small mask in the
## name plate's colours: cream fill, dark outline around every filled pixel,
## so it reads like the plate's outlined text. Built once and shared.

## Name plate colours (player.tscn NamePlate: modulate, outline_modulate).
const FILL := Color(1.0, 0.95, 0.8)
const OUTLINE := Color(0.1, 0.08, 0.06)
## The filled pixels ("#"); the outline is added around them. A microphone
## head, the U of its holder, the stand and its foot.
const MASK: Array[String] = [
	"....###....",
	"...#####...",
	"...#####...",
	"...#####...",
	".#.#####.#.",
	".#.#####.#.",
	".#..###..#.",
	"..#.....#..",
	"...#####...",
	".....#.....",
	".....#.....",
	"...#####...",
]

static var _texture: ImageTexture


## The icon (MASK plus a one-pixel outline on every side).
static func get_texture() -> ImageTexture:
	if _texture == null:
		_texture = ImageTexture.create_from_image(make_image())
	return _texture


static func make_image() -> Image:
	var width := MASK[0].length() + 2
	var height := MASK.size() + 2
	var image := Image.create_empty(width, height, false, Image.FORMAT_RGBA8)
	image.fill(Color(0, 0, 0, 0))
	for y in MASK.size():
		for x in MASK[y].length():
			if MASK[y][x] != "#":
				continue
			for oy in range(-1, 2):
				for ox in range(-1, 2):
					if not _filled(x + ox, y + oy):
						image.set_pixel(x + ox + 1, y + oy + 1, OUTLINE)
			image.set_pixel(x + 1, y + 1, FILL)
	return image


static func _filled(x: int, y: int) -> bool:
	return y >= 0 and y < MASK.size() and x >= 0 and x < MASK[y].length() and MASK[y][x] == "#"
