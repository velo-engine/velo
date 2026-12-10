# Input and gamepad

Ask for what the player *means*, not for a key. Bindings are text, which makes them easy to change at runtime.

## Actions

| Binding | Meaning |
|---|---|
| `key:space` | A keyboard key |
| `pad:a` | A gamepad button (`pad:a@1` for the second gamepad) |
| `axis:left_x-` / `axis:left_x+` | A stick direction |

```v
mut in_ := c.input()
in_.bind('jump', 'key:space', 'pad:a')
in_.bind('left', 'key:a', 'key:left', 'axis:left_x-', 'pad:dpad_left')
in_.bind('right', 'key:d', 'key:right', 'axis:left_x+', 'pad:dpad_right')

if in_.action_pressed('jump') { ... }                    // also action_down, action_released
dx := in_.action_axis('left', 'right')                   // -1..1, analog on a stick (dead zone 0.2)
move := in_.action_vec2('left', 'right', 'up', 'down')   // length at most 1
```

## Rebinding screen

1. Wait for `in_.any_binding_input()`, which returns the key, button or stick the player just used.
2. Call `in_.clear_binding('jump')` and then `in_.add_binding('jump', b)`.

To save and load bindings, use `in_.actions_to_text()` and `in_.load_actions(text)`. The format is one line per action, for example `jump = key:space, pad:a`. A bad line is skipped and reported; the other lines still apply.

## Gamepads

Gamepad state is read with `input.gamepad_is_down(pad, .a)`, `gamepad_axis(pad, .left_x)` and `gamepad_is_connected(pad)`. Up to 4 gamepads are supported.

The state is filled through `gamepad_connect`, `gamepad_button` and `gamepad_axis_set`. **No platform backend calls these yet** (sokol has no gamepad API), so gamepads only work if the game feeds them itself.

## Touch and mouse

`input.mouse` is in screen units, as is every touch. The first finger also drives the mouse fields, so UI buttons and scroll views work on phones without changes. See [Screen, camera and draw order](screen-camera.md) for how screen units map to the device.

- `input.mouse_pressed` / `mouse_released` are true for one frame.
- `input.scroll` is the wheel delta for this frame.
- `input.touches` lists every finger: `id`, `pos`, `start`, and `phase` (`began`, `moved`, `stationary`, `ended`, `cancelled`).
- `input.pointers()` returns every finger plus the held mouse, so the same code works with both.

## Limitations

- Gamepad input needs the game to feed the state itself (see above).
- Android and iOS have no keyboard or gamepad backend for UI navigation yet; there, mouse and touch focus is what works.
