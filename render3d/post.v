module render3d

import sokol.gfx
import velo.core

// PostProcess3D — finishes the picture of the 3D world: with an active one in the scene, the world is drawn into a
// texture first (in high dynamic range where the GPU can, with the window's anti-aliasing) and a last shader
// grades it: bloom, exposure, tone mapping, contrast, saturation, tint and a vignette. The HUD is drawn afterwards and
// stays untouched. Without this component nothing changes and nothing is paid for it.
//
//   node Post { PostProcess3D { exposure = 1.1  saturation = 1.15  vignette = 0.35 } }
pub struct PostProcess3D {
	core.Component
pub mut:
	exposure f32 = 1 // brightness before tone mapping
	// How light brighter than white fits the screen. soft: only the bright end bends, the rest keeps its colors;
	// aces: the film look, more contrast everywhere; none: cut off.
	tonemap         string     = 'soft' @['choices: none|soft|aces']
	contrast        f32        = 1
	saturation      f32        = 1          // 0 = gray
	tint            core.Color = core.white // multiplies the picture
	vignette        f32 // 0..1: how much of vignette_color the corners get
	vignette_radius f32        = 0.45 // where it starts: 0 = the middle of the screen, 1 = the corners
	vignette_color  core.Color = core.rgba(0, 0, 0, 255)
	// Bright things glow into their surroundings.
	bloom           f32 // how strong the glow is, 0 = off
	bloom_threshold f32 = 0.9 // what glows: 1 = the white of the screen, light can be brighter than that
	bloom_spread    f32 = 0.7 // 0..1: from a tight glow to a wide one
}

// post shader uniforms (vec4 slots)
const post_grade = 0 // x exposure, y contrast, z saturation, w tone mapping (0 none, 1 soft, 2 aces)
const post_tint = 1 // rgb, w = vignette strength
const post_vignette = 2 // rgb, w = vignette radius
const post_space = 3 // x: what C is (see ColorSpace), y: how much of the bloom to add
const post_slots = 4

// the grading, shared by both languages (P = uniforms, C = the scene's color, premultiplied; UV = 0..1 on screen,
// TEX_BLOOM samples the glow)
const post_body = '
		float space = P[${post_space}].x;
		bool light = space > 0.5;
		vec3 col = max(C.rgb, vec3(0.0));
		if (P[${post_space}].y > 0.0) {
			col += TEX_BLOOM(UV).rgb * P[${post_space}].y;
		}
		if (light && space < 1.5) {
			// no half floats here: the picture and its glow came encoded
			col = to_linear(col);
		}
		col = col * P[${post_grade}].x * P[${post_tint}].rgb;
		float cover = 1.0;
		if (light && C.a > 0.001) {
			// the curves need the color itself, not the part of it that covers the pixel
			cover = min(C.a, 1.0);
			col /= cover;
		}
		if (P[${post_grade}].w > 1.5) {
			// the ACES curve (Narkowicz) works on amounts of light
			vec3 x = col;
			if (!light) {
				x = pow(col, vec3(2.2));
			}
			x = clamp(x * (2.51 * x + 0.03) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0);
			if (light) {
				col = to_display(x);
			} else {
				col = pow(x, vec3(1.0 / 2.2));
			}
		} else {
			if (light) {
				col = to_display(col);
			}
			if (P[${post_grade}].w > 0.5) {
				// straight up to 0.8, then bending toward 1
				vec3 over = max(col - vec3(0.8), vec3(0.0));
				col = min(col, vec3(0.8)) + 0.2 * (vec3(1.0) - exp(-over * 5.0));
			}
		}
		col *= cover;
		col = clamp(col, 0.0, 1.0);
		float luma = dot(col, vec3(0.2126, 0.7152, 0.0722));
		col = clamp(mix(vec3(luma), col, P[${post_grade}].z), 0.0, 1.0);
		// a power curve around the middle gray: black stays black, so an empty pixel stays empty
		col = min(0.5 * pow(col * 2.0, vec3(P[${post_grade}].y)), vec3(1.0));
		float corner = length(UV * 2.0 - 1.0) * 0.70710678;
		float vig = smoothstep(P[${post_vignette}].w, 1.0, corner) * P[${post_tint}].w;
		col = mix(col, P[${post_vignette}].rgb, vig);
		float alpha = mix(C.a, 1.0, vig);
'

fn post_fs(lang Lang) string {
	if lang == .msl {
		return '#include <metal_stdlib>
using namespace metal;
struct params { float4 p[${post_slots}]; };
${msl_glue(color_funcs)}
struct fs_in {
	float2 uv [[user(locn0)]];
	float4 color [[user(locn1)]];
};
fragment float4 main0(fs_in in [[stage_in]], constant params& u [[buffer(0)]], texture2d<float> tex [[texture(0)]], texture2d<float> btex [[texture(1)]], sampler smp [[sampler(0)]]) {
	float2 UV = in.uv;
	float4 C = tex.sample(smp, UV);
${msl_glue(post_body.replace('P[',
			'u.p[').replace('TEX_BLOOM(', 'btex.sample(smp, '))}
	return float4(col, alpha);
}
'
	}
	return glsl_header(lang) +
		'uniform vec4 fs_params[${post_slots}];
uniform sampler2D tex_smp;
uniform sampler2D bloom_smp;
in vec2 v_uv;
in vec4 v_color;
layout(location = 0) out vec4 frag_color;
${color_funcs}
void main() {
	vec2 UV = v_uv;
	vec4 C = texture(tex_smp, UV);
${post_body.replace('P[',
		'fs_params[').replace('TEX_BLOOM(', 'texture(bloom_smp, ')}
	frag_color = vec4(col, alpha);
}
'
}

// post_uniforms: the shader's numbers, kept inside the ranges it can handle.
fn (p &PostProcess3D) post_uniforms(space ColorSpace, bloom bool) []f32 {
	mode := match p.tonemap {
		'aces' { f32(2) }
		'none' { f32(0) }
		else { f32(1) }
	}
	t := light4(p.tint, 1, space != .display)
	v := color4(p.vignette_color, 1)
	return [at_least(p.exposure, 0), at_least(p.contrast, 0.01), at_least(p.saturation, 0), mode,
		t[0], t[1], t[2], between(p.vignette, 0, 1), v[0], v[1], v[2],
		between(p.vignette_radius, 0, 0.99), f32(int(space)), if bloom {
			at_least(p.bloom, 0)
		} else {
			f32(0)
		}, 0, 0]
}

fn at_least(v f32, lo f32) f32 {
	return if v < lo { lo } else { v }
}

fn between(v f32, lo f32, hi f32) f32 {
	return if v > hi { hi } else { at_least(v, lo) }
}

// SceneTarget — the offscreen picture of the 3D world: a (multisampled) color image, its depth, and the plain
// texture it resolves to.
struct SceneTarget {
mut:
	w       int
	h       int
	samples int
	format  gfx.PixelFormat
	color   gfx.Image // multisampled; the same as `img` without anti-aliasing
	img     gfx.Image // what the post shader samples
	depth   gfx.Image
	atts    gfx.Attachments
}

// ensure_post makes the post shader and a scene target of this size. False when the GPU cannot: the world is then
// drawn straight to the window, ungraded.
fn (mut g Gpu) ensure_post(w int, h int) bool {
	if g.post_failed {
		return false
	}
	if !g.post_ok {
		g.shd_post = make_shader(g.lang, billboard_vs(g.lang), post_fs(g.lang),
			['position', 'uv', 'color'], 4, post_slots, 'velo3d-post', [
				ShaderImage{'tex_smp', 0},
				ShaderImage{'bloom_smp', 0},
			]) or {
			eprintln('[render3d] ${err}')
			g.post_failed = true
			return false
		}
		g.post_ok = true
	}
	if g.scene.w == w && g.scene.h == h {
		return true
	}
	g.free_scene_target()
	half := gfx.query_pixelformat(.rgba16f)
	hdr := half.render && half.blend && half.filter
	window := gfx.query_desc().environment.defaults.sample_count
	// half floats keep light above white for the tone mapping; rgba8 is cut off at white
	tries := if hdr { [gfx.PixelFormat.rgba16f, .rgba8] } else { [gfx.PixelFormat.rgba8] }
	for format in tries {
		samples := if window > 1 && gfx.query_pixelformat(format).msaa { window } else { 1 }
		if t := make_scene_target(w, h, format, samples) {
			if t.format != g.scene.format || t.samples != g.scene.samples {
				g.drop_scene_pipelines()
			}
			g.scene = t
			return true
		}
	}
	eprintln('[render3d] no offscreen target for PostProcess3D, drawing without it')
	g.post_failed = true
	return false
}

fn make_scene_target(w int, h int, format gfx.PixelFormat, samples int) ?SceneTarget {
	img := scene_image(w, h, format, 1, c'velo3d-scene')
	color := if samples > 1 {
		scene_image(w, h, format, samples, c'velo3d-scene-msaa')
	} else {
		img
	}
	depth := scene_image(w, h, .depth, samples, c'velo3d-scene-depth')
	mut ad := gfx.AttachmentsDesc{}
	unsafe { vmemset(&ad, 0, int(sizeof(ad))) }
	ad.colors[0].image = color
	if samples > 1 {
		ad.resolves[0].image = img
	}
	ad.depth_stencil.image = depth
	ad.label = c'velo3d-scene-attachments'
	t := SceneTarget{
		w:       w
		h:       h
		samples: samples
		format:  format
		color:   color
		img:     img
		depth:   depth
		atts:    gfx.make_attachments(&ad)
	}
	if gfx.query_attachments_state(t.atts) != .valid {
		t.destroy()
		return none
	}
	return t
}

fn scene_image(w int, h int, format gfx.PixelFormat, samples int, label &char) gfx.Image {
	return gfx.make_image(&gfx.ImageDesc{
		render_target: true
		width:         w
		height:        h
		pixel_format:  format
		sample_count:  samples
		label:         label
	})
}

// color_attachments: a target of one color texture without depth.
fn color_attachments(img gfx.Image, label &char) gfx.Attachments {
	mut ad := gfx.AttachmentsDesc{}
	unsafe { vmemset(&ad, 0, int(sizeof(ad))) }
	ad.colors[0].image = img
	ad.label = label
	return gfx.make_attachments(&ad)
}

fn (t &SceneTarget) destroy() {
	gfx.destroy_attachments(t.atts)
	gfx.destroy_image(t.img)
	if t.samples > 1 {
		gfx.destroy_image(t.color)
	}
	gfx.destroy_image(t.depth)
}

// free_scene_target gives the memory back (the size changed, or the scene has no PostProcess3D any more). The format
// is remembered: the pipelines made for it stay good.
fn (mut g Gpu) free_scene_target() {
	g.free_bloom()
	if g.scene.w == 0 {
		return
	}
	g.scene.destroy()
	g.scene = SceneTarget{
		format:  g.scene.format
		samples: g.scene.samples
	}
}

// drop_scene_pipelines forgets the pipelines made for another target format.
fn (mut g Gpu) drop_scene_pipelines() {
	for key in g.pips.keys() {
		if key >= scene_pipeline {
			gfx.destroy_pipeline(g.pips[key])
			g.pips.delete(key)
		}
	}
}

// render_scene_target draws the world into the scene target, before the window's render pass.
fn (mut r Renderer3D) render_scene_target(scene &core.Scene, width int, height int) {
	r.post_on = false
	if r.post == unsafe { nil } || r.cam == unsafe { nil } {
		r.gpu.free_scene_target()
		return
	}
	if !r.gpu.init() || !r.gpu.ensure_post(width, height) {
		return
	}
	mut pass := gfx.Pass{}
	pass.attachments = r.gpu.scene.atts
	// empty pixels stay transparent: without clear_to_fog the 2D world behind shows through them
	pass.action.colors[0] = gfx.ColorAttachmentAction{
		load_action:  .clear
		store_action: if r.gpu.scene.samples > 1 { .dontcare } else { .store }
		clear_value:  gfx.Color{0, 0, 0, 0}
	}
	pass.action.depth = gfx.DepthAttachmentAction{
		load_action: .clear
		clear_value: 1
	}
	pass.label = c'velo3d-scene-pass'
	gfx.begin_pass(&pass)
	r.gpu.in_scene_pass = true
	r.draw_view(scene, ViewOptions{
		width:  width
		height: height
	})
	r.gpu.in_scene_pass = false
	gfx.end_pass()
	r.render_bloom()
	r.post_on = true
}

// screen_quad appends a quad that fills the target to the billboard buffer and returns its offset there.
fn (mut r Renderer3D) screen_quad() ?int {
	// the texture's first row is the bottom of the picture on OpenGL, its top on Metal
	top, bottom := if r.gpu.lang == .msl { f32(0), f32(1) } else { f32(1), f32(0) }
	white := pack_color(core.white)
	verts := [BVertex{-1, 1, 0, 0, top, white}, BVertex{-1, -1, 0, 0, bottom, white},
		BVertex{1, -1, 0, 1, bottom, white}, BVertex{1, 1, 0, 1, top, white}]
	if gfx.query_buffer_overflow(r.gpu.bb_vbuf) {
		return none
	}
	off := gfx.append_buffer(r.gpu.bb_vbuf, &gfx.Range{
		ptr:  verts.data
		size: uint(verts.len * int(sizeof(BVertex)))
	})
	if gfx.query_buffer_overflow(r.gpu.bb_vbuf) {
		return none
	}
	return off
}

// draw_screen fills the target with a shader over some textures. `quad` comes from screen_quad.
fn (mut r Renderer3D) draw_screen(pip gfx.Pipeline, imgs []gfx.Image, smp gfx.Sampler, quad int, fs &f32, fs_len int) {
	gfx.apply_pipeline(pip)
	mut b := gfx.Bindings{}
	b.vertex_buffers[0] = r.gpu.bb_vbuf
	b.vertex_buffer_offsets[0] = quad
	b.index_buffer = r.gpu.bb_ibuf
	for i, img in imgs {
		b.fs.images[i] = img
	}
	b.fs.samplers[0] = smp
	gfx.apply_bindings(&b)
	mvp := core.Mat4.identity()
	gfx.apply_uniforms(.vs, 0, &gfx.Range{
		ptr:  &mvp.m[0]
		size: 64
	})
	gfx.apply_uniforms(.fs, 0, &gfx.Range{
		ptr:  fs
		size: uint(fs_len * 4)
	})
	gfx.draw(0, 6, 1)
	r.draw_calls++
	r.triangles += 2
}

// draw_post puts the graded picture on the window.
fn (mut r Renderer3D) draw_post(width int, height int) {
	gfx.apply_viewport(0, 0, width, height, true)
	gfx.apply_scissor_rect(0, 0, width, height, true)
	quad := r.screen_quad() or { return }
	pip := r.gpu.pipeline(5, if r.clear_to_fog { Blend.opaque } else { Blend.alpha }, false)
	glow := if r.bloom_on { r.gpu.bloom[0].img } else { r.gpu.white }
	fs := r.post.post_uniforms(r.space, r.bloom_on)
	r.draw_screen(pip, [r.gpu.scene.img, glow], r.gpu.smp_clamp, quad, fs.data, fs.len)
}
