module render3d

import rand
import velo.core

// LightPoint — a PointLight3D as the renderer uses it this frame.
pub struct LightPoint {
pub:
	pos   core.Vec3
	range f32
	r     f32 // color * intensity, with this frame's flicker
	g     f32
	b     f32
	power f32 // brightness without the flicker, so flickering lights do not change places in the ranking
}

fn (c &PointLight3D) light_point(pos core.Vec3) LightPoint {
	f := if c.flicker > 0 { 1 - c.flicker * rand.f32() * 0.5 } else { f32(1) }
	k := c.intensity * f / 255
	top := if c.color.r > c.color.g { c.color.r } else { c.color.g }
	return LightPoint{
		pos:   pos
		range: c.range
		r:     f32(c.color.r) * k
		g:     f32(c.color.g) * k
		b:     f32(c.color.b) * k
		power: f32(if top > c.color.b { top } else { c.color.b }) / 255 * c.intensity
	}
}

// strongest_lights picks the lights that matter most to an item, brightest first: their indices and how many there
// are (max_point_lights at most). The item is a sphere; lights that do not reach it are left out. Things around the
// eye, or of unknown size (`sized` = false: the ground, a terrain), get the lights that matter most near the eye.
pub fn strongest_lights(points []LightPoint, center core.Vec3, radius f32, sized bool, eye core.Vec3) ([max_point_lights]int, int) {
	mut best := [max_point_lights]int{}
	mut scores := [max_point_lights]f32{}
	mut n := 0
	around := !sized || center.distance(eye) <= radius
	for i, l in points {
		mut gap := f32(0)
		if sized {
			gap = center.distance(l.pos) - radius
			if gap >= l.range {
				continue
			}
			if gap < 0 {
				gap = 0
			}
		}
		score := if around {
			d := eye.distance(l.pos) / l.range
			l.power / (1 + d * d)
		} else {
			k := 1 - gap / l.range
			l.power * k * k
		}
		// insert it into the sorted list, dropping the weakest when that is full
		mut at := n
		for at > 0 && scores[at - 1] < score {
			at--
		}
		if at >= max_point_lights {
			continue
		}
		if n < max_point_lights {
			n++
		}
		for j := n - 1; j > at; j-- {
			best[j] = best[j - 1]
			scores[j] = scores[j - 1]
		}
		best[at] = i
		scores[at] = score
	}
	return best, n
}
