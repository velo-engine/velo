# Sprites, sliced and tiled frames, and shaders

## Sprite

A `Sprite` draws a texture asset. Its frame fills `size`, and its `draw_mode` decides how.

| `draw_mode` | Result |
|---|---|
| `simple` (default) | Stretches the whole frame to `size`. |
| `sliced` | 9-slice: `border_left`, `border_top`, `border_right`, `border_bottom` (texture pixels) cut the frame into a 3x3 grid. Corners keep their size; edges and center stretch. Use for panels, buttons and speech bubbles at any size. |
| `tiled` | Repeats the frame to fill `size`; the last row or column is cropped. With borders, the corners stay fixed and the edges and center repeat. |

```
Sprite { texture = @asset("9a51ce07")  size = [150, 56]  draw_mode = "sliced"
         border_left = 8  border_top = 8  border_right = 8  border_bottom = 8  pixel_scale = 2 }
Sprite { texture = @asset("3e7d5a10")  size = [144, 36]  draw_mode = "tiled"  pixel_scale = 1.5 }
```

- `pixel_scale` is world units per texture pixel, for the borders and the tile repeat.
- `fill_center = false` draws only the border ring.
- If `size` is smaller than two borders, the borders shrink proportionally.
- Sliced and tiled sprites are drawn as a batch of quads. They rotate, scale, flip and tint (Button) like any sprite. `sprite.quads()` returns the pieces.

In the editor, the Inspector shows the frame with its border lines (drag them to set the borders). The scene view draws the lines on the selected sprite, and the **U** Size tool resizes it.

### Sprite sheets and animation

`frame_width` and `frame_height` in the texture's `.meta` define a sprite sheet. `SpriteAnimator { fps = 10 }` plays its frames. For state-based animation, see [animation.md](animation.md).

## Shader effects

A Sprite can draw through a GLSL effect: a `.glsl` asset with a function that returns each pixel's color.

```glsl
// shaders/flash.glsl: mixes the sprite toward PARAM_COLOR by PARAMS.x (hit flash)
vec4 effect(vec4 color, vec2 uv) {        // color: the Sprite's tint (0..1); uv: texture coordinates
    vec4 c = texel(uv) * color;            // texel(uv): the sprite's texture
    return vec4(mix(c.rgb, PARAM_COLOR.rgb, PARAMS.x), c.a);
}
```

```
Sprite { texture = @asset("c0149b7d")  shader = @asset("a7c35e01")  shader_params = [2.5, 0.25]  shader_color = [255, 255, 230, 220] }
```

Built-in names:

| Name | Meaning |
|---|---|
| `TIME` | Seconds of scene time (real time under an `unscaled_time` node). Animates in the editor too. |
| `TEXTURE_SIZE` | Texture size in pixels (one texel is `1.0 / TEXTURE_SIZE`). |
| `FRAME_RECT` | The current frame's UV rectangle (u0, v0, u1, v1), for effects local to one frame of a sheet. |
| `PARAMS` | `vec2`, the Sprite's `shader_params`. |
| `PARAM_COLOR` | `vec4` (0..1), the Sprite's `shader_color`. |

Helper functions and constants may sit next to `effect`.

From code: `sprite.set_shader(ref)` (an empty ref turns the effect off). `shader_params` and `shader_color` can be changed at any time, for example tweened for a flash.

Editing the file reloads it in the running game and in the editor. A shader that does not compile prints the error, and the sprite draws without it.

### Portability

The same file runs on every backend. It is wrapped as GLSL 4.1 (desktop OpenGL), GLSL ES 3.0 (Android and `velo build web`), WebGL 1/2 (`velo build webgl`), and Metal (macOS and iOS). For Metal, the code becomes the body of a Metal struct, with typedefs and helpers for GLSL's `vec*`/`mat*`, `mod`, `atan(y, x)`, `inversesqrt` and `dFdx`. See `render/shader.v`.

## Limitations

- Sprites only (all draw modes). Fragment effects only: no vertex shaders, extra textures or render targets.
- Keep to GLSL that Metal also accepts: no `uniform`, `in` or `out` declarations, no `out`/`inout` parameters, no arrays, and sample with `texel()` rather than `texture()`.
- Windows' optional D3D11 backend (`-d sokol_d3d11`) draws without shaders.
