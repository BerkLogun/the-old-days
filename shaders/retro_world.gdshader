// Retro (PS1-inspired) surface shader for world geometry.
//
// - Optional vertex snapping: clip-space positions are rounded to a coarse
//   virtual screen grid, giving PS1-style "wobbly" geometry. Controlled for
//   every material at once by the global shader uniform retro_vertex_snap
//   (Project Settings > Shader Globals). 0 = off (default: on large greybox
//   faces it makes textures visibly swim while moving).
// - Box-projected world-space UVs: textures tile by world size, so greybox
//   blocks of any dimensions can share one material without UV authoring.
// - Nearest-neighbour texture filtering for crisp, low-resolution texels.
shader_type spatial;
render_mode diffuse_lambert, specular_disabled;

uniform sampler2D albedo_texture : source_color, filter_nearest_mipmap, repeat_enable;
uniform vec4 albedo_tint : source_color = vec4(1.0);
// World-space metres covered by one repetition of the texture.
uniform float meters_per_tile = 2.0;
// Vertical resolution of the virtual snapping grid. Lower = wobblier, 0 = off.
global uniform float retro_vertex_snap;

varying vec3 world_position;
varying vec3 world_normal;

void vertex() {
	world_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);

	vec4 clip = PROJECTION_MATRIX * MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
	// Vertices behind the camera (w <= 0) are left alone; snapping them
	// produces wild jumps on large polygons that cross the camera plane.
	if (retro_vertex_snap > 0.0 && clip.w > 0.0) {
		vec2 grid = vec2(retro_vertex_snap * VIEWPORT_SIZE.x / VIEWPORT_SIZE.y, retro_vertex_snap) * 0.5;
		clip.xy = round(clip.xy / clip.w * grid) / grid * clip.w;
	}
	POSITION = clip;
}

void fragment() {
	// Pick the projection plane from the dominant axis of the surface normal.
	vec3 n = abs(world_normal);
	vec2 uv;
	if (n.y >= n.x && n.y >= n.z) {
		uv = world_position.xz;
	} else if (n.x >= n.z) {
		uv = vec2(world_position.z, -world_position.y);
	} else {
		uv = vec2(world_position.x, -world_position.y);
	}
	vec4 tex = texture(albedo_texture, uv / meters_per_tile);
	ALBEDO = tex.rgb * albedo_tint.rgb;
}
