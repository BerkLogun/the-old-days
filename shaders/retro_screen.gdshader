// Screen-space retro pass applied to the low-resolution 3D view.
//
// Reduces colour precision (PS1-style 15-bit colour by default) and hides the
// banding with an ordered 4x4 Bayer dither. The dither pattern is computed in
// the low-resolution texel grid, so each dither cell matches one game pixel.
//
// Also draws how the local player feels (Intoxication, set by Player through
// global parameters, both 0 when sober so nothing changes). Neither has a
// ceiling: 1 is "properly drunk" / a strong head rush, and every level past
// it adds more, into the absurd.
//   screen_dizziness  the picture wobbles and doubles (drink); past 1 it
//                     triples, swims in colour, turns and breathes in and out
//   screen_head_rush  the edges darken and colour drains (smoke); past 1 the
//                     dark closes in and pulses
shader_type canvas_item;

// Colour levels per channel. 32 approximates the PS1's 5 bits per channel.
uniform float color_levels = 32.0;
// 0 disables dithering, 1 is full strength.
uniform float dither_strength : hint_range(0.0, 1.0) = 1.0;

global uniform float screen_dizziness;
global uniform float screen_head_rush;

// At dizziness 1: how far the picture wobbles and how far apart the double
// image is (fractions of the screen), and how strong the double is.
const float WOBBLE = 0.009;
const float DOUBLE_OFFSET = 0.02;
const float DOUBLE_STRENGTH = 0.5;
// Per level past 1: turn (radians), zoom, hue swim (turns of the colour wheel).
const float TURN = 0.035;
const float ZOOM = 0.04;
const float HUE = 0.12;
// At head rush 1: how dark the edges get and how much colour drains.
const float RUSH_DARKEN = 0.65;
const float RUSH_DESATURATE = 0.4;

const float BAYER_4X4[16] = float[16](
	0.0, 8.0, 2.0, 10.0,
	12.0, 4.0, 14.0, 6.0,
	3.0, 11.0, 1.0, 9.0,
	15.0, 7.0, 13.0, 5.0
);

vec3 hue_shift(vec3 color, float turns) {
	// Rotation about the grey axis.
	float angle = turns * 6.2831853;
	vec3 k = vec3(0.57735);
	float c = cos(angle);
	return color * c + cross(k, color) * sin(angle) + k * dot(k, color) * (1.0 - c);
}

void fragment() {
	float dizzy = max(screen_dizziness, 0.0);
	float rush = max(screen_head_rush, 0.0);
	float beyond = max(dizzy - 1.0, 0.0);
	vec2 uv = UV;
	vec4 color;
	if (dizzy > 0.0) {
		// Past 1: the picture turns and breathes around the centre.
		if (beyond > 0.0) {
			vec2 from_centre = uv - 0.5;
			float turn = TURN * beyond * sin(TIME * 0.45);
			float zoom = 1.0 + ZOOM * beyond * sin(TIME * 0.8 + 1.3);
			from_centre = mat2(vec2(cos(turn), sin(turn)), vec2(-sin(turn), cos(turn))) * from_centre / zoom;
			uv = from_centre + 0.5;
		}
		float speed = 1.0 + 0.3 * beyond;
		uv += dizzy * WOBBLE * vec2(sin(TIME * 1.7 * speed + uv.y * 9.0), cos(TIME * 1.3 * speed + uv.x * 7.0));
		vec2 apart = dizzy * DOUBLE_OFFSET * vec2(sin(TIME * 0.8 * speed), 0.4 * cos(TIME * 0.55 * speed));
		float strength = min(DOUBLE_STRENGTH * dizzy, 0.5);
		color = mix(texture(TEXTURE, uv), texture(TEXTURE, uv + apart), strength);
		if (beyond > 0.0) {
			// A third image, the other way.
			color = mix(color, texture(TEXTURE, uv - apart * 1.3), min(0.3 * beyond, 0.33));
			color.rgb = hue_shift(color.rgb, HUE * beyond * sin(TIME * 0.35));
			color.rgb = mix(color.rgb, color.rgb * color.rgb * 1.6, min(0.15 * beyond, 0.5));
		}
	} else {
		color = texture(TEXTURE, uv);
	}
	float pulse = 1.0 + 0.25 * max(rush - 1.0, 0.0) * sin(TIME * 3.0);
	float darken = clamp((rush * RUSH_DARKEN + dizzy * 0.15) * pulse, 0.0, 0.95);
	if (darken > 0.0) {
		float from_centre = length((UV - 0.5) * vec2(1.0, 0.75));
		float inner = max(0.2 - 0.04 * max(rush - 1.0, 0.0), 0.02);
		color.rgb *= 1.0 - darken * smoothstep(inner, inner + 0.45, from_centre);
		float grey = dot(color.rgb, vec3(0.299, 0.587, 0.114));
		color.rgb = mix(color.rgb, vec3(grey), min(rush * RUSH_DESATURATE, 0.9));
	}
	ivec2 texel = ivec2(floor(UV / TEXTURE_PIXEL_SIZE));
	float threshold = BAYER_4X4[(texel.y % 4) * 4 + (texel.x % 4)] / 16.0 - 0.5;
	vec3 dithered = clamp(color.rgb, 0.0, 1.0) + threshold * dither_strength / color_levels;
	COLOR = vec4(floor(dithered * color_levels + 0.5) / color_levels, 1.0);
}
