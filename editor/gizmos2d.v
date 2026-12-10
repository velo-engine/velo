module editor

import gg
import math
import velo.core

// Scene view helpers for the 2D components that draw nothing by themselves:
//   Light2D   a bulb at its center; selected: its radius (point) or its cone (spot)
//   NavMap    selected (or a NavAgent selected): the grid with the blocked cells in red
//   NavAgent  a ring with the direction it faces; its path while playing
//   Parallax  selected: its factor next to the node
// Nodes without a rectangle or an outline are picked by their center (see pick_center).

const c_light2d = gg.Color{255, 220, 120, 230}
const c_nav = gg.Color{90, 200, 255, 200}

// draw_component_gizmos walks the tree; `view` maps world to the window.
fn (e &Editor) draw_component_gizmos(n &core.Node, view core.Affine2, sel &core.Node, nav_on bool) {
	if !n.active {
		return
	}
	m := view.mul(n.world_matrix())
	c := m.position()
	is_sel := voidptr(n) == voidptr(sel)
	if l := n.get_component[core.Light2D]() {
		col := gg.Color{l.color.r, l.color.g, l.color.b, 230}
		e.ui.ctx.draw_circle_filled(c.x, c.y, 5, col)
		e.ui.ctx.draw_circle_empty(c.x, c.y, 8, c_light2d)
		for i in 0 .. 6 {
			a := f64(i) * math.pi / 3
			d := core.vec2(f32(math.cos(a)), f32(math.sin(a)))
			e.ui.ctx.draw_line(c.x + d.x * 10, c.y + d.y * 10, c.x + d.x * 13, c.y + d.y * 13,
				c_light2d)
		}
		if is_sel {
			sc := m.scale()
			rad := l.radius * f32(math.max(math.abs(sc.x), math.abs(sc.y)))
			ring := gg.Color{col.r, col.g, col.b, 150}
			if l.kind == 'spot' {
				rot := f64(m.rotation_deg()) * math.pi / 180
				half := f64(l.cone) * math.pi / 360
				mut pts := [c]
				for i in 0 .. 25 {
					a := rot - half + 2 * half * f64(i) / 24
					pts << c + core.vec2(f32(math.cos(a)), f32(math.sin(a))).mul(rad)
				}
				e.draw_polyline(pts, true, ring, 1.5)
			} else {
				e.draw_polyline(circle_points(c, rad, 64), true, ring, 1.5)
			}
		}
	}
	if nav := n.get_component[core.NavMap]() {
		if (is_sel || nav_on) && nav.grid != unsafe { nil } {
			e.draw_nav_grid(nav.grid, view)
		}
	}
	if a := n.get_component[core.NavAgent]() {
		e.draw_polyline(circle_points(c, 9, 20), true, c_nav, if is_sel { 2 } else { 1 })
		f := a.facing.normalized()
		e.thick_line(c, c + f.mul(16), c_nav, 2)
		if a.moving && a.path.len > 0 {
			mut prev := c
			for i in a.index .. a.path.len {
				p := view.apply(a.path[i])
				e.thick_line(prev, p, gg.Color{90, 200, 255, 140}, 1.5)
				e.ui.ctx.draw_circle_filled(p.x, p.y, 3, c_nav)
				prev = p
			}
		}
	}
	if is_sel {
		if p := n.get_component[core.Parallax]() {
			e.ui.text(c.x + 10, c.y + 8, 'parallax ×${fmt_f(p.factor.x)}, ${fmt_f(p.factor.y)}',
				c_dim)
		}
	}
	for ch in n.children {
		e.draw_component_gizmos(ch, view, sel, nav_on)
	}
}

fn (e &Editor) draw_nav_grid(g &core.NavGrid, view core.Affine2) {
	cell := g.cell
	o := g.origin
	block := gg.Color{230, 80, 70, 70}
	for row in 0 .. g.rows {
		for col in 0 .. g.columns {
			if g.is_blocked(col, row) {
				p := o + core.vec2(f32(col) * cell.x, f32(row) * cell.y)
				e.fill_quad(view, p.x, p.y, cell.x, cell.y, block)
			}
		}
	}
	// the grid lines, only when the cells are big enough to see
	if cell.x * e.zoom >= 6 {
		line := gg.Color{90, 200, 255, 40}
		for col in 0 .. g.columns + 1 {
			a := view.apply(o + core.vec2(f32(col) * cell.x, 0))
			b := view.apply(o + core.vec2(f32(col) * cell.x, f32(g.rows) * cell.y))
			e.ui.ctx.draw_line(a.x, a.y, b.x, b.y, line)
		}
		for row in 0 .. g.rows + 1 {
			a := view.apply(o + core.vec2(0, f32(row) * cell.y))
			b := view.apply(o + core.vec2(f32(g.columns) * cell.x, f32(row) * cell.y))
			e.ui.ctx.draw_line(a.x, a.y, b.x, b.y, line)
		}
	}
	e.draw_quad(view, o.x, o.y, f32(g.columns) * cell.x, f32(g.rows) * cell.y, c_nav)
}

// any_nav_selected: a NavAgent (or its map) is selected, so the nav grid is shown.
fn (e &Editor) nav_selected() bool {
	if !e.doc.has_selection() {
		return false
	}
	if _ := e.doc.selected.get_component[core.NavAgent]() {
		return true
	}
	return false
}

// pick_center: the node whose center is nearest the screen point `m` (within a few pixels), for nodes that
// draw nothing clickable: lights, nav agents, empty groups.
fn (e &Editor) pick_center(n &core.Node, view core.Affine2, m core.Vec2, mut best Pick3) {
	if !n.active {
		return
	}
	if n.parent != unsafe { nil } {
		p := view.mul(n.world_matrix()).position()
		d := p.distance(m)
		if d < best.t {
			best.t = d
			best.node = unsafe { n }
		}
	}
	for ch in n.children {
		e.pick_center(ch, view, m, mut best)
	}
}
