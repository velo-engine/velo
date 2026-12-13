# UI

UI nodes are ordinary nodes. Put them under a `Canvas` so that a camera does not move them. Without a camera, world = screen.

A `UITransform` gives a node its rectangle (`size` and `anchor`). The other UI components draw that rectangle, react to the mouse inside it, or position nodes relative to it.

```
node MoreCoins {
  UITransform { size = [160, 40] }                                  # rectangle: size + anchor
  Widget { align_right = true  right = 16  align_top = true  top = 14 }
  Panel { color = [70, 130, 220, 255]  radius = 8  border_width = 1 }
  Button { }
  node Text { Label { text = "More coins"  align = "center"  valign = "middle" } }
}
```

## Components

| Component | What it does |
|---|---|
| `UITransform` | `size` and `anchor` of the node's rectangle. Used by everything below, and for picking in the editor. |
| `Panel` | Fills the rectangle: `color`, `radius` (rounded corners when not rotated), `border_color`, `border_width`. Stops clicks from reaching UI under it unless `block_input = false`. |
| `Label` | Text (`\n` = new line). `rich = true` reads BBCode, and `bind` shows saved data (see below). `align` is left, center or right; `valign` is top, middle or bottom; also `font` and `line_spacing`. With a UITransform it aligns inside the rectangle; `wrap` breaks lines at its width; `shrink` lowers the size until the text fits. `shadow_color`/`shadow_offset` and `outline_color`/`outline_width` (alpha 0 = off) keep text readable on busy backgrounds. |
| `TextInput` | A one-line text field: click or tap to type (any language), arrows, Home/End, Backspace/Delete (held keys repeat), Enter submits, Esc or a click elsewhere stops. Fields: `text`, `placeholder`, `max_length`, `password`, `font`, `size`, colors. Poll `changed` and `submitted`, or call `focus()` and `blur()`. Phones and browsers show their keyboard while it has focus, and Esc does not quit the game then. |
| `Button` | Click (or tap with any finger) on the rectangle of its UITransform or Sprite. `btn.on_click(fn (mut b render.Button) {...})`, or poll `btn.clicked` (true for one frame). Tints the Panel or Sprite of `target` by state (`normal_color`, `hover_color`, `pressed_color`, `disabled_color`, multiplied with its own color). `interactable = false` disables it. |
| `Toggle` | With a Button on the same node: each click flips `is_on` and shows or hides the `checkmark` child. `changed` is true for that frame. `bind` keeps it in step with a saved true/false. |
| `UINav` | Keyboard and gamepad navigation of Buttons. Arrows, the d-pad or the left stick move a focus ring; Enter, Space or A press; Esc or B cancels. |
| `ProgressBar` | Draws `back_color` and a `fill_color` part for `progress` (0..1). `direction` is horizontal, vertical or radial (a circle: a ring `thickness` wide, or a pie when 0, clockwise from `start_angle` degrees past the top); `reverse` flips it. `bind` fills it from saved data. |
| `ScrollView` | Shows its `content` child through the rectangle: drag or mouse wheel, `inertia`, `elastic` edges, `clip`. `horizontal` or `vertical`; `scroll_to_top()` and `scroll_to_bottom()`. Buttons inside cancel their press once a drag starts, and are not clickable outside the viewport. |
| `Widget` | Aligns the node to the edges or center of the parent's rectangle (or the screen, if the parent has none). Left + right (or top + bottom) stretches the UITransform. Aligned to the screen, it stays inside the phone's safe area; `safe_area = false` reaches the real edges (full-bleed backgrounds). |
| `Joystick` | On-screen thumb stick. A finger (or the mouse) going down in the rectangle moves the `knob` child up to `radius` from the `base` child. Read `value` (-1..1 per axis). `floating` moves the base under the thumb. |
| `Layout` | Arranges children in a `vertical` or `horizontal` list, or a `grid` (`spacing`, `padding`, `child_align`, `columns`). `resize` grows the UITransform to fit, which a ScrollView's content needs. |

## Rich text

`Label { rich = true }` reads BBCode tags in its text:

- `[b]` bold, `[u]` underline, `[s]` strike-through
- `[color=#ffd24a]`: `#rgb`, `#rrggbb`, `#rrggbbaa`, or a name such as `red`
- `[size=32]`: pixels
- Each tag is closed by `[/tag]`. `[i]` is accepted but the font has no italic.

Wrapping, `shrink`, alignment, shadow and outline work across the styled pieces. `[[` is a literal `[`, and unknown tags are shown as written. `render.parse_rich(text)` and `render.strip_rich(text)` are available for your own code.

```
Label { rich = true  wrap = true  text = "Collect [color=#ffd24a]5 coins[/color] to open the [b]gate[/b]!" }
```

## Data binding

Labels, bars and toggles can follow saved data (`scene.store`) without code:

```
Label       { bind = "coins"  bind_format = "Coins: {}" }          # {} = the value; no format = the value alone
ProgressBar { bind = "hp"  bind_max_key = "max_hp" }               # progress = hp / max_hp  (or bind_max = 8)
Toggle      { bind = "music" }                                     # shows the saved true/false; a click writes it
```

A missing key leaves the Label's text, the bar's `progress` and the Toggle's `is_on` unchanged. `store.get_display(key)` and `store.get_number(key)` give the same values to your own code.

## Keyboard and gamepad navigation

Put a `UINav` on the UI root, or on an empty last child of it so the focus ring draws on top. It manages the Buttons below it (or below its parent, when there are none below itself).

- A direction moves the focus to the nearest Button in that direction. `wrap` wraps around; holding repeats.
- The accept key presses the focused Button. `btn.press()` does the same from code.
- Cancel sets `nav.cancelled` for one frame and calls `nav.on_cancel`.
- The mouse focuses what it hovers (`follow_mouse`), so a pointer and a gamepad can share one menu.
- It uses the input actions `ui_up`, `ui_down`, `ui_left`, `ui_right`, `ui_accept` and `ui_cancel`, bound to the arrows, d-pad, left stick, Enter/Space/A and Esc/B unless the game binds them first.

From code: `nav.focus(node)`, `nav.clear_focus()`, `nav.focused_node()`. `examples/ui` shows all of this (`v run examples/ui`).

## Clicks go to the topmost UI

Buttons, ScrollViews, Joysticks, TextInputs and Panels take the pointer in draw order (including `z_index` and Canvas). A dialog Panel over buttons blocks them. Of two overlapping buttons, only the one on top is clicked or hovered. An element still receives presses on its own children; a ScrollView can be dragged from a button inside it.

For gameplay clicks: `render.pointer_over_ui(scene, input.mouse)` reports whether the UI took the pointer, and `render.pointer_target(scene, p)` returns the element.

## Fonts

`.ttf` and `.otf` files are Font assets. Set a Label's or TextInput's `font` to one, in the Inspector or with `font = @asset("...")`, or call `label.set_font(ref)` from code. When unset, text uses the app's font (`font_path` in `app.new`).

`Input.text` holds the text typed in this frame. `input.was_typed(.backspace)` includes key repeats, for custom text fields.

## Limitations

- Text ignores rotation.
- Rich text has no italic, images or links.
- TextInput has no text selection, clipboard or IME candidate window.
- No themes or shared styles between components yet.
- A font file edited on disk needs a restart.
- Widget and Layout run in `update`, so the editor shows them at their saved positions until you press Play.
- The anchor gizmo (Y) only edits Sprite anchors.
