# 2D lighting

`Lighting` makes the world dark, and every `Light2D` adds light to it.

```
node Level {
  Lighting { ambient = [28, 34, 70, 255] }                      # the darkness: black = pitch dark, white = no effect
  node Torch { position = [300, 250]  Light2D { color = [255, 170, 80, 255]  radius = 190  flicker = 0.3 } }
  node Lamp  { position = [860, 90]  rotation = 120  Light2D { kind = "spot"  cone = 55  radius = 380 } }
  node HUD   { Canvas { } ... }                                 # not darkened
}
```

## Fields

| Field | What it does |
|---|---|
| `Lighting.ambient` | Light everywhere, as a color. The first enabled `Lighting` on an active node counts. |
| `Lighting.resolution` | The light map is `1/resolution` of the window. 4 = quarter size (soft and cheap); 1 = full size. |
| `Light2D.color`, `intensity` | Color of the light. Above 1 it burns brighter (the light is drawn more than once). |
| `Light2D.radius` | World units. The light fades smoothly to 0 at the edge and follows the node's scale. |
| `Light2D.kind`, `cone` | `point`, or `spot`, which shines along the node's +x axis (turn the node to aim it), with this opening angle in degrees. |
| `Light2D.flicker` | 0..1: how much the intensity wobbles (torches, candles). |

## How it works

Each frame the lights are added together on top of the ambient color, in a small off-screen light map. The world drawn so far is then multiplied by that map with one full-screen quad. This happens just before the first Canvas node, so HUDs and menus stay bright. The same code runs on Metal, OpenGL, GLES (Android) and WebGL.

`examples/lights` is a night scene with a flickering torch, a spot light, and a light that follows the mouse (`v run examples/lights`).

## Limitations

- No shadows: lights shine through walls.
- No normal maps.
- The world is multiplied by the light map, so it cannot be brightened beyond its own colors.
- Lights do not show in the editor's scene view. Play shows them.
- One light map for the whole scene, so a `Lighting` cannot be limited to part of it.
- No post-processing (bloom, blur, color grading) yet. That needs the whole frame rendered to a texture.
- The WebGL runtime (`velo build webgl`) has no lighting.
