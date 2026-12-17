module render3d

import sokol.gfx

// The 3D shaders, written out for each backend: GLSL 4.1 (desktop GL), GLSL ES 3.0 (Android, web) and Metal
// (macOS, iOS). Uniforms are arrays of vec4 so one layout works everywhere (see the slot constants below).
//
// mesh:      position, normal, uv (+ joints, weights when skinned) -> lit by a sun, a sky/ground ambient,
//            up to 4 point lights, rim light, emissive, fog. Skinned meshes blend up to 4 of max_bones bones.
//            Either cel-shaded (the default look) or PBR (Cook-Torrance GGX, metallic/roughness), with an optional
//            tangent-space normal map (the tangent frame comes from screen-space derivatives, so meshes need no
//            tangents) and the sun's shadow map.
// shadow:    the same vertex shader, a fragment shader that writes the depth packed into rgba8 (the shadow map).
// billboard: position, uv, color -> texture * color (particles, trails, blob shadows, glows).

pub const max_bones = 64
pub const max_point_lights = 4

// vertex shader uniforms (vec4 slots)
const vs_view_proj = 0 // 4 slots
const vs_model = 4 // 4 slots
const vs_bones = 8 // 3 slots per bone (rows of a 3x4 matrix)
const vs_static_slots = 8
const vs_inst_slots = 4 // only the view-projection
const vs_skinned_slots = 8 + 3 * max_bones

// fragment shader uniforms (vec4 slots)
const fs_sun_dir = 0 // xyz: toward the sun, w = the color space (see ColorSpace)
const fs_sun_color = 1 // rgb * intensity
const fs_sky = 2 // ambient from above
const fs_ground = 3 // ambient from below
const fs_tint = 4 // rgba base color
const fs_emissive = 5 // rgb, w = rim strength
const fs_camera = 6 // xyz camera position, w = fog density
const fs_fog = 7 // rgb fog color, w = 1 for unlit
const fs_uv = 8 // xy uv scale, zw uv offset
const fs_points = 9 // 2 slots per light: xyz position + range, rgb color * intensity
const fs_material = 9 + 2 * max_point_lights // x metallic, y roughness, z flags (see mat_*), w normal map strength
const fs_shadow = fs_material + 1 // x strength (0 = no shadows), y depth bias, z normal offset (world), w 1 / map size
const fs_shadow_vp = fs_shadow + 1 // 4 slots: world -> shadow map u, v, depth (0..1)
const fs_reflect = fs_shadow_vp + 4 // rgb what the reflected sky is multiplied by, w its turn around y (0..1)
const fs_slots = fs_reflect + 1

// fs_material flags
const mat_pbr = 1
const mat_normal_map = 2
const mat_mr_map = 4
const mat_receive = 8
const mat_splat = 16 // terrain: the base texture is a splat map, the normal-map slot a 2x2 atlas of 4 layers
const mat_reflect = 32 // mirrors the sky (see reflection.v)

enum Lang {
	glsl410
	glsl300es
	msl
}

fn backend_lang() ?Lang {
	return match gfx.query_backend() {
		.glcore33 { Lang.glsl410 }
		.gles3 { Lang.glsl300es }
		.metal_ios, .metal_macos, .metal_simulator { Lang.msl }
		else { none }
	}
}

fn glsl_header(lang Lang) string {
	return if lang == .glsl410 {
		'#version 410\n'
	} else {
		'#version 300 es\nprecision highp float;\nprecision highp int;\n'
	}
}

// MeshKind — where the mesh vertex shader finds the model matrix and the bones.
enum MeshKind {
	plain     // one mesh, its matrix in the uniforms
	skinned   // the same, and the bones
	instanced // many copies: the matrix and the tint come from the instance buffer (see Instance)
}

fn mesh_kind(many bool, skinned bool) MeshKind {
	return if many {
		MeshKind.instanced
	} else if skinned {
		MeshKind.skinned
	} else {
		MeshKind.plain
	}
}

fn (k MeshKind) slots() int {
	return match k {
		.plain { vs_static_slots }
		.skinned { vs_skinned_slots }
		.instanced { vs_inst_slots }
	}
}

fn (k MeshKind) attrs() []string {
	return match k {
		.instanced { ['position', 'normal', 'uv', 'i_row0', 'i_row1', 'i_row2', 'i_tint'] }
		else { ['position', 'normal', 'uv', 'joints', 'weights'] }
	}
}

// model_from_rows: the model matrix out of the instance's three rows (INST. = `in.` in Metal, nothing in GLSL).
const model_from_rows = '	mat4 model = mat4(vec4(INST.i_row0.x, INST.i_row1.x, INST.i_row2.x, 0.0), vec4(INST.i_row0.y, INST.i_row1.y, INST.i_row2.y, 0.0),
		vec4(INST.i_row0.z, INST.i_row1.z, INST.i_row2.z, 0.0), vec4(INST.i_row0.w, INST.i_row1.w, INST.i_row2.w, 1.0));
'

// mesh_vs: `outline` moves the surface outward on the screen (see outline.v), by what the last uniform slot says.
fn mesh_vs(lang Lang, kind MeshKind, outline bool) string {
	slots := kind.slots() + if outline { 1 } else { 0 }
	skinned := kind == .skinned
	inst := kind == .instanced
	if lang == .msl {
		extra_in := if inst {
			'	float4 i_row0 [[attribute(3)]];
	float4 i_row1 [[attribute(4)]];
	float4 i_row2 [[attribute(5)]];
	float4 i_tint [[attribute(6)]];'
		} else {
			'	float4 joints [[attribute(3)]];
	float4 weights [[attribute(4)]];'
		}
		extra_out := if inst { '	float4 tint [[user(locn3)]];' } else { '' }
		set_tint := if inst { '	o.tint = in.i_tint;' } else { '' }
		model := if inst {
			msl_glue(model_from_rows).replace('INST.', 'in.')
		} else {
			'	float4x4 model = float4x4(u.p[4], u.p[5], u.p[6], u.p[7]);'
		}
		skin := if skinned {
			'
	float4 r0 = float4(0.0), r1 = float4(0.0), r2 = float4(0.0);
	for (int i = 0; i < 4; i++) {
		int b = int(in.joints[i]) * 3 + ${vs_bones};
		float w = in.weights[i];
		r0 += u.p[b] * w; r1 += u.p[b + 1] * w; r2 += u.p[b + 2] * w;
	}
	float4 p4 = float4(in.position, 1.0);
	float4 n4 = float4(in.normal, 0.0);
	float3 pos = float3(dot(r0, p4), dot(r1, p4), dot(r2, p4));
	float3 nrm = float3(dot(r0, n4), dot(r1, n4), dot(r2, n4));
'
		} else {
			'
	float3 pos = in.position;
	float3 nrm = in.normal;
'
		}
		return '#include <metal_stdlib>
using namespace metal;
struct params { float4 p[${slots}]; };
struct vs_in {
	float3 position [[attribute(0)]];
	float3 normal [[attribute(1)]];
	float2 uv [[attribute(2)]];
${extra_in}
};
struct vs_out {
	float4 pos [[position]];
	float3 world [[user(locn0)]];
	float3 normal [[user(locn1)]];
	float2 uv [[user(locn2)]];
${extra_out}
};
vertex vs_out main0(vs_in in [[stage_in]], constant params& u [[buffer(0)]]) {
	vs_out o;
${skin}
	float4x4 vp = float4x4(u.p[0], u.p[1], u.p[2], u.p[3]);
${model}
${set_tint}
	float4 w = model * float4(pos, 1.0);
	o.world = w.xyz;
	// normals follow the cofactor matrix (the inverse transpose up to a scale): right when the axes scale differently
	float3 c0 = cross(model[1].xyz, model[2].xyz), c1 = cross(model[2].xyz, model[0].xyz), c2 = cross(model[0].xyz, model[1].xyz);
	float mirror = dot(model[0].xyz, c0) < 0.0 ? -1.0 : 1.0;
	float3 wn = (c0 * nrm.x + c1 * nrm.y + c2 * nrm.z) * mirror;
	o.normal = wn / max(length(wn), 1e-20);
	o.uv = in.uv;
	o.pos = vp * w;
${if outline { msl_glue(outline_move).replace('OPOS', 'o.pos').replace('ONRM', 'o.normal').replace('OSLOT', 'u.p[${slots - 1}]') } else { '' }}
	return o;
}
'
	}
	skin := if skinned {
		'
	vec4 r0 = vec4(0.0), r1 = vec4(0.0), r2 = vec4(0.0);
	for (int i = 0; i < 4; i++) {
		int b = int(joints[i]) * 3 + ${vs_bones};
		float w = weights[i];
		r0 += vs_params[b] * w; r1 += vs_params[b + 1] * w; r2 += vs_params[b + 2] * w;
	}
	vec4 p4 = vec4(position, 1.0);
	vec4 n4 = vec4(normal, 0.0);
	vec3 pos = vec3(dot(r0, p4), dot(r1, p4), dot(r2, p4));
	vec3 nrm = vec3(dot(r0, n4), dot(r1, n4), dot(r2, n4));
'
	} else {
		'
	vec3 pos = position;
	vec3 nrm = normal;
'
	}
	extra_in := if inst {
		'layout(location = 3) in vec4 i_row0;
layout(location = 4) in vec4 i_row1;
layout(location = 5) in vec4 i_row2;
layout(location = 6) in vec4 i_tint;
out vec4 v_tint;'
	} else {
		'layout(location = 3) in vec4 joints;
layout(location = 4) in vec4 weights;'
	}
	set_tint := if inst { '	v_tint = i_tint;' } else { '' }
	model := if inst {
		model_from_rows.replace('INST.', '')
	} else {
		'	mat4 model = mat4(vs_params[4], vs_params[5], vs_params[6], vs_params[7]);'
	}
	return glsl_header(lang) +
		'uniform vec4 vs_params[${slots}];
layout(location = 0) in vec3 position;
layout(location = 1) in vec3 normal;
layout(location = 2) in vec2 uv;
${extra_in}
out vec3 v_world;
out vec3 v_normal;
out vec2 v_uv;
void main() {
${skin}
	mat4 vp = mat4(vs_params[0], vs_params[1], vs_params[2], vs_params[3]);
${model}
${set_tint}
	vec4 w = model * vec4(pos, 1.0);
	v_world = w.xyz;
	// normals follow the cofactor matrix (the inverse transpose up to a scale): right when the axes scale differently
	vec3 c0 = cross(model[1].xyz, model[2].xyz), c1 = cross(model[2].xyz, model[0].xyz), c2 = cross(model[0].xyz, model[1].xyz);
	float mirror = dot(model[0].xyz, c0) < 0.0 ? -1.0 : 1.0;
	vec3 wn = (c0 * nrm.x + c1 * nrm.y + c2 * nrm.z) * mirror;
	v_normal = wn / max(length(wn), 1e-20);
	v_uv = uv;
	gl_Position = vp * w;
${if outline { outline_move.replace('OPOS', 'gl_Position').replace('ONRM', 'v_normal').replace('OSLOT', 'vs_params[${slots - 1}]') } else { '' }}
}
'
}

// the shading functions, shared by both languages
// color_funcs: the sRGB curve, between the colors of textures and screens and amounts of light.
const color_funcs = '
vec3 to_linear(vec3 c) {
	return mix(c / 12.92, pow((max(c, vec3(0.0)) + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c));
}

vec3 to_display(vec3 c) {
	vec3 x = clamp(c, vec3(0.0), vec3(60000.0)); // an infinite highlight would come out as NaN
	return mix(x * 12.92, 1.055 * pow(x, vec3(1.0 / 2.4)) - 0.055, step(vec3(0.0031308), x));
}
'

const light_funcs = color_funcs + sky_map_funcs + '
vec3 pbr_brdf(vec3 n, vec3 v, vec3 l, vec3 albedo, float metal, float rough, vec3 f0, vec3 radiance) {
	float ndl = max(dot(n, l), 0.0);
	float ndv = max(dot(n, v), 0.0001);
	vec3 h = normalize(l + v);
	float ndh = max(dot(n, h), 0.0);
	float vdh = max(dot(v, h), 0.0);
	float a = rough * rough;
	float a2 = a * a;
	float dd = ndh * ndh * (a2 - 1.0) + 1.0;
	float d = a2 / (3.14159265 * dd * dd);
	float k = (rough + 1.0) * (rough + 1.0) / 8.0;
	float g = (ndl / (ndl * (1.0 - k) + k)) * (ndv / (ndv * (1.0 - k) + k));
	vec3 f = f0 + (vec3(1.0) - f0) * pow(1.0 - vdh, 5.0);
	vec3 spec = d * g * f / (4.0 * ndl * ndv + 0.0001);
	vec3 kd = (vec3(1.0) - f) * (1.0 - metal);
	return (kd * albedo / 3.14159265 + spec) * radiance * ndl;
}
'

// the terrain atlas layout in texture coordinates (a square's tile and gutter, see terrain_cell)
const atlas_inner = '${f32(terrain_cell - 2 * terrain_pad) / f32(2 * terrain_cell):.6f}'
const atlas_pad = '${f32(terrain_pad) / f32(2 * terrain_cell):.6f}'

// the lighting, shared by both languages (P = fs params array, T = sampled texel, W = world position, N = normal,
// UV = texture coordinates, INST_TINT = the instance's color; TEX_N / TEX_MR / TEX_SH / TEX_SKY sample the normal,
// metallic-roughness and shadow images and the sky atlas)
const light_body = '
		vec4 tx = T;
		int mflags = int(P[${fs_material}].z + 0.5);
		if ((mflags & ${mat_splat}) != 0) {
			// terrain: T holds the weights of 4 layers; each layer is a quadrant of the atlas, tiled P[material].x times
			vec4 sw = T / max(dot(T, vec4(1.0)), 0.001);
			// the tile sits inside a gutter (see terrain_cell); the gradients come from the unwrapped coordinates, so
			// the mipmap level does not jump where fract() wraps (that drew a line along every tile edge)
			vec2 tuv = UV * P[${fs_material}].x;
			vec2 lf = fract(tuv) * ${atlas_inner} + ${atlas_pad};
			vec2 gx = dFdx(tuv) * ${atlas_inner};
			vec2 gy = dFdy(tuv) * ${atlas_inner};
			// most of the ground is one or two layers: skip the lookups of layers that are not there (the gradients
			// are explicit, so the lookups may sit in branches)
			tx = vec4(0.0);
			if (sw.r > 0.004) { tx += TEX_NG(lf, gx, gy) * sw.r; }
			if (sw.g > 0.004) { tx += TEX_NG(lf + vec2(0.5, 0.0), gx, gy) * sw.g; }
			if (sw.b > 0.004) { tx += TEX_NG(lf + vec2(0.0, 0.5), gx, gy) * sw.b; }
			if (sw.a > 0.004) { tx += TEX_NG(lf + vec2(0.5, 0.5), gx, gy) * sw.a; }
			tx.a = 1.0;
		}
		float space = P[${fs_sun_dir}].w;
		if (space > 0.5) {
			tx = vec4(to_linear(tx.rgb), tx.a);
		}
		vec4 base = tx * P[${fs_tint}] * INST_TINT;
		vec3 col;
		if (P[${fs_fog}].w > 0.5) {
			col = base.rgb + P[${fs_emissive}].rgb;
		} else {
			vec3 ng = normalize(N);
			vec3 n = ng;
			vec3 v = normalize(P[${fs_camera}].xyz - W);
			vec3 l = normalize(P[${fs_sun_dir}].xyz);
			int flags = int(P[${fs_material}].z + 0.5);
			if ((flags & ${mat_normal_map}) != 0) {
				// tangent frame from screen-space derivatives; v grows downward in the image, so the bitangent is flipped
				vec3 tn = TEX_N(UV).xyz * 2.0 - 1.0;
				tn.xy *= P[${fs_material}].w;
				vec3 dp1 = dFdx(W);
				vec3 dp2 = dFdy(W);
				vec2 du1 = dFdx(UV);
				vec2 du2 = dFdy(UV);
				vec3 dp2p = cross(dp2, ng);
				vec3 dp1p = cross(ng, dp1);
				vec3 tt = dp2p * du1.x + dp1p * du2.x;
				vec3 bb = dp2p * du1.y + dp1p * du2.y;
				float inv = inversesqrt(max(max(dot(tt, tt), dot(bb, bb)), 0.000000000001));
				n = normalize(tt * (inv * tn.x) - bb * (inv * tn.y) + ng * tn.z);
			}
			// the sun shadow map: depth packed into rgba8, filtered like a 2x2 box of bilinear lookups (9 texels with
			// weights from the position inside the texel: as many reads as a plain 3x3 filter, but shadow edges are
			// smooth gradients instead of 1-texel steps); faded out toward the edge of the map so shadows do not end
			// in a line
			float sh = 1.0;
			if (P[${fs_shadow}].x > 0.0 && (flags & ${mat_receive}) != 0) {
				float ndl_g = clamp(dot(ng, l), 0.0, 1.0);
				vec3 wp = W + ng * (P[${fs_shadow}].z * (1.0 - ndl_g));
				vec4 sc = mat4(P[${fs_shadow_vp}], P[${fs_shadow_vp} + 1], P[${fs_shadow_vp} + 2], P[${fs_shadow_vp} + 3]) * vec4(wp, 1.0);
				float zref = sc.z - P[${fs_shadow}].y;
				if (sc.x > 0.0 && sc.x < 1.0 && sc.y > 0.0 && sc.y < 1.0 && zref < 1.0) {
					float ts = P[${fs_shadow}].w;
					vec2 sp = sc.xy / ts - 1.0; // texel space, half a texel back: the two lookups per axis sit at sp, sp + 1
					vec2 sf = fract(sp);
					vec2 sb = (floor(sp) + 0.5) * ts;
					float lit = 0.0;
					for (int iy = 0; iy < 3; iy++) {
						float wy = iy == 0 ? 1.0 - sf.y : (iy == 2 ? sf.y : 1.0);
						for (int ix = 0; ix < 3; ix++) {
							float wx = ix == 0 ? 1.0 - sf.x : (ix == 2 ? sf.x : 1.0);
							vec2 so = sb + vec2(float(ix), float(iy)) * ts;
							float dep = dot(TEX_SH(so), vec4(1.0, 1.0 / 255.0, 1.0 / 65025.0, 1.0 / 16581375.0));
							lit += (zref <= dep) ? wx * wy : 0.0;
						}
					}
					vec2 se = abs(sc.xy - 0.5) * 2.0;
					float edge = smoothstep(0.82, 0.98, max(se.x, se.y));
					sh = mix(lit / 4.0, 1.0, edge);
				}
				sh = 1.0 - P[${fs_shadow}].x * (1.0 - sh);
			}
			float facing = 1.0 - max(dot(n, v), 0.0);
			float rim = smoothstep(0.48, 0.78, facing) * P[${fs_emissive}].w;
			vec3 amb = mix(P[${fs_ground}].rgb, P[${fs_sky}].rgb, n.y * 0.5 + 0.5);
			if ((flags & ${mat_pbr}) != 0) {
				// physically based: Cook-Torrance GGX, metallic/roughness, hemisphere ambient with a rough reflection
				float metal = P[${fs_material}].x;
				float rough = P[${fs_material}].y;
				if ((flags & ${mat_mr_map}) != 0) {
					vec4 mr = TEX_MR(UV);
					rough *= mr.g;
					metal *= mr.b;
				}
				metal = clamp(metal, 0.0, 1.0);
				rough = clamp(rough, 0.045, 1.0);
				vec3 albedo = base.rgb;
				vec3 f0 = mix(vec3(0.04), albedo, metal);
				vec3 lo = pbr_brdf(n, v, l, albedo, metal, rough, f0, P[${fs_sun_color}].rgb * (3.14159265 * sh));
				for (int i = 0; i < ${max_point_lights}; i++) {
					vec4 lp = P[${fs_points} + i * 2];
					if (lp.w > 0.0) {
						vec3 d = lp.xyz - W;
						float dist = length(d);
						float att = clamp(1.0 - dist / lp.w, 0.0, 1.0);
						lo += pbr_brdf(n, v, d / max(dist, 0.0001), albedo, metal, rough, f0, P[${fs_points} + i * 2 + 1].rgb * (3.14159265 * att * att));
					}
				}
				float ndv = max(dot(n, v), 0.0001);
				vec3 fr = f0 + (max(vec3(1.0 - rough), f0) - f0) * pow(1.0 - ndv, 5.0);
				vec3 ambient = amb * 0.72 * albedo * (1.0 - metal) * (vec3(1.0) - fr);
				if ((flags & ${mat_reflect}) != 0) {
					vec2 su = sky_uv(reflect(-v, n));
					su.x = fract(su.x - P[${fs_reflect}].w);
					float sl = rough * 4.0;
					vec2 s0 = sky_place(su, floor(sl));
					vec2 s1 = sky_place(su, min(floor(sl) + 1.0, 4.0));
					vec3 sky = mix(TEX_SKY(s0).rgb, TEX_SKY(s1).rgb, fract(sl));
					if (space > 0.5) {
						sky = to_linear(sky);
					}
					// how much of it a surface of this roughness gives back at this angle (fit by Karis)
					vec4 k = rough * vec4(-1.0, -0.0275, -0.572, 0.022) + vec4(1.0, 0.0425, 1.04, -0.04);
					float kk = min(k.x * k.x, exp2(-9.28 * ndv)) * k.x + k.y;
					ambient += sky * P[${fs_reflect}].rgb * (f0 * (-1.04 * kk + k.z) + vec3(1.04 * kk + k.w));
				} else {
					vec3 env = mix(P[${fs_ground}].rgb, P[${fs_sky}].rgb, reflect(-v, n).y * 0.5 + 0.5);
					ambient += env * 0.72 * fr * (1.0 - rough * 0.65);
				}
				col = lo + ambient + P[${fs_emissive}].rgb + vec3(rim);
			} else {
				// Toon/cel lighting: wrapped diffuse is quantized into a few clean value bands.
				float ndl = dot(n, l);
				float diff = clamp((ndl + 0.35) / 1.35, 0.0, 1.0);
				if (diff > 0.72) {
					diff = 1.0;
				} else if (diff > 0.42) {
					diff = 0.72;
				} else {
					diff = 0.46;
				}
				if (space > 0.5) {
					// the bands are shades as the eye sees them
					diff = to_linear(vec3(diff)).x;
				}
				vec3 light = amb * 0.72 + P[${fs_sun_color}].rgb * (diff * sh);
				for (int i = 0; i < ${max_point_lights}; i++) {
					vec4 lp = P[${fs_points} + i * 2];
					if (lp.w > 0.0) {
						vec3 d = lp.xyz - W;
						float dist = length(d);
						float att = clamp(1.0 - dist / lp.w, 0.0, 1.0);
						float point_diff = att * att * max(dot(n, d / max(dist, 0.0001)), 0.0);
						if (point_diff > 0.45) {
							point_diff = 0.72;
						} else if (point_diff > 0.12) {
							point_diff = 0.46;
						} else {
							point_diff = 0.0;
						}
						if (space > 0.5) {
							point_diff = to_linear(vec3(point_diff)).x;
						}
						light += P[${fs_points} + i * 2 + 1].rgb * point_diff;
					}
				}
				col = base.rgb * light + P[${fs_emissive}].rgb + vec3(rim);
			}
			float dist = length(P[${fs_camera}].xyz - W);
			float fog = 1.0 - exp(-P[${fs_camera}].w * dist);
			col = mix(col, P[${fs_fog}].rgb, clamp(fog, 0.0, 1.0));
		}
		if (space > 0.5 && space < 1.5) {
			col = to_display(col);
		}
'

fn msl_glue(src string) string {
	return src.replace('vec2', 'float2').replace('vec3', 'float3').replace('vec4', 'float4').replace('mat4',
		'float4x4').replace('inversesqrt', 'rsqrt').replace('dFdx', 'dfdx').replace('dFdy', 'dfdy').replace('ATAN2(', 'atan2(')
}

fn mesh_fs(lang Lang, inst bool) string {
	if lang == .msl {
		tint_in := if inst { '	float4 tint [[user(locn3)]];' } else { '' }
		funcs := msl_glue(light_funcs)
		body := msl_glue(light_body.replace('INST_TINT', if inst { 'in.tint' } else { 'vec4(1.0)' }).replace('P[',
			'u.p[').replace('TEX_NG(lf + vec2(0.5, 0.0), gx, gy)',
			'ntex.sample(smp, lf + vec2(0.5, 0.0), gradient2d(gx, gy))').replace('TEX_NG(lf + vec2(0.0, 0.5), gx, gy)',
			'ntex.sample(smp, lf + vec2(0.0, 0.5), gradient2d(gx, gy))').replace('TEX_NG(lf + vec2(0.5, 0.5), gx, gy)',
			'ntex.sample(smp, lf + vec2(0.5, 0.5), gradient2d(gx, gy))').replace('TEX_NG(lf, gx, gy)',
			'ntex.sample(smp, lf, gradient2d(gx, gy))').replace('TEX_N(', 'ntex.sample(smp, ').replace('TEX_MR(',
			'mtex.sample(smp, ').replace('TEX_SH(', 'stex.sample(ssmp, ').replace('TEX_SKY(s0)',
			'etex.sample(smp, s0, level(0))').replace('TEX_SKY(s1)', 'etex.sample(smp, s1, level(0))')).replace('sample(ssmp, so)',
			'sample(ssmp, so, level(0))')
		return '#include <metal_stdlib>
using namespace metal;
struct params { float4 p[${fs_slots}]; };
struct fs_in {
	float3 world [[user(locn0)]];
	float3 normal [[user(locn1)]];
	float2 uv [[user(locn2)]];
${tint_in}
};
${funcs}
fragment float4 main0(fs_in in [[stage_in]], constant params& u [[buffer(0)]], texture2d<float> tex [[texture(0)]], texture2d<float> ntex [[texture(1)]], texture2d<float> mtex [[texture(2)]], texture2d<float> stex [[texture(3)]], texture2d<float> etex [[texture(4)]], sampler smp [[sampler(0)]], sampler ssmp [[sampler(1)]]) {
	float3 W = in.world;
	float3 N = in.normal;
	float2 UV = in.uv * u.p[${fs_uv}].xy + u.p[${fs_uv}].zw;
	float4 T = tex.sample(smp, UV);
${body}
	return float4(col, base.a);
}
'
	}
	tint_in := if inst { 'in vec4 v_tint;' } else { '' }
	body := light_body.replace('INST_TINT', if inst { 'v_tint' } else { 'vec4(1.0)' }).replace('P[',
		'fs_params[').replace('TEX_NG(', 'textureGrad(nrm_smp, ').replace('TEX_N(',
		'texture(nrm_smp, ').replace('TEX_MR(',
		'texture(mr_smp, ').replace('TEX_SH(', 'texture(shadow_smp, ').replace('TEX_SKY(s0)',
		'textureLod(sky_smp, s0, 0.0)').replace('TEX_SKY(s1)', 'textureLod(sky_smp, s1, 0.0)')
	return glsl_header(lang) +
		'uniform vec4 fs_params[${fs_slots}];
uniform sampler2D tex_smp;
uniform sampler2D nrm_smp;
uniform sampler2D mr_smp;
uniform sampler2D shadow_smp;
uniform sampler2D sky_smp;
in vec3 v_world;
in vec3 v_normal;
in vec2 v_uv;
${tint_in}
layout(location = 0) out vec4 frag_color;
${light_funcs.replace('ATAN2(',
		'atan(')}
void main() {
	vec3 W = v_world;
	vec3 N = v_normal;
	vec2 UV = v_uv * fs_params[${fs_uv}].xy + fs_params[${fs_uv}].zw;
	vec4 T = texture(tex_smp, UV);
${body}
	frag_color = vec4(col, base.a);
}
'
}

// shadow_fs: the depth of the fragment packed into the four 8-bit channels (read back by the mesh shader).
fn shadow_fs(lang Lang) string {
	if lang == .msl {
		return '#include <metal_stdlib>
using namespace metal;
struct fs_in {
	float4 pos [[position]];
};
fragment float4 main0(fs_in in [[stage_in]]) {
	float4 e = fract(in.pos.z * float4(1.0, 255.0, 65025.0, 16581375.0));
	e -= e.yzww * float4(1.0 / 255.0, 1.0 / 255.0, 1.0 / 255.0, 0.0);
	return e;
}
'
	}
	return glsl_header(lang) +
		'layout(location = 0) out vec4 frag_color;
void main() {
	vec4 e = fract(gl_FragCoord.z * vec4(1.0, 255.0, 65025.0, 16581375.0));
	e -= e.yzww * vec4(1.0 / 255.0, 1.0 / 255.0, 1.0 / 255.0, 0.0);
	frag_color = e;
}
'
}

fn billboard_vs(lang Lang) string {
	if lang == .msl {
		return '#include <metal_stdlib>
using namespace metal;
struct params { float4 p[4]; };
struct vs_in {
	float3 position [[attribute(0)]];
	float2 uv [[attribute(1)]];
	float4 color [[attribute(2)]];
};
struct vs_out {
	float4 pos [[position]];
	float2 uv [[user(locn0)]];
	float4 color [[user(locn1)]];
};
vertex vs_out main0(vs_in in [[stage_in]], constant params& u [[buffer(0)]]) {
	vs_out o;
	o.pos = float4x4(u.p[0], u.p[1], u.p[2], u.p[3]) * float4(in.position, 1.0);
	o.uv = in.uv;
	o.color = in.color;
	return o;
}
'
	}
	return glsl_header(lang) +
		'uniform vec4 vs_params[4];
layout(location = 0) in vec3 position;
layout(location = 1) in vec2 uv;
layout(location = 2) in vec4 color;
out vec2 v_uv;
out vec4 v_color;
void main() {
	gl_Position = mat4(vs_params[0], vs_params[1], vs_params[2], vs_params[3]) * vec4(position, 1.0);
	v_uv = uv;
	v_color = color;
}
'
}

// billboard_fs: colors as painted; fs_params[0].x = the color space (see ColorSpace).
fn billboard_fs(lang Lang) string {
	if lang == .msl {
		return '#include <metal_stdlib>
using namespace metal;
struct params { float4 p[1]; };
${msl_glue(color_funcs)}
struct fs_in {
	float2 uv [[user(locn0)]];
	float4 color [[user(locn1)]];
};
fragment float4 main0(fs_in in [[stage_in]], constant params& u [[buffer(0)]], texture2d<float> tex [[texture(0)]], sampler smp [[sampler(0)]]) {
	float4 c = tex.sample(smp, in.uv) * in.color;
	if (u.p[0].x > 1.5) {
		c = float4(to_linear(c.rgb), c.a);
	}
	return c;
}
'
	}
	return glsl_header(lang) +
		'uniform vec4 fs_params[1];
uniform sampler2D tex_smp;
in vec2 v_uv;
in vec4 v_color;
layout(location = 0) out vec4 frag_color;
${color_funcs}
void main() {
	vec4 c = texture(tex_smp, v_uv) * v_color;
	if (fs_params[0].x > 1.5) {
		c = vec4(to_linear(c.rgb), c.a);
	}
	frag_color = c;
}
'
}

// ShaderImage — one texture a fragment shader samples: its GLSL name and the sampler slot (0 = linear, 1 = nearest).
struct ShaderImage {
	name    string
	sampler int
}

// make_shader compiles a vertex + fragment pair; `vs_slots`/`fs_slots_n` = vec4 uniforms (0 = none). `images` are
// the fragment shader's textures in slot order.
fn make_shader(lang Lang, vs string, fs string, attrs []string, vs_slots int, fs_slots_n int, label string, images []ShaderImage) !gfx.Shader {
	mut desc := gfx.ShaderDesc{}
	unsafe { vmemset(&desc, 0, int(sizeof(desc))) }
	desc.label = &char(label.str)
	for i, a in attrs {
		desc.attrs[i].name = &char(a.str)
	}
	desc.vs.source = &char(vs.str)
	desc.fs.source = &char(fs.str)
	if lang == .msl {
		desc.vs.entry = c'main0'
		desc.fs.entry = c'main0'
	}
	if vs_slots > 0 {
		desc.vs.uniform_blocks[0].size = uint(vs_slots * 16)
		desc.vs.uniform_blocks[0].uniforms[0].name = c'vs_params'
		desc.vs.uniform_blocks[0].uniforms[0].@type = .float4
		desc.vs.uniform_blocks[0].uniforms[0].array_count = vs_slots
	}
	if fs_slots_n > 0 {
		desc.fs.uniform_blocks[0].size = uint(fs_slots_n * 16)
		desc.fs.uniform_blocks[0].uniforms[0].name = c'fs_params'
		desc.fs.uniform_blocks[0].uniforms[0].@type = .float4
		desc.fs.uniform_blocks[0].uniforms[0].array_count = fs_slots_n
	}
	for i, im in images {
		nearest := im.sampler == 1
		desc.fs.images[i].used = true
		desc.fs.images[i].image_type = ._2d
		desc.fs.images[i].sample_type = if nearest {
			gfx.ImageSampleType.unfilterable_float
		} else {
			gfx.ImageSampleType.float
		}
		desc.fs.samplers[im.sampler].used = true
		desc.fs.samplers[im.sampler].sampler_type = if nearest {
			gfx.SamplerType.nonfiltering
		} else {
			gfx.SamplerType.filtering
		}
		desc.fs.image_sampler_pairs[i].used = true
		desc.fs.image_sampler_pairs[i].image_slot = i
		desc.fs.image_sampler_pairs[i].sampler_slot = im.sampler
		desc.fs.image_sampler_pairs[i].glsl_name = &char(im.name.str)
	}
	shd := gfx.make_shader(&desc)
	if gfx.query_shader_state(shd) != .valid {
		gfx.destroy_shader(shd)
		return error('${label} shader does not compile (see the graphics log above)')
	}
	return shd
}
