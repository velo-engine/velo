module render3d

import sokol.gfx
import velo.core
import velo.model3d

// Outlines (MeshRenderer3D.outline_width, SkinnedModel3D.outline_width): the mesh is drawn a second time, made a little
// larger on the screen, in one color and only its far side. What sticks out around the mesh is the line. It needs no
// extra pass and is hidden behind other things as the mesh is.

// outline shader uniforms (vec4 slots)
const outline_color = 0 // rgb, w = the color space (see ColorSpace)
const outline_fog = 1 // rgb, w = density
const outline_eye = 2 // xyz
const outline_slots = 3

// outline_move: along the normal as the screen shows it, by as many pixels everywhere (OSLOT.xy = the line's width in
// clip space at w = 1, ONRM = the normal in the world, OPOS = the position). Then back by about the line's width, so thin
// and open parts (hair, cloth) do not show it through their surface.
const outline_move = '
	vec4 nc = vp * vec4(ONRM, 0.0);
	vec2 dir = (nc.xy * OPOS.w - OPOS.xy * nc.w) / OSLOT.xy;
	OPOS.xy += dir / max(length(dir), 1e-20) * OSLOT.xy * OPOS.w;
	OPOS.z = OPOS.w - (OPOS.w - OPOS.z) / (1.0 + OSLOT.y);'

// the color, shared by both languages (P = uniforms, W = world position)
const outline_body = '
	vec3 col = P[${outline_color}].rgb;
	float fog = 1.0 - exp(-P[${outline_fog}].w * length(P[${outline_eye}].xyz - W));
	col = mix(col, P[${outline_fog}].rgb, clamp(fog, 0.0, 1.0));
	if (P[${outline_color}].w > 0.5 && P[${outline_color}].w < 1.5) {
		col = to_display(col);
	}
'

fn outline_fs(lang Lang) string {
	if lang == .msl {
		return '#include <metal_stdlib>
using namespace metal;
struct params { float4 p[${outline_slots}]; };
struct fs_in {
	float3 world [[user(locn0)]];
};
${msl_glue(color_funcs)}
fragment float4 main0(fs_in in [[stage_in]], constant params& u [[buffer(0)]]) {
	float3 W = in.world;
${msl_glue(outline_body.replace('P[', 'u.p['))}
	return float4(col, 1.0);
}
'
	}
	return glsl_header(lang) + 'uniform vec4 fs_params[${outline_slots}];
in vec3 v_world;
layout(location = 0) out vec4 frag_color;
${color_funcs}
void main() {
	vec3 W = v_world;
${outline_body.replace('P[', 'fs_params[')}
	frag_color = vec4(col, 1.0);
}
'
}

// Outline — how a line looks.
struct Outline {
	width  f32 // pixels on a screen 1080 pixels high
	color  core.Color
	fog    bool
	culled bool // the mesh is drawn without its back faces
}

// is_mirrored: the matrix turns the sides of the triangles around (a negative scale).
fn is_mirrored(world core.Mat4) bool {
	m := world.m
	return core.vec3(m[0], m[1], m[2]).dot(core.vec3(m[4], m[5], m[6]).cross(core.vec3(m[8], m[9], m[10]))) < 0
}

// ensure_outline makes the shaders. False when the GPU cannot: no outlines then.
fn (mut g Gpu) ensure_outline() bool {
	if g.shd_outline.len > 0 || g.outline_failed {
		return !g.outline_failed
	}
	mut made := []gfx.Shader{}
	for kind in [MeshKind.plain, .skinned, .instanced] {
		made << make_shader(g.lang, mesh_vs(g.lang, kind, true), outline_fs(g.lang), kind.attrs(),
			kind.slots() + 1, outline_slots, 'velo3d-outline', []ShaderImage{}) or {
			eprintln('[render3d] ${err}')
			g.outline_failed = true
			return false
		}
	}
	g.shd_outline = made
	return true
}

// hull_of: the mesh that is drawn for the outline of `gm`, made from `m` on first use.
fn (mut g Gpu) hull_of(gm GpuMesh, m &model3d.MeshData) GpuMesh {
	if h := g.hulls[gm.vbuf.id] {
		return h
	}
	md := m.hull()
	h := upload_mesh(&md)
	g.hulls[gm.vbuf.id] = h
	return h
}

fn (mut r Renderer3D) draw_outline(hull GpuMesh, world core.Mat4, o Outline, skin []core.Mat4, copies Copies) {
	if hull.count == 0 || !r.gpu.ensure_outline() {
		return
	}
	skinned := hull.skinned && skin.len > 0
	many := copies.count > 1
	kind := mesh_kind(many, skinned)
	mirrored := is_mirrored(world)
	if mirrored && o.culled {
		return // only the inside of the mesh is drawn: there is nothing to put a line around
	}
	gfx.apply_pipeline(r.gpu.pipeline(10 + int(kind), .opaque, !mirrored))
	mut b := gfx.Bindings{}
	b.vertex_buffers[0] = hull.vbuf
	if many {
		b.vertex_buffers[1] = r.gpu.inst_buf
		b.vertex_buffer_offsets[1] = copies.offset
	}
	b.index_buffer = hull.ibuf
	gfx.apply_bindings(&b)
	slots := r.fill_vs(r.vp, world, kind, skin)
	high := 2 * o.width / 1080
	mut vs := unsafe { r.vs }
	vs[slots * 4] = high / r.aspect
	vs[slots * 4 + 1] = high
	gfx.apply_uniforms(.vs, 0, &gfx.Range{
		ptr:  r.vs.data
		size: uint((slots + 1) * 16)
	})
	c := r.rgba(o.color, 1)
	f := fs_fog * 4
	e := fs_camera * 4
	fs := [c[0], c[1], c[2], f32(int(r.space)), r.fs[f], r.fs[f + 1], r.fs[f + 2], if o.fog {
		r.fs[e + 3]
	} else {
		f32(0)
	}, r.fs[e], r.fs[e + 1], r.fs[e + 2], 0]!
	gfx.apply_uniforms(.fs, 0, &gfx.Range{
		ptr:  unsafe { &fs[0] }
		size: uint(fs.len * 4)
	})
	gfx.draw(0, hull.count, copies.count)
	r.draw_calls++
	r.triangles += hull.count / 3 * copies.count
}
