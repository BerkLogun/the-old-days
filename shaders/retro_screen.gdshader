// Screen-space retro pass applied to the low-resolution 3D view.
//
// Reduces colour precision (PS1-style 15-bit colour by default) and hides the
// banding with an ordered 4x4 Bayer dither. The dither pattern is computed in
// the low-resolution texel grid, so each dither cell matches one game pixel.
shader_type canvas_item;

// Colour levels per channel. 32 approximates the PS1's 5 bits per channel.
uniform float color_levels = 32.0;
// 0 disables dithering, 1 is full strength.
uniform float dither_strength : hint_range(0.0, 1.0) = 1.0;

const float BAYER_4X4[16] = float[16](
	0.0, 8.0, 2.0, 10.0,
	12.0, 4.0, 14.0, 6.0,
	3.0, 11.0, 1.0, 9.0,
	15.0, 7.0, 13.0, 5.0
);

void fragment() {
	vec4 color = texture(TEXTURE, UV);
	ivec2 texel = ivec2(floor(UV / TEXTURE_PIXEL_SIZE));
	float threshold = BAYER_4X4[(texel.y % 4) * 4 + (texel.x % 4)] / 16.0 - 0.5;
	vec3 dithered = color.rgb + threshold * dither_strength / color_levels;
	COLOR = vec4(floor(dithered * color_levels + 0.5) / color_levels, 1.0);
}
