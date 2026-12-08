class_name RenderProfile
extends Resource
## How the game looks on screen: resolution, colour depth, dithering and
## vertex wobble, in one place. Main applies it (see Main.render_profile);
## a graphics menu or a "clean" mode can swap or edit it later.
##
## Surfaces get the look from the retro shaders (shaders/retro_world for level
## geometry, shaders/retro_model for modelled things); this profile only sets
## what is shared by all of them and the final screen pass.

## Vertical resolution the 3D view aims for. The real value is the window
## height divided by the nearest whole-number scale, so pixels stay square.
@export_range(120, 1080) var vertical_resolution := 240
## Colour levels per channel on screen. 32 is like the PS1's 15-bit colour;
## 256 is full 24-bit colour.
@export_range(2, 256) var color_levels := 32.0
## Ordered dithering that hides the colour banding. 0 = off, 1 = full.
@export_range(0.0, 1.0) var dither_strength := 1.0
## PS1-style vertex wobble: the vertical resolution of the grid vertices snap
## to. Lower = wobblier, 0 = off (on large greybox faces it makes textures
## swim visibly while moving).
@export_range(0, 1080) var vertex_snap := 0.0


## How much to shrink a 3D view [param height] pixels tall: a whole number,
## so the low-resolution pixels stay square.
func shrink_for(height: float) -> int:
	return maxi(1, roundi(height / vertical_resolution))
