module kine2d

import math

// Spine 4.2 runtime subset: setup pose + one animation applied at full weight (no mixing between tracks).
//
// Applied: bone rotate / translate(x,y) / scale(x,y) / shear(x,y) timelines, slot attachment, rgba / rgb /
// alpha and draw order timelines, mesh deform (4.2 layout), linear / stepped / bezier curves, all five
// bone inherit modes (and inherit timelines), 1- and 2-bone IK constraints with their mix / bendPositive timelines (1-bone IK also
// with compress / stretch / uniform), path constraints (setup values: position, spacing, mixes), IK and
// path constraints interleaved by their `order`, region and (weighted) mesh attachments, linked meshes,
// skins (the chosen skin, then `default`), additive blending.
// Not applied (listed in SpineData.skipped when a file uses them): transform / physics constraints, path
// constraint timelines, path attachment deform, IK softness and 2-bone stretch, clipping, attachment
// sequences, tint black, events, multiply / screen blending (drawn normally).

pub struct SpWorld {
pub mut:
	a  f32 = 1
	b  f32
	c  f32
	d  f32 = 1
	wx f32
	wy f32
}

// SpLocal — a bone's applied local transform.
pub struct SpLocal {
pub mut:
	x   f32
	y   f32
	rot f32
	sx  f32 = 1
	sy  f32 = 1
	shx f32
	shy f32
	inh SpInherit // inherit mode (setup, or an inherit timeline's)
}

// SpPiece — the triangles of one attachment, in pixels from the skeleton origin, y down; `uvs` in page pixels.
pub struct SpPiece {
pub mut:
	slot      int
	page      int
	positions []f32
	uvs       []f32
	indices   []int
	color     SpColor
	additive  bool
}

@[inline]
fn cosd(d f32) f32 {
	return f32(math.cos(f64(d) * math.pi / 180))
}

@[inline]
fn sind(d f32) f32 {
	return f32(math.sin(f64(d) * math.pi / 180))
}

const rad_deg = f32(180.0 / math.pi)

// key_eps: a time this close to a key counts as on it (JSON and caller times round differently in f32).
const key_eps = f32(0.00001)

// bezier_y: the curve value at `time` between keys (t0, v0) and (t1, v1) with control points (cx1, cy1), (cx2, cy2).
fn bezier_y(time f32, t0 f32, v0 f32, cx1 f32, cy1 f32, cx2 f32, cy2 f32, t1 f32, v1 f32) f32 {
	mut lo := f32(0)
	mut hi := f32(1)
	mut s := f32(0.5)
	for _ in 0 .. 24 {
		s = (lo + hi) * 0.5
		u := 1 - s
		x := u * u * u * t0 + 3 * u * u * s * cx1 + 3 * u * s * s * cx2 + s * s * s * t1
		if x < time {
			lo = s
		} else {
			hi = s
		}
	}
	u := 1 - s
	return u * u * u * v0 + 3 * u * u * s * cy1 + 3 * u * s * s * cy2 + s * s * s * v1
}

// sample: the timeline values at `t`, or none before the first key (the setup pose applies).
fn sample(keys []SpKey, t f32) ?[]f32 {
	if keys.len == 0 || t + key_eps < keys[0].time {
		return none
	}
	mut i := keys.len - 1
	for j in 1 .. keys.len {
		if keys[j].time > t + key_eps {
			i = j - 1
			break
		}
	}
	k := keys[i]
	if i == keys.len - 1 || k.stepped {
		return k.values
	}
	n := keys[i + 1]
	span := n.time - k.time
	mut out := []f32{len: k.values.len}
	for c in 0 .. k.values.len {
		v0 := k.values[c]
		v1 := if c < n.values.len { n.values[c] } else { v0 }
		if k.bezier.len >= (c + 1) * 4 {
			b := k.bezier[c * 4..c * 4 + 4]
			out[c] = bezier_y(t, k.time, v0, b[0], b[1], b[2], b[3], n.time, v1)
		} else {
			p := if span > 0 { (t - k.time) / span } else { 0 }
			out[c] = v0 + (v1 - v0) * p
		}
	}
	return out
}

fn sample_deform(keys []SpDeformKey, t f32) ?[]f32 {
	if keys.len == 0 || t + key_eps < keys[0].time {
		return none
	}
	mut i := keys.len - 1
	for j in 1 .. keys.len {
		if keys[j].time > t + key_eps {
			i = j - 1
			break
		}
	}
	k := keys[i]
	if i == keys.len - 1 || k.stepped {
		return k.offsets
	}
	n := keys[i + 1]
	span := n.time - k.time
	p := if k.bezier.len >= 4 {
		bezier_y(t, k.time, 0, k.bezier[0], k.bezier[1], k.bezier[2], k.bezier[3], n.time, 1)
	} else if span > 0 {
		(t - k.time) / span
	} else {
		0
	}
	mut out := []f32{len: k.offsets.len}
	for c in 0 .. out.len {
		v1 := if c < n.offsets.len { n.offsets[c] } else { 0 }
		out[c] = k.offsets[c] + (v1 - k.offsets[c]) * p
	}
	return out
}

// world_transform computes one bone's world matrix from its local transform (Bone.updateWorldTransformWith).
fn (d &SpineData) world_transform(i int, l SpLocal, mut w []SpWorld) {
	bone := d.bones[i]
	if bone.parent < 0 {
		ry := l.rot + 90 + l.shy
		w[i] = SpWorld{
			a:  cosd(l.rot + l.shx) * l.sx
			b:  cosd(ry) * l.sy
			c:  sind(l.rot + l.shx) * l.sx
			d:  sind(ry) * l.sy
			wx: l.x
			wy: l.y
		}
		return
	}
	p := w[bone.parent]
	mut pa, mut pb, mut pc, mut pd := p.a, p.b, p.c, p.d
	mut r := SpWorld{
		wx: pa * l.x + pb * l.y + p.wx
		wy: pc * l.x + pd * l.y + p.wy
	}
	match l.inh {
		.normal {
			ry := l.rot + 90 + l.shy
			la := cosd(l.rot + l.shx) * l.sx
			lb := cosd(ry) * l.sy
			lc := sind(l.rot + l.shx) * l.sx
			ld := sind(ry) * l.sy
			r.a = pa * la + pb * lc
			r.b = pa * lb + pb * ld
			r.c = pc * la + pd * lc
			r.d = pc * lb + pd * ld
		}
		.only_translation {
			ry := l.rot + 90 + l.shy
			r.a = cosd(l.rot + l.shx) * l.sx
			r.b = cosd(ry) * l.sy
			r.c = sind(l.rot + l.shx) * l.sx
			r.d = sind(ry) * l.sy
		}
		.no_rotation_or_reflection {
			mut s := pa * pa + pc * pc
			mut prx := f32(0)
			if s > 0.0001 {
				s = absf(pa * pd - pb * pc) / s
				pb = pc * s
				pd = pa * s
				prx = f32(math.atan2(f64(pc), f64(pa))) * rad_deg
			} else {
				pa = 0
				pc = 0
				prx = 90 - f32(math.atan2(f64(pd), f64(pb))) * rad_deg
			}
			rx := l.rot + l.shx - prx
			ry := l.rot + l.shy - prx + 90
			la := cosd(rx) * l.sx
			lb := cosd(ry) * l.sy
			lc := sind(rx) * l.sx
			ld := sind(ry) * l.sy
			r.a = pa * la - pb * lc
			r.b = pa * lb - pb * ld
			r.c = pc * la + pd * lc
			r.d = pc * lb + pd * ld
		}
		.no_scale, .no_scale_or_reflection {
			rot := f64(l.rot) * math.pi / 180
			cs, sn := f32(math.cos(rot)), f32(math.sin(rot))
			mut za := pa * cs + pb * sn
			mut zc := pc * cs + pd * sn
			mut s := f32(math.sqrt(f64(za * za + zc * zc)))
			if s > 0.00001 {
				s = 1 / s
			}
			za *= s
			zc *= s
			s = f32(math.sqrt(f64(za * za + zc * zc)))
			if l.inh == .no_scale && (pa * pd - pb * pc < 0) {
				s = -s
			}
			r2 := math.pi / 2 + math.atan2(f64(zc), f64(za))
			zb := f32(math.cos(r2)) * s
			zd := f32(math.sin(r2)) * s
			la := cosd(l.shx) * l.sx
			lb := cosd(90 + l.shy) * l.sy
			lc := sind(l.shx) * l.sx
			ld := sind(90 + l.shy) * l.sy
			r.a = za * la + zb * lc
			r.b = za * lb + zb * ld
			r.c = zc * la + zd * lc
			r.d = zc * lb + zd * ld
		}
	}
	w[i] = r
}

@[inline]
fn absf(x f32) f32 {
	return if x < 0 { -x } else { x }
}

fn wrap180(x f32) f32 {
	return if x > 180 {
		x - 360
	} else if x < -180 {
		x + 360
	} else {
		x
	}
}

// update_all recomputes every bone's world matrix from its local transform, in bone order (parents first),
// except the bones whose world matrix a path constraint set (`fixed`): Spine leaves those as the constraint
// left them and only updates their children.
fn (d &SpineData) update_all(locals []SpLocal, mut w []SpWorld, fixed []bool) {
	for i in 0 .. d.bones.len {
		if i < fixed.len && fixed[i] {
			continue
		}
		d.world_transform(i, locals[i], mut w)
	}
}

// ik1 points one bone at the target (IkConstraint.apply1), stretching or compressing it toward the target
// when the constraint asks for it.
fn (d &SpineData) ik1(bi int, tx f32, ty f32, compress bool, stretch bool, uniform bool, alpha f32, mut locals []SpLocal, w []SpWorld) {
	bone := d.bones[bi]
	if bone.parent < 0 {
		return
	}
	p := w[bone.parent]
	l := locals[bi]
	mut pa, mut pb, mut pc, mut pd := p.a, p.b, p.c, p.d
	mut rot_ik := -l.shx - l.rot
	mut x := f32(0)
	mut y := f32(0)
	if l.inh == .only_translation {
		x = tx - w[bi].wx
		y = ty - w[bi].wy
	} else {
		if l.inh == .no_rotation_or_reflection {
			mut den := pa * pa + pc * pc
			if den < 0.0001 {
				den = 0.0001
			}
			s := absf(pa * pd - pb * pc) / den
			pb = -pc * s
			pd = pa * s
			rot_ik += f32(math.atan2(f64(pc), f64(pa))) * rad_deg
		}
		dx := tx - p.wx
		dy := ty - p.wy
		det := pa * pd - pb * pc
		if absf(det) > 0.0001 {
			x = (dx * pd - dy * pb) / det - l.x
			y = (dy * pa - dx * pc) / det - l.y
		}
	}
	rot_ik += f32(math.atan2(f64(y), f64(x))) * rad_deg
	if l.sx < 0 {
		rot_ik += 180
	}
	rot_ik = wrap180(rot_ik)
	if compress || stretch {
		if l.inh == .no_scale || l.inh == .no_scale_or_reflection {
			x = tx - w[bi].wx
			y = ty - w[bi].wy
		}
		b := bone.length * l.sx
		if b > 0.0001 {
			dd := x * x + y * y
			if (compress && dd < b * b) || (stretch && dd > b * b) {
				s := (f32(math.sqrt(f64(dd))) / b - 1) * alpha + 1
				locals[bi].sx = l.sx * s
				if uniform {
					locals[bi].sy = l.sy * s
				}
			}
		}
	}
	locals[bi].rot = l.rot + rot_ik * alpha
}

// ik2 bends a parent/child chain toward the target (IkConstraint.apply2, no stretch or softness).
fn (d &SpineData) ik2(pi int, ci int, tx f32, ty f32, bend int, alpha f32, mut locals []SpLocal, mut w []SpWorld) {
	parent := d.bones[pi]
	child := d.bones[ci]
	if parent.parent < 0 {
		return
	}
	pl := locals[pi]
	cl := locals[ci]
	px, py := pl.x, pl.y
	mut psx, mut psy := pl.sx, pl.sy
	mut csx := cl.sx
	mut os1 := f32(0)
	mut s2 := f32(1)
	mut os2 := f32(0)
	if psx < 0 {
		psx = -psx
		os1 = 180
		s2 = -1
	}
	if psy < 0 {
		psy = -psy
		s2 = -s2
	}
	if csx < 0 {
		csx = -csx
		os2 = 180
	}
	pw := w[pi]
	cx := cl.x
	mut cy := f32(0)
	mut cwx := f32(0)
	mut cwy := f32(0)
	u := absf(psx - psy) <= 0.0001
	if !u {
		cwx = pw.a * cx + pw.wx
		cwy = pw.c * cx + pw.wy
	} else {
		cy = cl.y
		cwx = pw.a * cx + pw.b * cy + pw.wx
		cwy = pw.c * cx + pw.d * cy + pw.wy
	}
	pp := w[parent.parent]
	mut id := pp.a * pp.d - pp.b * pp.c
	id = if absf(id) <= 0.0001 { 0 } else { 1 / id }
	mut x := cwx - pp.wx
	mut y := cwy - pp.wy
	dx := (x * pp.d - y * pp.b) * id - px
	dy := (y * pp.a - x * pp.c) * id - py
	l1 := f32(math.sqrt(f64(dx * dx + dy * dy)))
	mut l2 := child.length * csx
	if l1 < 0.0001 {
		d.ik1(pi, tx, ty, false, false, false, alpha, mut locals, w)
		locals[ci].rot = cl.rot
		return
	}
	x = tx - pp.wx
	y = ty - pp.wy
	ttx := (x * pp.d - y * pp.b) * id - px
	tty := (y * pp.a - x * pp.c) * id - py
	dd := ttx * ttx + tty * tty
	bd := f32(bend)
	mut a1 := f32(0)
	mut a2 := f32(0)
	if u {
		l2 *= psx
		mut cs := (dd - l1 * l1 - l2 * l2) / (2 * l1 * l2)
		if cs < -1 {
			cs = -1
			a2 = f32(math.pi) * bd
		} else if cs > 1 {
			cs = 1
			a2 = 0
		} else {
			a2 = f32(math.acos(f64(cs))) * bd
		}
		aa := l1 + l2 * cs
		bb := l2 * f32(math.sin(f64(a2)))
		a1 = f32(math.atan2(f64(tty * aa - ttx * bb), f64(ttx * aa + tty * bb)))
	} else {
		a := psx * l2
		b := psy * l2
		aa := a * a
		bb := b * b
		ta := f32(math.atan2(f64(tty), f64(ttx)))
		mut c := bb * l1 * l1 + aa * dd - aa * bb
		c1 := -2 * bb * l1
		c2 := bb - aa
		disc := c1 * c1 - 4 * c2 * c
		mut done := false
		if disc >= 0 && c2 != 0 {
			mut q := f32(math.sqrt(f64(disc)))
			if c1 < 0 {
				q = -q
			}
			q = -(c1 + q) * 0.5
			r0 := q / c2
			r1 := if q != 0 { c / q } else { r0 }
			r := if absf(r0) < absf(r1) { r0 } else { r1 }
			if r * r <= dd {
				yy := f32(math.sqrt(f64(dd - r * r))) * bd
				a1 = ta - f32(math.atan2(f64(yy), f64(r)))
				a2 = f32(math.atan2(f64(yy / psy), f64((r - l1) / psx)))
				done = true
			}
		}
		if !done {
			mut min_angle := f32(math.pi)
			mut min_x := l1 - a
			mut min_dist := min_x * min_x
			mut min_y := f32(0)
			mut max_angle := f32(0)
			mut max_x := l1 + a
			mut max_dist := max_x * max_x
			mut max_y := f32(0)
			c = -a * l1 / (aa - bb)
			if c >= -1 && c <= 1 {
				c = f32(math.acos(f64(c)))
				xx := a * f32(math.cos(f64(c))) + l1
				yy := b * f32(math.sin(f64(c)))
				dist := xx * xx + yy * yy
				if dist < min_dist {
					min_angle = c
					min_dist = dist
					min_x = xx
					min_y = yy
				}
				if dist > max_dist {
					max_angle = c
					max_dist = dist
					max_x = xx
					max_y = yy
				}
			}
			if dd <= (min_dist + max_dist) * 0.5 {
				a1 = ta - f32(math.atan2(f64(min_y * bd), f64(min_x)))
				a2 = min_angle * bd
			} else {
				a1 = ta - f32(math.atan2(f64(max_y * bd), f64(max_x)))
				a2 = max_angle * bd
			}
		}
	}
	os := f32(math.atan2(f64(cy), f64(cx))) * s2
	mut rot := pl.rot
	a1 = wrap180((a1 - os) * rad_deg + os1 - rot)
	locals[pi].rot = rot + a1 * alpha
	locals[pi].shx = 0
	locals[pi].shy = 0
	locals[ci].x = cx
	locals[ci].y = cy
	rot = cl.rot
	a2 = wrap180(((a2 + os) * rad_deg - cl.shx) * s2 + os2 - rot)
	locals[ci].rot = rot + a2 * alpha
}

// SpinePose — everything build() needs for one moment of an animation.
pub struct SpinePose {
pub mut:
	world   []SpWorld
	colors  []SpColor
	attach  []string // per slot ('' = none)
	order   []int
	deforms map[string][]f32 // '<slot>/<attachment>' -> offsets
}

// pose evaluates `anim` (or the setup pose) at `t` seconds, with the default skin.
pub fn (d &SpineData) pose(anim ?SpAnimation, t f32) SpinePose {
	return d.pose_skin(anim, t, '')
}

// pose_skin: pose, looking attachments up in `skin` first (path constraints read their slot's path).
pub fn (d &SpineData) pose_skin(anim ?SpAnimation, t f32, skin string) SpinePose {
	mut locals := d.bones.map(SpLocal{it.x, it.y, it.rotation, it.scale_x, it.scale_y, it.shear_x, it.shear_y, it.inherit})
	mut p := SpinePose{
		world:  []SpWorld{len: d.bones.len}
		colors: d.slots.map(it.color)
		attach: d.slots.map(it.attachment)
		order:  []int{len: d.slots.len, init: index}
	}
	mut ik_mix := d.iks.map(it.mix)
	mut ik_bend := d.iks.map(it.bend)
	if a := anim {
		for tl in a.bones {
			v := sample(tl.keys, t) or { continue }
			setup := d.bones[tl.bone]
			b := tl.bone
			match tl.prop {
				.rotate {
					locals[b].rot = setup.rotation + v[0]
				}
				.translate {
					locals[b].x = setup.x + v[0]
					locals[b].y = setup.y + v[1]
				}
				.translate_x {
					locals[b].x = setup.x + v[0]
				}
				.translate_y {
					locals[b].y = setup.y + v[0]
				}
				.scale {
					locals[b].sx = setup.scale_x * v[0]
					locals[b].sy = setup.scale_y * v[1]
				}
				.scale_x {
					locals[b].sx = setup.scale_x * v[0]
				}
				.scale_y {
					locals[b].sy = setup.scale_y * v[0]
				}
				.shear {
					locals[b].shx = setup.shear_x + v[0]
					locals[b].shy = setup.shear_y + v[1]
				}
				.shear_x {
					locals[b].shx = setup.shear_x + v[0]
				}
				.shear_y {
					locals[b].shy = setup.shear_y + v[0]
				}
			}
		}
		for tl in a.inherits {
			if t + key_eps < tl.keys[0].time {
				continue
			}
			for k in tl.keys {
				if k.time <= t + key_eps {
					locals[tl.bone].inh = k.inherit
				}
			}
		}
		for tl in a.colors {
			v := sample(tl.keys, t) or { continue }
			si := tl.slot
			match tl.prop {
				.rgba {
					p.colors[si] = SpColor{v[0], v[1], v[2], v[3]}
				}
				.rgb {
					p.colors[si] = SpColor{v[0], v[1], v[2], p.colors[si].a}
				}
				.alpha {
					p.colors[si].a = v[0]
				}
			}
		}
		for tl in a.attach {
			if tl.keys.len == 0 || t + key_eps < tl.keys[0].time {
				continue
			}
			mut name := tl.keys[0].name
			for k in tl.keys {
				if k.time <= t + key_eps {
					name = k.name
				}
			}
			p.attach[tl.slot] = name
		}
		for tl in a.deforms {
			offs := sample_deform(tl.keys, t) or { continue }
			p.deforms['${tl.slot}/${tl.attachment}'] = offs
		}
		if a.draw_order.len > 0 && t + key_eps >= a.draw_order[0].time {
			mut ki := 0
			for i, k in a.draw_order {
				if k.time <= t + key_eps {
					ki = i
				}
			}
			if a.draw_order[ki].order.len == d.slots.len {
				p.order = a.draw_order[ki].order.clone()
			}
		}
		for tl in a.iks {
			v := sample(tl.keys, t) or { continue }
			ik_mix[tl.ik] = v[0]
			// bendPositive switches at keys (never interpolated)
			mut bend := tl.keys[0].values[1]
			for k in tl.keys {
				if k.time <= t + key_eps {
					bend = k.values[1]
				}
			}
			ik_bend[tl.ik] = if bend < 0 { -1 } else { 1 }
		}
	}
	mut fixed := []bool{len: d.bones.len}
	d.update_all(locals, mut p.world, fixed)
	// IK (index i) and path (index -1 - i) constraints, in their `order` (ties: IK first, as Spine sorts)
	mut cons := []int{cap: d.iks.len + d.paths.len}
	for i in 0 .. d.iks.len {
		cons << i
	}
	for i in 0 .. d.paths.len {
		cons << -1 - i
	}
	if cons.len == 0 {
		return p
	}
	// stable insertion sort on (order, IK before path): a handful of constraints, and no comparison closure
	// (sort_with_compare with a captured `d` needs executable heap memory, which iOS forbids)
	for i in 1 .. cons.len {
		c := cons[i]
		kc := constraint_key(d, c)
		mut j := i - 1
		for j >= 0 && constraint_key(d, cons[j]) > kc {
			cons[j + 1] = cons[j]
			j--
		}
		cons[j + 1] = c
	}
	for c in cons {
		if c < 0 {
			pc := d.paths[-1 - c]
			name := p.attach[pc.target]
			if name == '' {
				continue
			}
			att := d.find_attachment(skin, pc.target, name) or { continue }
			if att.kind != .path {
				continue
			}
			if d.apply_path(pc, att, mut p.world) {
				for b in pc.bones {
					fixed[b] = true
				}
				d.update_all(locals, mut p.world, fixed)
			}
			continue
		}
		ik := d.iks[c]
		if ik_mix[c] <= 0 || ik.bones.len == 0 {
			continue
		}
		tw := p.world[ik.target]
		if ik.bones.len == 1 {
			d.ik1(ik.bones[0], tw.wx, tw.wy, ik.compress, ik.stretch, ik.uniform, ik_mix[c], mut locals,
				p.world)
		} else {
			d.ik2(ik.bones[0], ik.bones[1], tw.wx, tw.wy, ik_bend[c], ik_mix[c], mut locals, mut p.world)
		}
		for b in ik.bones {
			fixed[b] = false // its local transform is what counts again
		}
		d.update_all(locals, mut p.world, fixed)
	}
	return p
}

const path_eps = f32(0.00001)

// path_world_vertices: the path attachment's vertices in skeleton space (VertexAttachment.computeWorldVertices).
fn path_world_vertices(att SpAttachment, bw SpWorld, world []SpWorld) []f32 {
	mut out := []f32{}
	if !att.weighted {
		for i := 0; i + 1 < att.vertices.len; i += 2 {
			vx, vy := att.vertices[i], att.vertices[i + 1]
			out << vx * bw.a + vy * bw.b + bw.wx
			out << vx * bw.c + vy * bw.d + bw.wy
		}
		return out
	}
	mut bi := 0
	mut vi := 0
	for bi < att.bones.len {
		count := att.bones[bi]
		bi++
		mut wx := f32(0)
		mut wy := f32(0)
		for _ in 0 .. count {
			b := world[att.bones[bi]]
			bi++
			vx, vy, weight := att.vertices[vi], att.vertices[vi + 1], att.vertices[vi + 2]
			vi += 3
			wx += (vx * b.a + vy * b.b + b.wx) * weight
			wy += (vx * b.c + vy * b.d + b.wy) * weight
		}
		out << wx
		out << wy
	}
	return out
}

fn path_before(p f32, t []f32, i int, mut out []f32, o int) {
	x1, y1 := t[i], t[i + 1]
	r := math.atan2(f64(t[i + 3] - y1), f64(t[i + 2] - x1))
	out[o] = x1 + p * f32(math.cos(r))
	out[o + 1] = y1 + p * f32(math.sin(r))
	out[o + 2] = f32(r)
}

fn path_after(p f32, t []f32, i int, mut out []f32, o int) {
	x1, y1 := t[i + 2], t[i + 3]
	r := math.atan2(f64(y1 - t[i + 1]), f64(x1 - t[i]))
	out[o] = x1 + p * f32(math.cos(r))
	out[o + 1] = y1 + p * f32(math.sin(r))
	out[o + 2] = f32(r)
}

fn path_curve(p f32, x1 f32, y1 f32, cx1 f32, cy1 f32, cx2 f32, cy2 f32, x2 f32, y2 f32, mut out []f32, o int, tangents bool) {
	if p < path_eps || math.is_nan(f64(p)) {
		out[o] = x1
		out[o + 1] = y1
		out[o + 2] = f32(math.atan2(f64(cy1 - y1), f64(cx1 - x1)))
		return
	}
	tt := p * p
	ttt := tt * p
	u := 1 - p
	uu := u * u
	uuu := uu * u
	ut := u * p
	ut3 := ut * 3
	uut3 := u * ut3
	utt3 := ut3 * p
	x := x1 * uuu + cx1 * uut3 + cx2 * utt3 + x2 * ttt
	y := y1 * uuu + cy1 * uut3 + cy2 * utt3 + y2 * ttt
	out[o] = x
	out[o + 1] = y
	if tangents {
		out[o + 2] = if p < 0.001 {
			f32(math.atan2(f64(cy1 - y1), f64(cx1 - x1)))
		} else {
			f32(math.atan2(f64(y - (y1 * uu + cy1 * ut * 2 + cy2 * tt)), f64(x - (x1 * uu + cx1 * ut * 2 +
				cx2 * tt))))
		}
	}
}

// path_positions: x, y, angle (radians) for each space along the path (PathConstraint.computeWorldPositions).
fn (d &SpineData) path_positions(pc SpPathConstraint, att SpAttachment, all []f32, spaces []f32, tangents bool) []f32 {
	spaces_count := spaces.len
	mut out := []f32{len: spaces_count * 3 + 2}
	closed := att.closed
	mut vlen := all.len
	mut curve_count := vlen / 6
	mut prev_curve := -1 // NONE
	before := -2
	after := -3
	mut position := pc.position
	if !att.constant_speed {
		lengths := att.lengths
		curve_count -= if closed { 1 } else { 2 }
		if curve_count < 0 || curve_count >= lengths.len {
			return out
		}
		path_length := lengths[curve_count]
		if pc.position_mode == .percent {
			position *= path_length
		}
		multiplier := match pc.spacing_mode {
			.percent { path_length }
			.proportional { path_length / f32(spaces_count) }
			else { f32(1) }
		}
		mut world := []f32{len: 8}
		mut curve := 0
		for i in 0 .. spaces_count {
			o := i * 3
			space := spaces[i] * multiplier
			position += space
			mut p := position
			if closed {
				p = f32(math.fmod(f64(p), f64(path_length)))
				if p < 0 {
					p += path_length
				}
				curve = 0
			} else if p < 0 {
				if prev_curve != before {
					prev_curve = before
					for k in 0 .. 4 {
						world[k] = all[2 + k]
					}
				}
				path_before(p, world, 0, mut out, o)
				continue
			} else if p > path_length {
				if prev_curve != after {
					prev_curve = after
					for k in 0 .. 4 {
						world[k] = all[vlen - 6 + k]
					}
				}
				path_after(p - path_length, world, 0, mut out, o)
				continue
			}
			for ; true; curve++ {
				length := lengths[curve]
				if p > length {
					continue
				}
				if curve == 0 {
					p /= length
				} else {
					prev := lengths[curve - 1]
					p = (p - prev) / (length - prev)
				}
				break
			}
			if curve != prev_curve {
				prev_curve = curve
				if closed && curve == curve_count {
					for k in 0 .. 4 {
						world[k] = all[vlen - 4 + k]
						world[4 + k] = all[k]
					}
				} else {
					for k in 0 .. 8 {
						world[k] = all[curve * 6 + 2 + k]
					}
				}
			}
			path_curve(p, world[0], world[1], world[2], world[3], world[4], world[5], world[6], world[7], mut
				out, o, tangents || (i > 0 && space < path_eps))
		}
		return out
	}
	// constant speed: measure the curves in skeleton space
	mut world := []f32{}
	if closed {
		vlen += 2
		world = []f32{len: vlen}
		for k in 0 .. vlen - 4 {
			world[k] = all[2 + k]
		}
		world[vlen - 4] = all[0]
		world[vlen - 3] = all[1]
		world[vlen - 2] = world[0]
		world[vlen - 1] = world[1]
	} else {
		curve_count--
		vlen -= 4
		if vlen < 8 {
			return out
		}
		world = all[2..2 + vlen].clone()
	}
	mut curves := []f32{len: curve_count}
	mut path_length := f32(0)
	mut x1, mut y1 := world[0], world[1]
	mut cx1, mut cy1, mut cx2, mut cy2, mut x2, mut y2 := f32(0), f32(0), f32(0), f32(0), f32(0), f32(0)
	for i in 0 .. curve_count {
		w := 2 + i * 6
		cx1, cy1 = world[w], world[w + 1]
		cx2, cy2 = world[w + 2], world[w + 3]
		x2, y2 = world[w + 4], world[w + 5]
		tmpx := (x1 - cx1 * 2 + cx2) * 0.1875
		tmpy := (y1 - cy1 * 2 + cy2) * 0.1875
		dddfx := ((cx1 - cx2) * 3 - x1 + x2) * 0.09375
		dddfy := ((cy1 - cy2) * 3 - y1 + y2) * 0.09375
		mut ddfx := tmpx * 2 + dddfx
		mut ddfy := tmpy * 2 + dddfy
		mut dfx := (cx1 - x1) * 0.75 + tmpx + dddfx * 0.16666667
		mut dfy := (cy1 - y1) * 0.75 + tmpy + dddfy * 0.16666667
		path_length += f32(math.sqrt(f64(dfx * dfx + dfy * dfy)))
		dfx += ddfx
		dfy += ddfy
		ddfx += dddfx
		ddfy += dddfy
		path_length += f32(math.sqrt(f64(dfx * dfx + dfy * dfy)))
		dfx += ddfx
		dfy += ddfy
		path_length += f32(math.sqrt(f64(dfx * dfx + dfy * dfy)))
		dfx += ddfx + dddfx
		dfy += ddfy + dddfy
		path_length += f32(math.sqrt(f64(dfx * dfx + dfy * dfy)))
		curves[i] = path_length
		x1, y1 = x2, y2
	}
	if pc.position_mode == .percent {
		position *= path_length
	}
	multiplier := match pc.spacing_mode {
		.percent { path_length }
		.proportional { path_length / f32(spaces_count) }
		else { f32(1) }
	}
	mut segments := []f32{len: 10}
	mut curve_length := f32(0)
	mut curve := 0
	mut segment := 0
	for i in 0 .. spaces_count {
		o := i * 3
		space := spaces[i] * multiplier
		position += space
		mut p := position
		if closed {
			p = f32(math.fmod(f64(p), f64(path_length)))
			if p < 0 {
				p += path_length
			}
			curve = 0
			segment = 0
		} else if p < 0 {
			path_before(p, world, 0, mut out, o)
			continue
		} else if p > path_length {
			path_after(p - path_length, world, vlen - 4, mut out, o)
			continue
		}
		for ; true; curve++ {
			length := curves[curve]
			if p > length {
				continue
			}
			if curve == 0 {
				p /= length
			} else {
				prev := curves[curve - 1]
				p = (p - prev) / (length - prev)
			}
			break
		}
		if curve != prev_curve {
			prev_curve = curve
			ii := curve * 6
			x1, y1 = world[ii], world[ii + 1]
			cx1, cy1 = world[ii + 2], world[ii + 3]
			cx2, cy2 = world[ii + 4], world[ii + 5]
			x2, y2 = world[ii + 6], world[ii + 7]
			tmpx := (x1 - cx1 * 2 + cx2) * 0.03
			tmpy := (y1 - cy1 * 2 + cy2) * 0.03
			dddfx := ((cx1 - cx2) * 3 - x1 + x2) * 0.006
			dddfy := ((cy1 - cy2) * 3 - y1 + y2) * 0.006
			mut ddfx := tmpx * 2 + dddfx
			mut ddfy := tmpy * 2 + dddfy
			mut dfx := (cx1 - x1) * 0.3 + tmpx + dddfx * 0.16666667
			mut dfy := (cy1 - y1) * 0.3 + tmpy + dddfy * 0.16666667
			curve_length = f32(math.sqrt(f64(dfx * dfx + dfy * dfy)))
			segments[0] = curve_length
			for k in 1 .. 8 {
				dfx += ddfx
				dfy += ddfy
				ddfx += dddfx
				ddfy += dddfy
				curve_length += f32(math.sqrt(f64(dfx * dfx + dfy * dfy)))
				segments[k] = curve_length
			}
			dfx += ddfx
			dfy += ddfy
			curve_length += f32(math.sqrt(f64(dfx * dfx + dfy * dfy)))
			segments[8] = curve_length
			dfx += ddfx + dddfx
			dfy += ddfy + dddfy
			curve_length += f32(math.sqrt(f64(dfx * dfx + dfy * dfy)))
			segments[9] = curve_length
			segment = 0
		}
		p *= curve_length
		for ; true; segment++ {
			length := segments[segment]
			if p > length {
				continue
			}
			if segment == 0 {
				p /= length
			} else {
				prev := segments[segment - 1]
				p = f32(segment) + (p - prev) / (length - prev)
			}
			break
		}
		path_curve(p * 0.1, x1, y1, cx1, cy1, cx2, cy2, x2, y2, mut out, o, tangents || (i > 0
			&& space < path_eps))
	}
	return out
}

// apply_path lays the constraint's bones along the path (PathConstraint.update), writing their world
// matrices directly. Returns false when it changed nothing.
fn (d &SpineData) apply_path(pc SpPathConstraint, att SpAttachment, mut w []SpWorld) bool {
	if pc.mix_rotate == 0 && pc.mix_x == 0 && pc.mix_y == 0 {
		return false
	}
	bone_count := pc.bones.len
	if bone_count == 0 {
		return false
	}
	tangents := pc.rotate_mode == .tangent
	scale := pc.rotate_mode == .chain_scale
	spaces_count := if tangents { bone_count } else { bone_count + 1 }
	mut spaces := []f32{len: spaces_count}
	mut lengths := []f32{len: if scale { bone_count } else { 0 }}
	spacing := pc.spacing
	match pc.spacing_mode {
		.percent {
			if scale {
				for i in 0 .. spaces_count - 1 {
					b := w[pc.bones[i]]
					setup := d.bones[pc.bones[i]].length
					x, y := setup * b.a, setup * b.c
					lengths[i] = f32(math.sqrt(f64(x * x + y * y)))
				}
			}
			for i in 1 .. spaces_count {
				spaces[i] = spacing
			}
		}
		.proportional {
			mut sum := f32(0)
			for i in 0 .. spaces_count - 1 {
				b := w[pc.bones[i]]
				setup := d.bones[pc.bones[i]].length
				if setup < path_eps {
					if scale {
						lengths[i] = 0
					}
					spaces[i + 1] = spacing
				} else {
					x, y := setup * b.a, setup * b.c
					length := f32(math.sqrt(f64(x * x + y * y)))
					if scale {
						lengths[i] = length
					}
					spaces[i + 1] = length
					sum += length
				}
			}
			if sum > 0 {
				sum = f32(spaces_count) / sum * spacing
				for i in 1 .. spaces_count {
					spaces[i] *= sum
				}
			}
		}
		else {
			length_spacing := pc.spacing_mode == .length
			for i in 0 .. spaces_count - 1 {
				b := w[pc.bones[i]]
				setup := d.bones[pc.bones[i]].length
				if setup < path_eps {
					if scale {
						lengths[i] = 0
					}
					spaces[i + 1] = spacing
				} else {
					x, y := setup * b.a, setup * b.c
					length := f32(math.sqrt(f64(x * x + y * y)))
					if scale {
						lengths[i] = length
					}
					spaces[i + 1] = (if length_spacing { setup + spacing } else { spacing }) * length / setup
				}
			}
		}
	}
	slot_bone := d.slots[pc.target].bone
	all := path_world_vertices(att, w[slot_bone], w)
	if all.len < 8 {
		return false
	}
	positions := d.path_positions(pc, att, all, spaces, tangents)
	mut bone_x, mut bone_y := positions[0], positions[1]
	mut offset_rotation := pc.offset_rotation
	mut tip := false
	if offset_rotation == 0 {
		tip = pc.rotate_mode == .chain
	} else {
		sb := w[slot_bone]
		offset_rotation *= if sb.a * sb.d - sb.b * sb.c > 0 {
			f32(math.pi / 180)
		} else {
			-f32(math.pi / 180)
		}
	}
	mut p := 3
	for i in 0 .. bone_count {
		bi := pc.bones[i]
		mut bone := w[bi]
		bone.wx += (bone_x - bone.wx) * pc.mix_x
		bone.wy += (bone_y - bone.wy) * pc.mix_y
		x, y := positions[p], positions[p + 1]
		dx, dy := x - bone_x, y - bone_y
		if scale {
			length := lengths[i]
			if length >= path_eps {
				s := (f32(math.sqrt(f64(dx * dx + dy * dy))) / length - 1) * pc.mix_rotate + 1
				bone.a *= s
				bone.c *= s
			}
		}
		bone_x, bone_y = x, y
		if pc.mix_rotate > 0 {
			a, b, c, dd := bone.a, bone.b, bone.c, bone.d
			mut r := if tangents {
				positions[p - 1]
			} else if spaces[i + 1] < path_eps {
				positions[p + 2]
			} else {
				f32(math.atan2(f64(dy), f64(dx)))
			}
			r -= f32(math.atan2(f64(c), f64(a)))
			if tip {
				cs := f32(math.cos(f64(r)))
				sn := f32(math.sin(f64(r)))
				length := d.bones[bi].length
				bone_x += (length * (cs * a - sn * c) - dx) * pc.mix_rotate
				bone_y += (length * (sn * a + cs * c) - dy) * pc.mix_rotate
			} else {
				r += offset_rotation
			}
			if r > f32(math.pi) {
				r -= f32(2 * math.pi)
			} else if r < -f32(math.pi) {
				r += f32(2 * math.pi)
			}
			r *= pc.mix_rotate
			cs := f32(math.cos(f64(r)))
			sn := f32(math.sin(f64(r)))
			bone.a = cs * a - sn * c
			bone.b = cs * b - sn * dd
			bone.c = sn * a + cs * c
			bone.d = sn * b + cs * dd
		}
		w[bi] = bone
		p += 3
	}
	return true
}

// find_attachment looks the attachment up in `skin`, then in the default skin.
pub fn (d &SpineData) find_attachment(skin string, slot int, name string) ?SpAttachment {
	key := '${slot}/${name}'
	if skin != '' && skin != 'default' {
		for s in d.skins {
			if s.name == skin {
				if a := s.attachments[key] {
					return a
				}
			}
		}
	}
	for s in d.skins {
		if s.name == 'default' {
			if a := s.attachments[key] {
				return a
			}
		}
	}
	return none
}

// build returns the drawable pieces of `anim` at `t` seconds, in draw order (y down).
pub fn (d &SpineData) build(atlas &SpAtlas, anim ?SpAnimation, t f32, skin string) []SpPiece {
	p := d.pose_skin(anim, t, skin)
	mut out := []SpPiece{}
	for si in p.order {
		name := p.attach[si]
		if name == '' {
			continue
		}
		slot := d.slots[si]
		att := d.find_attachment(skin, si, name) or { continue }
		if att.kind == .other || att.kind == .path {
			continue
		}
		region := atlas.regions[att.path] or { continue }
		if region.page < 0 || region.page >= atlas.pages.len {
			continue
		}
		sc := p.colors[si]
		col := SpColor{sc.r * att.color.r, sc.g * att.color.g, sc.b * att.color.b, sc.a * att.color.a}
		if col.a <= 0 {
			continue
		}
		bw := p.world[slot.bone]
		mut piece := SpPiece{
			slot:     si
			page:     region.page
			color:    col
			additive: slot.blend == 'additive'
		}
		if att.kind == .region {
			region_geometry(att, region, bw, mut piece)
		} else {
			deform := p.deforms['${si}/${name}'] or { []f32{} }
			mesh_geometry(att, region, bw, p.world, deform, mut piece)
		}
		out << piece
	}
	return out
}

fn region_geometry(att SpAttachment, r SpRegion, w SpWorld, mut piece SpPiece) {
	rsx := att.width / r.orig_w * att.scale_x
	rsy := att.height / r.orig_h * att.scale_y
	lx := -att.width / 2 * att.scale_x + r.offset_x * rsx
	ly := -att.height / 2 * att.scale_y + r.offset_y * rsy
	lx2 := lx + f32(r.width) * rsx
	ly2 := ly + f32(r.height) * rsy
	cs := cosd(att.rotation)
	sn := sind(att.rotation)
	lxc := lx * cs + att.x
	lxs := lx * sn
	lyc := ly * cs + att.y
	lys := ly * sn
	lx2c := lx2 * cs + att.x
	lx2s := lx2 * sn
	ly2c := ly2 * cs + att.y
	ly2s := ly2 * sn
	// corners: BL, UL, UR, BR (attachment space, y up)
	corners := [lxc - lys, lyc + lxs, lxc - ly2s, ly2c + lxs, lx2c - ly2s, ly2c + lx2s, lx2c - lys,
		lyc + lx2s]
	for i := 0; i < 8; i += 2 {
		ox, oy := corners[i], corners[i + 1]
		piece.positions << ox * w.a + oy * w.b + w.wx
		piece.positions << -(ox * w.c + oy * w.d + w.wy)
	}
	x, y := f32(r.x), f32(r.y)
	if r.degrees == 90 {
		x2 := x + f32(r.height)
		y2 := y + f32(r.width)
		piece.uvs = [x2, y2, x, y2, x, y, x2, y]
	} else {
		x2 := x + f32(r.width)
		y2 := y + f32(r.height)
		piece.uvs = [x, y2, x, y, x2, y, x2, y2]
	}
	piece.indices = [0, 1, 2, 2, 3, 0]
}

fn mesh_geometry(att SpAttachment, r SpRegion, bw SpWorld, world []SpWorld, deform []f32, mut piece SpPiece) {
	n := att.uvs.len / 2
	if !att.weighted {
		for i in 0 .. n {
			mut vx := att.vertices[i * 2]
			mut vy := att.vertices[i * 2 + 1]
			if deform.len >= (i + 1) * 2 {
				vx += deform[i * 2]
				vy += deform[i * 2 + 1]
			}
			piece.positions << vx * bw.a + vy * bw.b + bw.wx
			piece.positions << -(vx * bw.c + vy * bw.d + bw.wy)
		}
	} else {
		mut bi := 0 // into att.bones
		mut vi := 0 // influence index (3 floats each in vertices, 2 in deform)
		for _ in 0 .. n {
			count := att.bones[bi]
			bi++
			mut wx := f32(0)
			mut wy := f32(0)
			for _ in 0 .. count {
				b := world[att.bones[bi]]
				bi++
				mut vx := att.vertices[vi * 3]
				mut vy := att.vertices[vi * 3 + 1]
				weight := att.vertices[vi * 3 + 2]
				if deform.len >= (vi + 1) * 2 {
					vx += deform[vi * 2]
					vy += deform[vi * 2 + 1]
				}
				wx += (vx * b.a + vy * b.b + b.wx) * weight
				wy += (vx * b.c + vy * b.d + b.wy) * weight
				vi++
			}
			piece.positions << wx
			piece.positions << -wy
		}
	}
	// region-relative uvs -> page pixels (MeshAttachment.updateRegion)
	mut u := f32(r.x)
	mut v := f32(r.y)
	if r.degrees == 90 {
		u -= r.orig_h - r.offset_y - f32(r.height)
		v -= r.orig_w - r.offset_x - f32(r.width)
		for i in 0 .. n {
			piece.uvs << u + att.uvs[i * 2 + 1] * r.orig_h
			piece.uvs << v + (1 - att.uvs[i * 2]) * r.orig_w
		}
	} else {
		u -= r.offset_x
		v -= r.orig_h - r.offset_y - f32(r.height)
		for i in 0 .. n {
			piece.uvs << u + att.uvs[i * 2] * r.orig_w
			piece.uvs << v + att.uvs[i * 2 + 1] * r.orig_h
		}
	}
	piece.indices = att.triangles.clone()
}

// constraint_key sorts constraints by their `order`; on a tie an IK constraint (c >= 0) runs before a path one.
fn constraint_key(d &SpineData, c int) i64 {
	return if c >= 0 { i64(d.iks[c].order) * 2 } else { i64(d.paths[-1 - c].order) * 2 + 1 }
}
