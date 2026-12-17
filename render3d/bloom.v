module render3d

import math
import sokol.gfx

// Bloom: what is brighter than a threshold glows into its surroundings (PostProcess3D.bloom). The bright part of the
// picture goes down a chain of textures, each half as large as the one before, and back up, where every level is
// mixed with the blurred, larger glow of the level below. The last shader of the picture adds the result.

// bloom shader uniforms (vec4 slots)
const bloom_step = 0 // xy one texel of the source, z what to do (see bloom_*), w the share of the level below
const bloom_cut = 1 // xy the brightness where the glow begins and where it is complete
const bloom_slots = 2

const bloom_bright = 0 // take the bright part, half the size
const bloom_down = 1 // half the size
const bloom_up = 2 // twice the size

const max_bloom_levels = 7

// the filters, shared by both languages (P = uniforms, UV = 0..1 on screen, TEX = the source)
const bloom_body = '
	vec2 px = P[${bloom_step}].xy;
	vec4 res;
	if (P[${bloom_step}].z > 1.5) {
		// a 3x3 tent: no blocks from the small texture
		vec3 s = TEX(UV).rgb * 4.0;
		s += (TEX(UV + vec2(px.x, 0.0)).rgb + TEX(UV - vec2(px.x, 0.0)).rgb) * 2.0;
		s += (TEX(UV + vec2(0.0, px.y)).rgb + TEX(UV - vec2(0.0, px.y)).rgb) * 2.0;
		s += TEX(UV + px).rgb + TEX(UV - px).rgb;
		s += TEX(UV + vec2(px.x, -px.y)).rgb + TEX(UV + vec2(-px.x, px.y)).rgb;
		res = vec4(s / 16.0, P[${bloom_step}].w);
	} else {
		vec3 a = TEX(UV).rgb;
		vec3 b = TEX(UV + px).rgb;
		vec3 c = TEX(UV - px).rgb;
		vec3 d = TEX(UV + vec2(px.x, -px.y)).rgb;
		vec3 e = TEX(UV + vec2(-px.x, px.y)).rgb;
		if (P[${bloom_step}].z > 0.5) {
			res = vec4((a * 4.0 + b + c + d + e) / 8.0, 1.0);
		} else {
			// half floats may hold infinite highlights; a single very bright pixel counts less, or it would flicker
			a = clamp(a, 0.0, 1000.0);
			b = clamp(b, 0.0, 1000.0);
			c = clamp(c, 0.0, 1000.0);
			d = clamp(d, 0.0, 1000.0);
			e = clamp(e, 0.0, 1000.0);
			float wa = 4.0 / (1.0 + max(a.r, max(a.g, a.b)));
			float wb = 1.0 / (1.0 + max(b.r, max(b.g, b.b)));
			float wc = 1.0 / (1.0 + max(c.r, max(c.g, c.b)));
			float wd = 1.0 / (1.0 + max(d.r, max(d.g, d.b)));
			float we = 1.0 / (1.0 + max(e.r, max(e.g, e.b)));
			vec3 s = (a * wa + b * wb + c * wc + d * wd + e * we) / (wa + wb + wc + wd + we);
			float top = max(s.r, max(s.g, s.b));
			// a thing over the threshold glows with all of its light, not only with what it has above
			res = vec4(s * smoothstep(P[${bloom_cut}].x, P[${bloom_cut}].y, top), 1.0);
		}
	}
'

fn bloom_fs(lang Lang) string {
	if lang == .msl {
		return '#include <metal_stdlib>
using namespace metal;
struct params { float4 p[${bloom_slots}]; };
struct fs_in {
	float2 uv [[user(locn0)]];
	float4 color [[user(locn1)]];
};
fragment float4 main0(fs_in in [[stage_in]], constant params& u [[buffer(0)]], texture2d<float> tex [[texture(0)]], sampler smp [[sampler(0)]]) {
	float2 UV = in.uv;
${msl_glue(bloom_body.replace('P[',
			'u.p[').replace('TEX(', 'tex.sample(smp, '))}
	return res;
}
'
	}
	return glsl_header(lang) +
		'uniform vec4 fs_params[${bloom_slots}];
uniform sampler2D tex_smp;
in vec2 v_uv;
in vec4 v_color;
layout(location = 0) out vec4 frag_color;
void main() {
	vec2 UV = v_uv;
${bloom_body.replace('P[',
		'fs_params[').replace('TEX(', 'texture(tex_smp, ')}
	frag_color = res;
}
'
}

// BloomLevel — one texture of the chain.
struct BloomLevel {
	w    int
	h    int
	img  gfx.Image
	atts gfx.Attachments
}

// bloom_sizes: the sizes of the chain for a picture. The smallest level is about 10 pixels high whatever the
// resolution, so the glow covers the same part of the screen everywhere.
pub fn bloom_sizes(w int, h int) [][2]int {
	mut sizes := [][2]int{}
	mut lw, mut lh := w / 2, h / 2
	for sizes.len < max_bloom_levels && lw > 0 && lh > 0 && (sizes.len == 0 || lh >= 8) {
		sizes << [lw, lh]!
		lw /= 2
		lh /= 2
	}
	return sizes
}

// ensure_bloom makes the shader and the chain for the scene target. False when the GPU cannot: no glow then.
fn (mut g Gpu) ensure_bloom() bool {
	if g.bloom_failed {
		return false
	}
	if !g.bloom_ok {
		g.shd_bloom = make_shader(g.lang, billboard_vs(g.lang), bloom_fs(g.lang),
			['position', 'uv', 'color'], 4, bloom_slots, 'velo3d-bloom', [ShaderImage{'tex_smp', 0}]) or {
			eprintln('[render3d] ${err}')
			g.bloom_failed = true
			return false
		}
		g.bloom_ok = true
	}
	if g.bloom.len > 0 {
		return true // made for this scene target: free_scene_target drops both
	}
	for size in bloom_sizes(g.scene.w, g.scene.h) {
		img := scene_image(size[0], size[1], g.scene.format, 1, c'velo3d-bloom')
		mut ad := gfx.AttachmentsDesc{}
		unsafe { vmemset(&ad, 0, int(sizeof(ad))) }
		ad.colors[0].image = img
		ad.label = c'velo3d-bloom-attachments'
		atts := gfx.make_attachments(&ad)
		g.bloom << BloomLevel{size[0], size[1], img, atts}
		if gfx.query_attachments_state(atts) != .valid {
			g.free_bloom()
			eprintln('[render3d] no textures for PostProcess3D.bloom, drawing without it')
			g.bloom_failed = true
			return false
		}
	}
	return g.bloom.len > 0
}

fn (mut g Gpu) free_bloom() {
	for l in g.bloom {
		gfx.destroy_attachments(l.atts)
		gfx.destroy_image(l.img)
	}
	g.bloom.clear()
}

// bloom_range: where the glow begins and where it is complete, in the numbers the picture is made of. A range around
// the threshold, so nothing pops when it gets a little brighter.
fn (p &PostProcess3D) bloom_range(space ColorSpace, half_floats bool) (f32, f32) {
	mut t := at_least(p.bloom_threshold, 0)
	if !half_floats && t > 0.85 {
		t = 0.85 // rgba8 ends at white: a higher threshold would leave nothing
	}
	if space == .linear {
		t = to_linear(t)
	}
	return t * 0.8, at_least(t * 1.2, 0.001)
}

// render_bloom blurs the bright part of the scene target into bloom[0].
fn (mut r Renderer3D) render_bloom() {
	r.bloom_on = false
	if r.post.bloom <= 0 {
		r.gpu.free_bloom()
		return
	}
	if !r.gpu.ensure_bloom() {
		return
	}
	quad := r.screen_quad() or { return }
	levels := r.gpu.bloom
	from_light, to_light := r.post.bloom_range(r.space, r.gpu.scene.format == .rgba16f)
	mut src, mut sw, mut sh := r.gpu.scene.img, r.gpu.scene.w, r.gpu.scene.h
	for i, l in levels {
		what := if i == 0 { bloom_bright } else { bloom_down }
		r.bloom_pass(l, src, [f32(1) / sw, f32(1) / sh, what, 0, from_light, to_light, 0, 0]!, .opaque, quad)
		src, sw, sh = l.img, l.w, l.h
	}
	spread := between(r.post.bloom_spread, 0, 0.95)
	for i := levels.len - 2; i >= 0; i-- {
		from := levels[i + 1]
		r.bloom_pass(levels[i], from.img, [f32(1) / from.w, f32(1) / from.h, bloom_up, spread,
			0, 0, 0, 0]!, .alpha, quad)
	}
	r.bloom_on = true
}

fn (mut r Renderer3D) bloom_pass(to BloomLevel, src gfx.Image, fs [8]f32, blend Blend, quad int) {
	mut pass := gfx.Pass{}
	pass.attachments = to.atts
	pass.action.colors[0] = gfx.ColorAttachmentAction{
		load_action:  if blend == .opaque { .dontcare } else { .load }
		store_action: .store
	}
	pass.label = c'velo3d-bloom-pass'
	gfx.begin_pass(&pass)
	r.draw_screen(r.gpu.pipeline(8, blend, false), [src], quad, &fs[0], fs.len)
	gfx.end_pass()
}
