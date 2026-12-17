module render3d

import velo.core

// max_waves: the most shock waves the screen shows at once. Of more, the youngest are drawn.
const max_waves = 4

// Shockwave3D — a ring that grows from the node and bends the picture behind it (explosions, landings, magic). It is
// part of the post-processing: with an active one in the scene the 3D world is drawn into a texture first, as
// PostProcess3D does, which the scene does not need for it. One component can serve every explosion (see play_at).
//
//   node Boom { Transform3D { position = [0, 1, 0] }  Shockwave3D { radius = 8  duration = 0.7 } }
pub struct Shockwave3D {
	core.Component
pub mut:
	radius    f32        = 6   // meters, at the end
	thickness f32        = 1.5 // meters, of the ring
	duration  f32        = 0.6 // seconds
	strength  f32        = 0.4 // 0..1: how far the picture is bent
	color     core.Color = core.rgba(255, 255, 255, 30) // a shine on the ring, as strong as its alpha
	autoplay  bool       = true                         // one wave when the component starts
	looping   bool // the next wave follows when the last one is gone
	waves     []Wave @['hide'] // the running ones, oldest first
}

// Wave — one running shock wave.
pub struct Wave {
pub mut:
	pos core.Vec3
	age f32 // seconds
}

pub fn (mut s Shockwave3D) start() {
	if s.autoplay {
		s.play()
	}
}

// play starts a wave at the node.
pub fn (mut s Shockwave3D) play() {
	s.play_at(world_matrix(s.node).translation_part())
}

// play_at starts a wave at a world position. The ones before it go on.
pub fn (mut s Shockwave3D) play_at(pos core.Vec3) {
	if s.waves.len >= max_waves {
		s.waves.delete(0)
	}
	s.waves << Wave{
		pos: pos
	}
}

pub fn (mut s Shockwave3D) update(dt f32) {
	if s.waves.len == 0 {
		return
	}
	for mut w in s.waves {
		w.age += dt
	}
	s.waves = s.waves.filter(it.age < s.duration)
	if s.waves.len == 0 && s.looping {
		s.play()
	}
}

// ScreenWave — a wave as the post shader draws it. Lengths are parts of the screen height.
struct ScreenWave {
	x      f32 // 0..1 from the left
	y      f32 // 0..1 from the top
	radius f32
	width  f32 // half the width of the ring
	push   f32
	color  [3]f32
	age    f32
}

fn younger_wave(a &ScreenWave, b &ScreenWave) int {
	return if a.age < b.age {
		-1
	} else if a.age > b.age {
		1
	} else {
		0
	}
}

// screen_waves: the waves the camera sees.
fn (r &Renderer3D) screen_waves(aspect f32) []ScreenWave {
	mut out := []ScreenWave{}
	for s in r.shocks {
		for w in s.waves {
			if v := s.on_screen(w, r.cam, aspect) {
				out << v
			}
		}
	}
	if out.len > max_waves {
		out.sort_with_compare(younger_wave)
		out.trim(max_waves)
	}
	return out
}

// on_screen: none when the wave is behind the camera, over, or outside the picture.
fn (s &Shockwave3D) on_screen(w Wave, cam &Camera3D, aspect f32) ?ScreenWave {
	if s.duration <= 0 || w.age >= s.duration || s.thickness <= 0 {
		return none
	}
	depth := -cam.view.transform_point(w.pos).z
	if depth <= cam.near {
		return none
	}
	p, _ := cam.world_to_screen(w.pos)
	// the height of a meter at that distance, as a part of the screen
	meter := cam.projection.m[5] * 0.5 / depth
	t := w.age / s.duration
	left := 1 - t
	// fast at first, then slowing down, while it fades
	radius := s.radius * (1 - left * left) * meter
	width := between(s.thickness * 0.5 * meter, 0.0001, 0.25)
	dx := at_least(f32_abs(p.x - 0.5) - 0.5, 0) * aspect
	dy := at_least(f32_abs(p.y - 0.5) - 0.5, 0)
	if dx * dx + dy * dy > (radius + width) * (radius + width) {
		return none
	}
	c := color4(s.color, f32(s.color.a) / 255 * left)
	return ScreenWave{
		x:      p.x
		y:      p.y
		radius: radius
		width:  width
		push:   between(s.strength, 0, 1) * 0.6 * width * left
		color:  [c[0], c[1], c[2]]!
		age:    w.age
	}
}

fn f32_abs(v f32) f32 {
	return if v < 0 { -v } else { v }
}
