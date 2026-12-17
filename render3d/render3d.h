// Helpers for sokol_gfx fields V's bindings do not expose as writable.
static inline void velo3d_depth(sg_pipeline_desc* d, int compare, bool write) {
	d->depth.compare = (sg_compare_func)compare;
	d->depth.write_enabled = write;
}
// The offscreen scene target of PostProcess3D.
static inline void velo3d_scene_target(sg_pipeline_desc* d, int format, int samples) {
	d->color_count = 1;
	d->colors[0].pixel_format = (sg_pixel_format)format;
	d->depth.pixel_format = SG_PIXELFORMAT_DEPTH;
	d->sample_count = samples;
}
// A pass into a plain color texture: no depth, no anti-aliasing.
static inline void velo3d_color_target(sg_pipeline_desc* d, int format) {
	d->color_count = 1;
	d->colors[0].pixel_format = (sg_pixel_format)format;
	d->depth.pixel_format = SG_PIXELFORMAT_NONE;
	d->sample_count = 1;
}
// The shadow map pass renders into an rgba8 color target (depth packed into the channels) with a depth buffer.
static inline void velo3d_shadow_target(sg_pipeline_desc* d) {
	d->color_count = 1;
	d->colors[0].pixel_format = SG_PIXELFORMAT_RGBA8;
	d->depth.pixel_format = SG_PIXELFORMAT_DEPTH;
	d->sample_count = 1;
}
