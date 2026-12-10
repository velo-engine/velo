# Screen, camera and draw order

## Design resolution and scale modes

The game is laid out for a **design resolution** (`width` and `height` in `app.new`, 960x540 by default). `scale_mode` fits that area to any window or phone screen. Positions, sizes, `input.mouse` and touches are all in these screen units, whatever the real resolution or pixel density.

```v
mut game := app.new(scene: 'scenes/main.scene', width: 960, height: 540, scale_mode: 'expand',
	window_width: 1280, window_height: 720) // desktop window size at startup (0 = the design size)
```

| `scale_mode` | Result on a screen with another aspect ratio |
|---|---|
| `expand` (default) | The whole design area is visible, as large as it fits. The extra room on the longer side shows more of the game. No bars, nothing cut. |
| `fit` | Exactly the design area, with black bars on the longer side. |
| `fill` | Fills the screen; the design area is cropped on the longer side. |
| `width` / `height` | The design width (or height) fills the screen; the other direction shows more or less. |
| `none` | No scaling: one unit per window point, top-left at (0, 0). This is how Velo worked before scale modes existed. |

The design area stays centered. With `expand`, a wider phone shows a bit more on the left and right. These values describe the visible area:

- `scene.view_origin`: the top-left of what is visible (can be negative).
- `scene.view_size`: the size of the visible area.
- `scene.view_center()`: its middle.

`Widget` components and the Camera use them, so a HUD stays at the real screen edges. The math is in `core.fit_screen` and is unit tested.

### Safe area

`scene.safe_insets` holds the safe area (notch, rounded corners, system bars) in screen units from the edges of the visible area. On desktop, `VELO_SAFE_AREA="left,top,right,bottom"` (window points) simulates one for testing phone layouts. F1 outlines it.

## Cameras

A `Camera` shows the world around its node. The node's world position is at the center of the screen, its rotation turns the view, and `zoom` magnifies it. Without a camera, world = screen.

A `Canvas` puts its node and everything under it in screen space. The camera does not move a Canvas, and it draws over the world. Use it for HUDs and menus.

```
node Main {
  node Cam { Camera { zoom = 1.25  follow = "World/Player"  smoothing = 6  limit_max = [960, 540] } }
  node World {
    y_sort = true                                  # lower on screen = in front
    node Player from @asset("e4a1b7c2") { }
    node Fireflies { z_index = 1  ParticleSystem { ... } }
  }
  node HUD { Canvas { } ... }
}
```

| Camera field | What it does |
|---|---|
| `zoom` | Above 1 = closer |
| `follow`, `follow_offset` | Path (from the scene root) of a node to move toward every frame, after all updates; the offset is added |
| `smoothing` | How fast the camera catches up (1/s). `0` = sticks to the target |
| `limit_min`, `limit_max` | World rectangle the view stays inside. An axis with `limit_max <= limit_min` is unlimited. A rectangle smaller than the view is centered |
| `deadzone` | `[w, h]` box around the camera in which the target moves without moving the camera |
| `look_ahead` | Seconds of the target's velocity the camera leads by; the lead fades when the target stops |
| `follow = "A/P1, A/P2"` | Several targets: the camera follows the middle of their bounding box |
| `fit_margin`, `min_zoom` | With `follow`: zoom out (down to `min_zoom`) so every target stays in view with this margin |
| `priority`, `blend_time` | With several cameras, the highest `priority` is shown (ties: the first). Changes blend over `blend_time` seconds (0 = cut) |

The enabled Camera with the highest `priority` on an active node is used (`scene.active_camera()`).

From code:

```v
cam.zoom_to(3, 0.8, ease: .cubic_out)   // eases the zoom; ease defaults to .sine_in_out
cam.shake(strength, seconds)
cam.center()
cam.visible_rect()
scene.screen_to_world(input.mouse)
scene.world_to_screen(p)
node.screen_matrix()
```

UI components (Button, ScrollView, Joystick, Widget) go through the camera themselves, so a Button in the world still responds where it is drawn. `render.hit_test(n, screen_point)` does the same.

## Draw order

- Nodes draw in tree order: the world first, then Canvas nodes.
- `z_index` moves a node, with its children, over or under others. It adds to the parent's value; equal values keep the tree order.
- `y_sort` on a node draws its children ordered by their y position (each with its whole subtree), for top-down scenes.

The editor picks the topmost node in this order, draws each Camera's frame in purple, and shows `z_index` and `y_sort` under Transform.

### Parallax

`Parallax { factor = [0.3, 0.1] }` on a node makes it move a fraction of the camera's movement:

- `1` moves with the world.
- `0.5` moves half as fast (far away).
- `0` stays fixed on the screen.
- Above `1` moves in front.

It moves the node from the position where the camera first showed it, so give a background layer its own node and keep its children's local positions. During a camera blend, it follows the blended view.

## Limitations

- One camera is shown at a time: no split screen or minimap render targets.
- The editor scene view shows the world without the camera. Play shows it through the camera.
- The WebGL runtime does not support the newer camera fields or `Parallax` yet.
- No integer-only scaling for pixel art yet. The editor always shows the design area.
