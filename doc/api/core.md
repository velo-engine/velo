# `core`

Engine-independent types: the scene graph, components, input, saved data, timing, the camera model, lighting, AI helpers and math. No graphics dependency.

## Node

| Function | Description |
|---|---|
| `Node.new(name string) &Node` | Create a node |
| `n.add_child(mut child Node) &Node` | Add a child |
| `n.insert_child(mut child Node, index int) &Node` | Insert at an index |
| `n.remove_from_parent()` | Detach from the parent |
| `n.find(path string) ?&Node` | Find a descendant by path (`A/B/C`) |
| `n.path() string` | Path from the scene root |
| `n.is_active_in_hierarchy() bool` | Active, including all parents |
| `n.add_component[T](c &T) &T` | Add a component |
| `n.add_component_dyn(c IComponent)` | Add a component through its interface |
| `n.get_component[T]() ?&T` | First component of type `T` |
| `n.get_components[T]() []&T` | All components of type `T` |
| `n.get_component_in_children[T]() ?&T` | First component of type `T` in the children |
| `n.remove_component(idx int)` | Remove by index |
| `n.world_position() Vec2` | Position in world space |
| `n.set_world_position(p Vec2)` | Set the position in world space |
| `n.world_matrix() Affine2` / `local_matrix()` | Transform matrices |
| `n.destroy()` | Destroy the node (safe during `update`) |
| `n.after(seconds, fn ())` / `n.every(seconds, fn ())` | Timers (see Timers below) |
| `n.tween() Tween` | Start a tween (see Tween below) |
| `n.kill_tweens()` | Stop all tweens of the node |

## Component

A component embeds `core.Component` and overrides any of:

```v
on_load()        // entered the scene
start()          // before the first update
update(dt f32)   // every frame
on_destroy()     // removed or scene unloaded
```

Helpers available inside components: `c.scene() &Scene`, `c.input() &Input`, `c.assets() &assets.AssetDatabase`, and `c.node` (the owning node).

## Scene

| Function | Description |
|---|---|
| `Scene.new(name string) &Scene` | Create a scene |
| `s.set_root(mut root Node)` | Set the root node |
| `s.add(mut n Node) &Node` | Add a node to the root |
| `s.find(path string) ?&Node` | Find a node by path |
| `s.instantiate(key string, mut parent Node) !&Node` | Create a prefab instance under `parent` |
| `s.change_scene(key string, opts SceneChange)` | Switch scenes, with a fade by default |
| `s.reload(opts SceneChange)` | Play the current scene again |
| `s.preload(key string)` / `s.cancel_preload()` | Decode assets in the background / drop them |
| `s.after(seconds, fn ())` | Timer on the scene root |
| `s.active_camera() ?&Camera` | The camera in use |
| `s.nav_map() ?&NavMap` | The navigation map, if any |
| `s.lighting() ?&Lighting` | The lighting, if any |
| `s.screen_to_world(p Vec2) Vec2` / `world_to_screen(p Vec2) Vec2` | Coordinate conversion |
| `s.view_center() Vec2` | Center of the visible area |
| `s.node_count() int` | Number of nodes |

Scene fields include `store` (saved data), `locale`, `profiler`, `time`, `real_time`, `dt`, `unscaled_dt`, `time_scale`, `paused`, `loading` (0..1), `view_origin`, `view_size`, `safe_insets`.

`SceneChange` options: `fade` (seconds), `color` (fade color), `progress` (show the progress bar).

## Input

| Function | Description |
|---|---|
| `i.bind(action string, bindings ...string)` | Set the bindings of an action, for example `bind('jump', 'key:space', 'pad:a')` |
| `i.add_binding(action string, b Binding)` / `clear_binding(action)` | Edit bindings |
| `i.action_down(a)` / `action_pressed(a)` / `action_released(a)` | Button-style checks |
| `i.action_value(a) f32` | Analog value of an action |
| `i.action_axis(negative, positive string) f32` | -1..1 from two actions |
| `i.action_vec2(left, right, up, down string) Vec2` | Direction, length at most 1 |
| `i.any_binding_input() ?Binding` | The input the player used last (for rebinding) |
| `i.actions_to_text() string` / `i.load_actions(text string) []string` | Save and load bindings; returns the lines it could not read |
| `i.gamepad_is_connected(pad int) bool` | Gamepad connected |
| `i.gamepad_is_down(pad int, b GamepadButton) bool` | Button held |
| `i.gamepad_was_pressed(pad int, b GamepadButton) bool` | Button pressed this frame |
| `i.gamepad_axis(pad int, a GamepadAxis) f32` | Stick or trigger value |
| `i.gamepad_connect`, `gamepad_button`, `gamepad_axis_set` | Feed gamepad state from code |

Also: `input.mouse`, `input.mouse_pressed`, `input.mouse_released`, `input.scroll`, `input.touches`, `input.pointers()`, `input.text`, `input.was_typed(key)`.

`GamepadButton` values include `.a`, `.b`, `.x`, `.y`, `.left_shoulder`, `.right_shoulder`, `.back`, `.start`, `.left_stick`, `.right_stick`, `.dpad_up`, `.dpad_down`, and the other d-pad values. `GamepadAxis` values include `.left_x` and `.left_y` (see `core/action.v` for the full list).

## Store

Saved data, shared by all scenes. Values are integers, decimals, booleans and text.

| Function | Description |
|---|---|
| `st.set_int(key, v)`, `set_f64`, `set_f32`, `set_bool`, `set_string` | Write a value |
| `st.get_int(key, default)`, `get_f64`, `get_f32`, `get_bool`, `get_string` | Read with a default |
| `st.has(key) bool`, `st.delete(key)`, `st.clear()`, `st.keys()` | Check, remove and list keys |
| `st.get_display(key) ?string` / `st.get_number(key) ?f64` | Values for data binding |
| `st.save() !`, `st.save_if_changed()` | Write to disk now, or only when something changed |

## Timers and tweens

Timers are created with `node.after`, `node.every` (cancel with `t.cancel()`) and `scene.after`.

`node.tween()` returns a `Tween` builder:

| Method | Description |
|---|---|
| `move_to`, `move_by`, `rotate_to`, `rotate_by`, `scale_to` | Transform steps |
| `value(get, set, to, seconds, ease)`, `progress(set, seconds, ease)` | Any numeric value |
| `wait(seconds)`, `delay(seconds)`, `call(fn)` | Timing and code |
| `also()` | Run the next step with the previous one |
| `repeat(times, yoyo)`, `on_complete(fn)` | Repetition and callbacks |
| `kill()`, `pause()`, `resume()`, `finish()`, `is_playing()` | Control |

Easings: `Ease` values such as `.linear`, `.quad_out`, `.back_out`, `.elastic_out`, `.bounce_out`.

## Camera

`Camera` component fields are listed in [Screen, camera and draw order](../guide/screen-camera.md). Methods:

- `cam.zoom_to(zoom f32, seconds f32, ease: .cubic_out)`
- `cam.shake(strength f32, seconds f32)`
- `cam.center()`, `cam.visible_rect()`

## Locale

`core.Locale` is the engine's translation table (see [Localization](../guide/localization.md)).

- `loc.tr(key)`, `loc.tr_args(key, args map[string]string)`, `loc.tr_n(key, n int)`
- `loc.set_language(code string) bool`, `loc.languages() []string`
- `core.plural_category(lang string, n int) string` returns `'one'`, `'few'`, `'many'` or `'other'`

## Lighting

- `Lighting` (`ambient`, `resolution`) and `Light2D` (`color`, `intensity`, `radius`, `kind`, `cone`, `flicker`). See [2D lighting](../2d/lighting.md).

## Navigation and AI

- `NavMap`: `nav_grid() &NavGrid`, `on_build` callback.
- `NavGrid`: `find_path(from, to, opts...) ![]Vec2`, `set_cost(col, row, cost)`, `block_rect(...)`, `line_clear(a, b) bool`, `can_see(from, facing, fov, range, target) bool`.
- `NavAgent`: `move_to(p) bool`, `arrived`, `on_arrive`, `sees(target, fov, range) bool`.
- `SteerAgent`: `seek`, `flee`, `arrive`, `pursue`, `evade`, `wander`, `separate`, `align`, `cohere`, `avoid`, `follow_path`, and `apply(force, dt)`.
- Behavior trees: `bt_selector`, `bt_sequence`, `bt_reactive_sequence`, `bt_action`, `bt_cond`, `bt_inverter`, `bt_succeeder`, `bt_repeat`, `bt_wait`. `BehaviorTree` component with `set_tree` and `blackboard`. `BtStatus`: `.success`, `.failure`, `.running`.
- `Fsm`: `add(name, FsmState{enter, update, exit})`, `go(name)`, `update(dt)`.

## Debugging

- `core.log_info`, `log_warn`, `log_error`, `log_debug` (message strings).
- `Console`: `register(name, help, fn)`.
- `Profiler`: `begin(scope)`, `end(scope)`.

## Math

- `Vec2`, `Vec3`, `Mat4`, `Affine2`, `Quat`, `Color`, `Circle`, `Insets`, `ScreenFit`.
- Constructors: `core.vec2(x, y)`, `core.vec3(x, y, z)`, `core.rgba(r, g, b, a)`.
- Vector methods: `length()`, `normalized()`, `mul(f)`, `dot`, `distance`, and operators `+`, `-`.
- `core.fit_screen(...)` computes the screen fit for a scale mode.
