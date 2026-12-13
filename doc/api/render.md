# `render`

Drawing and UI components on top of `gg`. Components are added in `.scene` files and configured in the editor; the functions below are for code.

## Visual components

| Component | Main fields and methods |
|---|---|
| `Sprite` | `texture`, `size`, `flip_x`, `flip_y`, `draw_mode`, `border_*`, `pixel_scale`, `fill_center`, `shader`, `shader_params`, `shader_color`, `set_shader(ref)`, `quads()` |
| `SpriteAnimator` | `fps`, `play(name)`, frame control for sprite sheets |
| `Animator` | `graph`, `params()`, `force(state)`, `state_name()`, `on_event` |
| `Label` | `text`, `text_key`, `align`, `valign`, `wrap`, `shrink`, `rich`, `bind`, `set_font(ref)`, shadow and outline fields |
| `Panel` | `color`, `radius`, `border_color`, `border_width`, `block_input` |
| `TileMap` | `tileset`, `columns`, `rows`, `tile_size`, `tiles`, `layout`, `rules`, `terrain`; methods `get`, `set`, `fill_rect`, `flood_fill`, `clear`, `resize`, `set_terrain`, `world_to_cell`, `tile_at`, `cell_center`, `neighbors`, `solid_boxes` |
| `ParticleSystem` | `play()`, `stop()`, `emit(n)`, `clear()`, `replay()`, `alive()`, `is_done()`, `set_texture(ref)`, `apply_preset(name)` |
| `UITransform` | `size`, `anchor` |

## UI components

| Component | Main fields and methods |
|---|---|
| `Button` | `target`, colors per state, `interactable`, `clicked`, `on_click(fn)`, `press()` |
| `Toggle` | `is_on`, `changed`, `bind`, `checkmark` |
| `TextInput` | `text`, `placeholder`, `max_length`, `password`, `changed`, `submitted`, `focus()`, `blur()` |
| `ProgressBar` | `progress`, `direction`, `reverse`, `thickness`, `start_angle`, `bind`, `bind_max`, `bind_max_key` |
| `ScrollView` | `content`, `horizontal`, `vertical`, `inertia`, `elastic`, `clip`, `scroll_to_top()`, `scroll_to_bottom()` |
| `Layout` | `vertical`, `horizontal`, `grid`, `spacing`, `padding`, `child_align`, `columns`, `resize` |
| `Widget` | `align_left`, `align_right`, `align_top`, `align_bottom`, `left`, `right`, `top`, `bottom`, `safe_area` |
| `Joystick` | `base`, `knob`, `radius`, `floating`, `value` |
| `UINav` | `follow_mouse`, `wrap`, `focus(node)`, `clear_focus()`, `focused_node()`, `cancelled`, `on_cancel` |

## Functions

| Function | Description |
|---|---|
| `render.fade_to(mut node, alpha f32, seconds f32, ease)` | Tween the alpha of a node's visual |
| `render.color_to(mut node, color, seconds, ease)` | Tween the tint of a node's visual |
| `render.hit_test(n, screen_point) bool` | Whether a point hits the node |
| `render.pointer_over_ui(scene, p) bool` | Whether the UI takes a pointer position |
| `render.pointer_target(scene, p)` | The UI element under a pointer |
| `render.parse_rich(text)` / `render.strip_rich(text)` | Parse or remove BBCode tags |
| `render.particle_preset_names() []string` | Names of the particle presets |
| `render.blob_masks()` | The 47 blob-terrain masks |

## Interfaces

| Interface | Purpose |
|---|---|
| `render.Previewable` | `preview(dt f32)`: the editor calls it to preview a component |
| `render.MeshDrawable` | `meshes() []render.TexturedMesh`: a component draws textured triangles |
| `render.DebugShape` | `debug_outline()`, `debug_color()`: drawn in F1 and in the editor |

`TexturedMesh` holds vertices, texture coordinates, optional per-vertex colors, the texture and an `additive` flag.
