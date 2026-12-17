module render

import gg.render as ggr
import sokol.sapp

// Layers: the app draws a 3D world between the 2D world and the HUD when one is installed (see Renderer.hud_layer).
// gg's render context draws everything it recorded at once, so each layer is recorded into a context of its own:
// `ctx.r` is the one of the current layer, and everything (gg, its text, this module) draws into ctx.r.

fn (r &Renderer) new_layer_context(max_vertices int, max_commands int) &ggr.Context {
	return ggr.new_context(
		max_vertices: max_vertices
		max_commands: max_commands
		face_winding: .ccw
		// as gg's own context: it has to match the window, and gg's pipelines are used with this one
		sample_count: if r.ctx.config.sample_count > 0 { r.ctx.config.sample_count } else { 1 }
	)
}

// use_hud_layer: everything drawn from now on in this frame goes to the HUD layer.
pub fn (mut r Renderer) use_hud_layer() {
	if r.hud_ctx == unsafe { nil } {
		r.hud_ctx = r.new_layer_context(hud_max_vertices, hud_max_commands)
	}
	if r.ctx.r == r.hud_ctx {
		return
	}
	pip := r.ctx.r.current_pipeline()
	r.ctx.r = r.hud_ctx
	// the state gg.Context.begin sets
	r.hud_ctx.defaults()
	r.hud_ctx.matrix_mode_projection()
	r.hud_ctx.ortho(0.0, f32(sapp.width()), f32(sapp.height()), 0.0, -1.0, 1.0)
	r.hud_ctx.load_pipeline(pip)
}

// use_world_layer: back to the 2D world layer. Call it before gg's begin(), so every frame starts there.
pub fn (mut r Renderer) use_world_layer() {
	r.ctx.r = r.world_ctx
}

// flush_text uploads the glyphs rasterized this frame, the renderer's and gg's own. Call it once per frame, after
// everything is drawn and before the render pass (gg.Context.end opens it).
pub fn (mut r Renderer) flush_text() {
	r.glyphs.flush()
	if r.ctx.font_inited {
		r.ctx.ft.flush()
	}
}

// draw_world_layer draws what was recorded into the 2D world layer this frame (inside a render pass).
pub fn (r &Renderer) draw_world_layer() {
	r.world_ctx.draw()
}

// draw_hud_layer draws what was recorded into the HUD layer this frame (inside a render pass).
pub fn (r &Renderer) draw_hud_layer() {
	if r.hud_ctx != unsafe { nil } {
		r.hud_ctx.draw()
	}
}
