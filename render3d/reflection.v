module render3d

import sokol.gfx
import velo.core

// Reflections of the sky (Skybox3D.reflections): PBR meshes mirror the skybox, the rougher the blurrier. The sky is
// blurred once into an atlas for five roughness values, when its image changes, and the mesh shader mixes the two
// nearest ones. The atlas keeps screen colors, like every texture.
//
// The upper half (v 0 .. 0.5) holds the sharp sky, then come four strips for roughness 0.25, 0.5, 0.75 and 1. All are
// equirectangular as the sky itself.
const sky_atlas_size = 512
// The strips are blurred from a small copy of the sky: 64 samples of the sharp one would miss most of its clouds.
const sky_small_w = 128
const sky_small_h = 64

// sky_map_funcs: directions <-> places in an equirectangular image, as model3d.sphere has them.
const sky_map_funcs = '
vec3 sky_dir(vec2 e) {
	float phi = e.y * 3.14159265;
	float th = e.x * 6.2831853;
	return vec3(sin(phi) * sin(th), cos(phi), sin(phi) * cos(th));
}

vec2 sky_uv(vec3 d) {
	// straight up and down have no angle: any will do, but not 0/0
	float th = ATAN2(d.x, abs(d.z) < 0.00001 ? 0.00001 : d.z);
	return vec2(fract(th / 6.2831853), acos(clamp(d.y, -1.0, 1.0)) / 3.14159265);
}

// sky_place: where the atlas holds the sky of a level (0 = sharp .. 4 = roughness 1). Half a texel stays free at the
// edges of a strip, or its neighbor would shine through.
vec2 sky_place(vec2 e, float level) {
	float size = level < 0.5 ? 0.5 : 0.125;
	float start = level < 0.5 ? 0.0 : 0.375 + level * 0.125;
	float pad = 0.5 / ${sky_atlas_size}.0;
	return vec2(e.x, start + clamp(e.y * size, pad, size - pad));
}
'

// the blur, shared by both languages (UV = 0..1 in the target, MAKE_SMALL = 1 while the small copy is
// made, TEX = the sky, SMALL = its small copy)
const sky_blur_body = '
	float level = MAKE_SMALL > 0.5 || UV.y < 0.5 ? 0.0 : floor((UV.y - 0.5) * 8.0) + 1.0;
	vec3 sum = vec3(0.0);
	if (MAKE_SMALL > 0.5) {
		for (int i = 0; i < 16; i++) {
			float ix = floor(mod(float(i), 4.0));
			float iy = floor(float(i) / 4.0);
			vec2 at = UV + (vec2(ix, iy) - 1.5) * 0.25 / vec2(${sky_small_w}.0, ${sky_small_h}.0);
			sum += to_linear(TEX(at).rgb) / 16.0;
		}
	} else if (level < 0.5) {
		sum = to_linear(TEX(vec2(UV.x, UV.y * 2.0)).rgb);
	} else {
		vec3 n = sky_dir(vec2(UV.x, fract((UV.y - 0.5) * 8.0)));
		vec3 side = normalize(cross(abs(n.y) < 0.99 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0), n));
		vec3 up = cross(n, side);
		float a = level * 0.25;
		a = a * a;
		float total = 0.0;
		// the directions a surface of this roughness mirrors (GGX), on a spiral
		for (int i = 0; i < 64; i++) {
			float x = (float(i) + 0.5) / 64.0;
			float turn = float(i) * 2.39996323;
			float ct = sqrt((1.0 - x) / (1.0 + (a * a - 1.0) * x));
			float st = sqrt(max(1.0 - ct * ct, 0.0));
			vec3 h = side * (st * cos(turn)) + up * (st * sin(turn)) + n * ct;
			float share = 2.0 * ct * ct - 1.0;
			if (share > 0.0) {
				sum += to_linear(SMALL(sky_uv(h * (2.0 * ct) - n)).rgb) * share;
				total += share;
			}
		}
		sum /= total;
	}
	vec4 res = vec4(to_display(sum), 1.0);
'

fn sky_blur_fs(lang Lang) string {
	if lang == .msl {
		return '#include <metal_stdlib>
using namespace metal;
struct params { float4 p[1]; };
struct fs_in {
	float2 uv [[user(locn0)]];
	float4 color [[user(locn1)]];
};
${msl_glue(color_funcs + sky_map_funcs)}
fragment float4 main0(fs_in in [[stage_in]], constant params& u [[buffer(0)]], texture2d<float> tex [[texture(0)]], texture2d<float> small [[texture(1)]], sampler smp [[sampler(0)]]) {
	float2 UV = in.uv;
${msl_glue(sky_blur_body.replace('TEX(',
			'tex.sample(smp, ').replace('SMALL(', 'small.sample(smp, ').replace('MAKE_SMALL',
			'u.p[0].x').replace('mod(', 'fmod('))}
	return res;
}
'
	}
	return glsl_header(lang) +
		'uniform vec4 fs_params[1];
uniform sampler2D tex_smp;
uniform sampler2D small_smp;
in vec2 v_uv;
in vec4 v_color;
layout(location = 0) out vec4 frag_color;
${color_funcs}
${sky_map_funcs.replace('ATAN2(',
		'atan(')}
void main() {
	vec2 UV = v_uv;
${sky_blur_body.replace('TEX(',
		'texture(tex_smp, ').replace('SMALL(', 'texture(small_smp, ').replace('MAKE_SMALL', 'fs_params[0].x')}
	frag_color = res;
}
'
}

// SkyMap — the atlas, and the sky image it was made from.
struct SkyMap {
mut:
	img        gfx.Image
	atts       gfx.Attachments
	small      gfx.Image
	small_atts gfx.Attachments
	source     u32 // the id of that image, 0 = none yet
}

// ensure_sky_map makes the shader and the atlas. False when the GPU cannot: no reflections then.
fn (mut g Gpu) ensure_sky_map() bool {
	if g.sky_map_ok || g.sky_map_failed {
		return g.sky_map_ok
	}
	g.shd_sky_blur = make_shader(g.lang, billboard_vs(g.lang), sky_blur_fs(g.lang),
		['position', 'uv', 'color'], 4, 1, 'velo3d-sky-blur', [
			ShaderImage{'tex_smp', 0},
			ShaderImage{'small_smp', 0},
		]) or {
		eprintln('[render3d] ${err}')
		g.sky_map_failed = true
		return false
	}
	g.sky_map.img = scene_image(sky_atlas_size, sky_atlas_size, .rgba8, 1, c'velo3d-sky-atlas')
	g.sky_map.atts = color_attachments(g.sky_map.img, c'velo3d-sky-atlas-attachments')
	g.sky_map.small = scene_image(sky_small_w, sky_small_h, .rgba8, 1, c'velo3d-sky-small')
	g.sky_map.small_atts = color_attachments(g.sky_map.small, c'velo3d-sky-small-attachments')
	if gfx.query_attachments_state(g.sky_map.atts) != .valid
		|| gfx.query_attachments_state(g.sky_map.small_atts) != .valid {
		eprintln('[render3d] no texture for Skybox3D.reflections, drawing without them')
		g.sky_map_failed = true
		return false
	}
	g.sky_map_ok = true
	return true
}

// render_sky_map blurs the sky for the reflections, when it is not the one in the atlas already.
fn (mut r Renderer3D) render_sky_map() {
	r.reflect_on = false
	if r.sky == unsafe { nil } || r.sky.reflections <= 0 {
		return
	}
	if !r.gpu.init() || !r.gpu.ensure_sky_map() {
		return
	}
	img := r.sky_image(r.lights.sun.direction.normalized().neg())
	if r.gpu.sky_map.source != img.id {
		quad := r.screen_quad() or { return }
		r.sky_pass(r.gpu.sky_map.small_atts, img, r.gpu.white, 1, quad)
		r.sky_pass(r.gpu.sky_map.atts, img, r.gpu.sky_map.small, 0, quad)
		r.gpu.sky_map.source = img.id
	}
	r.reflect_on = true
}

fn (mut r Renderer3D) sky_pass(to gfx.Attachments, sky gfx.Image, small gfx.Image, make_small f32, quad int) {
	mut pass := gfx.Pass{}
	pass.attachments = to
	pass.action.colors[0] = gfx.ColorAttachmentAction{
		load_action:  .dontcare
		store_action: .store
	}
	pass.label = c'velo3d-sky-blur-pass'
	gfx.begin_pass(&pass)
	fs := [make_small, 0, 0, 0]!
	r.draw_screen(r.gpu.pipeline(9, .opaque, false), [sky, small], r.gpu.smp, quad, unsafe { &fs[0] },
		fs.len)
	gfx.end_pass()
}

// sky_image: the picture of the Skybox3D, its texture or the painted sky.
fn (mut r Renderer3D) sky_image(toward_sun core.Vec3) gfx.Image {
	mut sky := r.sky
	if img := r.texture_image(sky.texture) {
		return img
	}
	px, w, h := sky.procedural_pixels(toward_sun)
	return r.gpu.versioned_texture('sky:${voidptr(sky)}', sky.version, 1, px, w, h)
}
