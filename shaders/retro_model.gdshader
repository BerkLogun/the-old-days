// Retro (PS1/PS2-inspired) surface shader for modelled things: props,
// characters, items, anything with authored UVs (Blender assets).
//
// - Uses the mesh's own UVs, with nearest-neighbour filtering for crisp,
//   low-resolution texels. Without a texture it is a flat colour.
// - Lambert diffuse, no specular highlights (the look of the era).
// - Vertex snapping through the shared retro_vertex_snap global.
// Glowing or see-through effects (ember, flame, smoke) use unshaded
// StandardMaterial3Ds instead.
//
// For large world geometry without authored UVs use retro_world instead.
shader_type spatial;
render_mode diffuse_lambert, specular_disabled;

#include "res://shaders/retro.gdshaderinc"

uniform sampler2D albedo_texture : source_color, hint_default_white, filter_nearest_mipmap, repeat_enable;
uniform vec4 albedo_color : source_color = vec4(1.0);

void vertex() {
	POSITION = retro_position(PROJECTION_MATRIX * MODELVIEW_MATRIX * vec4(VERTEX, 1.0), VIEWPORT_SIZE);
}

void fragment() {
	ALBEDO = texture(albedo_texture, UV).rgb * albedo_color.rgb;
}
