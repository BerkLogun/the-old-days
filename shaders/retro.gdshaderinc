// Shared by the retro (PS1/PS2-inspired) surface shaders. Include it in a
// spatial shader and call retro_position() from vertex():
//
//   #include "res://shaders/retro.gdshaderinc"
//   void vertex() { POSITION = retro_position(PROJECTION_MATRIX * MODELVIEW_MATRIX * vec4(VERTEX, 1.0), VIEWPORT_SIZE); }
//
// Global settings (Project Settings > Shader Globals; set at runtime from the
// RenderProfile by Main):
//   retro_vertex_snap  vertical resolution of the vertex snapping grid;
//                      lower = wobblier, 0 = off.

global uniform float retro_vertex_snap;

// Clip-space position snapped to a coarse virtual screen grid (PS1-style
// wobble), or unchanged when snapping is off. Vertices behind the camera
// (w <= 0) are left alone: snapping them makes large polygons that cross
// the camera plane jump wildly.
vec4 retro_position(vec4 clip, vec2 viewport_size) {
	if (retro_vertex_snap > 0.0 && clip.w > 0.0) {
		vec2 grid = vec2(retro_vertex_snap * viewport_size.x / viewport_size.y, retro_vertex_snap) * 0.5;
		clip.xy = round(clip.xy / clip.w * grid) / grid * clip.w;
	}
	return clip;
}
