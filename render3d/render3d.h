// Helpers for sokol_gfx fields V's bindings do not expose as writable.
static inline void velo3d_depth(sg_pipeline_desc* d, int compare, bool write) {
	d->depth.compare = (sg_compare_func)compare;
	d->depth.write_enabled = write;
}
// The shadow map pass renders into an rgba8 color target (depth packed into the channels) with a depth buffer.
static inline void velo3d_shadow_target(sg_pipeline_desc* d) {
	d->color_count = 1;
	d->colors[0].pixel_format = SG_PIXELFORMAT_RGBA8;
	d->depth.pixel_format = SG_PIXELFORMAT_DEPTH;
	d->sample_count = 1;
}
