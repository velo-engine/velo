module render3d

import math
import velo.core
import velo.model3d

// ColorSpace — what numbers the 3D shaders calculate light with and write (Environment3D.linear_light). Colors and
// textures are always given as the screen shows them.
enum ColorSpace {
	display // with the numbers of the colors themselves
	encode  // with amounts of light, turned into screen colors at the end of each shader
	linear  // with amounts of light, kept as they are: into a half-float picture that the post shader encodes
}

// color_space: how the world is drawn into the current pass.
fn (r &Renderer3D) color_space(linear_light bool) ColorSpace {
	if !linear_light {
		return .display
	}
	// 8 bits are too few for dark amounts of light, so only half floats take them
	return if r.gpu.in_scene_pass && r.gpu.scene.format == .rgba16f { .linear } else { .encode }
}

// to_linear: the amount of light (0..1) of a color channel (0..1), by the sRGB curve.
pub fn to_linear(v f32) f32 {
	return if v <= 0.04045 { v / 12.92 } else { f32(math.pow((v + 0.055) / 1.055, 2.4)) }
}

fn make_linear_table() [256]f32 {
	mut t := [256]f32{}
	for i in 0 .. 256 {
		t[i] = to_linear(f32(i) / 255)
	}
	return t
}

const linear_table = make_linear_table()

// light4: a color times `k` for the shaders, as amounts of light when `linear`.
fn light4(c core.Color, k f32, linear bool) [4]f32 {
	if !linear {
		return color4(c, k)
	}
	return [linear_table[c.r] * k, linear_table[c.g] * k, linear_table[c.b] * k, f32(c.a) / 255]!
}

// rgba: a color times `k` in the space the world is drawn in.
fn (r &Renderer3D) rgba(c core.Color, k f32) [4]f32 {
	return light4(c, k, r.space != .display)
}

// level: a shade of gray (0..1 and up) in the space the world is drawn in.
fn (r &Renderer3D) level(v f32) f32 {
	return if r.space == .display { v } else { to_linear(v) }
}

// mesh_color: the material color of a model's mesh. glTF files give it as an amount of light already.
fn (r &Renderer3D) mesh_color(me &model3d.MeshData) [4]f32 {
	return if me.linear_color { color4(me.color, 1) } else { r.rgba(me.color, 1) }
}
