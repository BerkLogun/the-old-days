// Screen-space retro pass applied to the low-resolution 3D view.
//
// Reduces colour precision (PS1-style 15-bit colour by default) and hides the
// banding with an ordered 4x4 Bayer dither. The dither pattern is computed in
// the low-resolution texel grid, so each dither cell matches one game pixel.
//
// Also draws how the local player feels (Intoxication, set by Player through
// global parameters, both 0 when sober so nothing changes):
//   screen_dizziness  0..1: the picture wobbles and doubles (drink)
//   screen_head_rush  0..1: the edges darken and colour drains a little (smoke)
shader_type canvas_item;

// Colour levels per channel. 32 approximates the PS1's 5 bits per channel.
uniform float color_levels = 32.0;
// 0 disables dithering, 1 is full strength.
uniform float dither_strength : hint_range(0.0, 1.0) = 1.0;

global uniform float screen_dizziness;
global uniform float screen_head_rush;

// At full dizziness: how far the picture wobbles and how far apart the
// double image is (fractions of the screen), and how strong the double is.
const float WOBBLE = 0.006;
const float DOUBLE_OFFSET = 0.014;
const float DOUBLE_STRENGTH = 0.45;
// At full head rush: how dark the edges get and how much colour drains.
const float RUSH_DARKEN = 0.6;
const float RUSH_DESATURATE = 0.35;

const float BAYER_4X4[16] = float[16](
	0.0, 8.0, 2.0, 10.0,
	12.0, 4.0, 14.0, 6.0,
	3.0, 11.0, 1.0, 9.0,
	15.0, 7.0, 13.0, 5.0
);

void fragment() {
	float dizzy = clamp(screen_dizziness, 0.0, 1.0);
	float rush = clamp(screen_head_rush, 0.0, 1.0);
	vec2 uv = UV;
	vec4 color;
	if (dizzy > 0.0) {
		uv += dizzy * WOBBLE * vec2(sin(TIME * 1.7 + UV.y * 9.0), cos(TIME * 1.3 + UV.x * 7.0));
		vec2 apart = dizzy * DOUBLE_OFFSET * vec2(sin(TIME * 0.8), 0.4 * cos(TIME * 0.55));
		color = mix(texture(TEXTURE, uv), texture(TEXTURE, uv + apart), DOUBLE_STRENGTH * dizzy);
	} else {
		color = texture(TEXTURE, uv);
	}
	float darken = clamp(rush * RUSH_DARKEN + dizzy * 0.2, 0.0, 0.85);
	if (darken > 0.0) {
		float from_centre = length((UV - 0.5) * vec2(1.0, 0.75));
		color.rgb *= 1.0 - darken * smoothstep(0.2, 0.65, from_centre);
		float grey = dot(color.rgb, vec3(0.299, 0.587, 0.114));
		color.rgb = mix(color.rgb, vec3(grey), rush * RUSH_DESATURATE);
	}
	ivec2 texel = ivec2(floor(UV / TEXTURE_PIXEL_SIZE));
	float threshold = BAYER_4X4[(texel.y % 4) * 4 + (texel.x % 4)] / 16.0 - 0.5;
	vec3 dithered = color.rgb + threshold * dither_strength / color_levels;
	COLOR = vec4(floor(dithered * color_levels + 0.5) / color_levels, 1.0);
}
