// Retro (PS1-inspired) surface shader for world geometry.
//
// - Vertex snapping (PS1-style wobble) through the shared retro_vertex_snap
//   global (see retro.gdshaderinc and RenderProfile).
// - Box-projected world-space UVs: textures tile by world size, so greybox
//   blocks of any dimensions can share one material without UV authoring.
// - Nearest-neighbour texture filtering for crisp, low-resolution texels.
//
// For modelled things with their own UVs use retro_model instead.
shader_type spatial;
render_mode diffuse_lambert, specular_disabled;

#include "res://shaders/retro.gdshaderinc"

uniform sampler2D albedo_texture : source_color, filter_nearest_mipmap, repeat_enable;
uniform vec4 albedo_tint : source_color = vec4(1.0);
// World-space metres covered by one repetition of the texture.
uniform float meters_per_tile = 2.0;

varying vec3 world_position;
varying vec3 world_normal;

void vertex() {
	world_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	POSITION = retro_position(PROJECTION_MATRIX * MODELVIEW_MATRIX * vec4(VERTEX, 1.0), VIEWPORT_SIZE);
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
