# 3D

`velo.render3d` adds a 3D world beneath the 2D one. Draw order each frame:

1. 2D nodes outside a Canvas (a backdrop)
2. The 3D world
3. Canvas nodes (the HUD), on top

## Setup

Install it in `main`, then use its components in `.scene` files:

```v
mut game := app.new(title: 'My 3D game', assets_dir: 'assets', scene: 'scenes/main.scene')!
render3d.install(mut game) // registers the 3D components and draws the 3D pass every frame
game.run()
```

```
node Main {
  Environment3D { sky = [150, 165, 220]  ground = [95, 85, 90]  ambient = 0.85  fog_density = 0.02 }
  node Sun { DirectionalLight3D { direction = [-0.5, -1, -0.35]  intensity = 1 } }
  node Camera {
    Transform3D { position = [0, 4, -8]  rotation = [-20, 180, 0] }
    Camera3D { fov = 55 }                                 # or target = "Hero" to look at a node
  }
  node Ground {
    Transform3D { scale = [100, 1, 100] }
    MeshRenderer3D { mesh = "grid"  grid_cells = 50  color = [90, 150, 90]  pattern = "noise" }
  }
  node Hero {
    Transform3D { }
    SkinnedModel3D { model = @asset("a3d0f8b1")  clip = "mixamo.com"  rim = 0.25 }   # an .fbx, .glb or .gltf file
  }
  node Torch {
    Transform3D { position = [3, 1.4, 2] }
    Particles3D { preset = "fire" }
    PointLight3D { color = [255, 150, 60]  intensity = 2  range = 7  flicker = 0.6 }
  }
}
```

## Conventions

- Units are **meters**. The y axis is up. Models face +z.
- `Transform3D` holds a node's 3D position, rotation (Euler angles in degrees; yaw is `rotation.y`) and scale. Nested nodes combine their transforms.
- Helpers: `render3d.world_matrix(node)`, `t.forward()`, `t.face(dir)`, `t.turn_toward(dir, deg)`.

## Components

| Component | What it does |
|---|---|
| `Transform3D` | 3D position, rotation and scale of a node |
| `Camera3D` | The view: `fov`, `near`, `far`, `target` (a node to look at). `world_to_screen` and `screen_ray` support HUD markers and picking. |
| `DirectionalLight3D` | The sun: `direction`, `color`, `intensity`. `shadows = true` turns on real-time shadow maps (`shadow_distance`, `shadow_strength`, `shadow_bias`, `shadow_resolution`). |
| `PointLight3D` | Light from the node, fading out at `range`. `flicker` for fire. A scene can have any number; each mesh is lit by the 4 that matter most to it (see [Point lights](#point-lights)). |
| `Environment3D` | Sky and ground ambient light, distance fog, and `linear_light` (see below). The background is a sky gradient in the fog color. |
| `MeshRenderer3D` | A built-in shape (`cube`, `sphere`, `cylinder`, `cone`, `capsule`, `plane`, `torus`, `ring`, `disc`, `grid`) or a model. Fields: `texture` or a built-in `pattern`, `color`, `emissive`, `emissive_strength`, `rim`, `blend` (`opaque`, `alpha`, `additive`), `unlit`, `uv_scale`, `uv_scroll`, `shadow` (blob), `cast_shadow`, `receive_shadow`, and the material fields `pbr`, `metallic`, `roughness`, `normal_map`, `metal_rough_map`, `normal_strength`. |
| `SkinnedModel3D` | An animated model. Fields: `clip`, `speed`, `looping`, `in_place` (drops the clip's root motion), `fade` (cross-fade on `play(name)`), `color`, `emissive`, `rim`, `cast_shadow`, `receive_shadow`, `pbr`, `normal_strength`. Methods: `hit_flash()`, `bone_world(name)`. |
| `BoneAttach3D` | Keeps a child node at a bone (weapons, hand effects) |
| `Particles3D` | Camera-facing particles. Presets: `fire`, `smoke`, `sparkle`, `magic`, `dust`, `explosion`, `fireflies`, `portal`, `snow`, `rain`, `heal`, `embers`. Every field can also be set by hand. `emit(n)` makes bursts at the node; `emit_at(pos, n, dir)` bursts at a world position, optionally pushed along `dir` (one emitter can serve every hit spark in a scene). |
| `Trail3D` | A ribbon left behind a moving node (dashes, swords, missiles) |
| `Terrain3D` | A heightmap ground: `size`, `resolution`, `height`, and a noise `seed`/`frequency`/`octaves` (or a grayscale `heightmap`). `flat_radius`/`flat_blend`/`flat_height` level a spot for a town. Up to four layers (`layer0`..`layer3` textures or `color0`..`color3`, repeated `tile` times) are mixed by a splat map: sand below `sand_level`, rock on slopes steeper than `rock_slope`, dirt by noise (`dirt_amount`). Methods: `height_at(x, z)`, `normal_at(x, z)`, `paint(x, z, radius, layer, strength)` and `paint_line(...)` for roads, `build()` after changing fields. Casts and receives shadows. |
| `Skybox3D` | The background sky: an equirectangular `texture` (2:1 panorama), or a procedural sky from `top`, `horizon`, `bottom`, a sun disk (`sun_size`, `sun_color`, placed by the scene's sun) and `clouds`. `rotation`, `brightness`, `tint`, `reflections` (see [Reflections](#reflections-of-the-sky)). Replaces the gradient of `Environment3D`; fog still applies to the scene. |
| `PostProcess3D` | Grades the finished picture of the 3D world (see [Post-processing](#post-processing)). Off unless a scene has one. |
| `Shockwave3D` | A growing ring that bends the picture behind it (see [Shock waves](#shock-waves)) |

## Terrain and sky

```
Node "Sky" { Skybox3D { top = [70, 130, 220]  horizon = [190, 220, 245]  clouds = 0.5 } }
Node "Ground" { Terrain3D { size = 250  resolution = 160  height = 9  seed = 7  flat_radius = 16  tile = 70
  layer0 = @asset("…grass")  layer1 = @asset("…dirt")  layer2 = @asset("…rock")  layer3 = @asset("…sand") } }
```

Keep characters on the ground with `terrain.height_at(x, z)`. Paint roads at start-up with `paint_line(x0, z0, x1, z1, 2.5, 1, 1)` (layer 1 = dirt).

## Shadows, normal maps and PBR

- **Shadows**: set `shadows = true` on the sun. Opaque meshes and skinned models cast and receive (turn off per component with `cast_shadow` / `receive_shadow`); the round blob shadows are skipped while real ones are on. If surfaces show stripes raise `shadow_bias`; if shadows detach from objects lower it; a smaller `shadow_distance` gives sharper shadows.
- **Normal maps**: `normal_map` on `MeshRenderer3D` (tangent space, OpenGL/glTF convention, green up), or a glTF model's own `normalTexture`. No tangents are needed in the mesh. Works with the cel look and with PBR.
- **PBR**: `pbr = true` switches a mesh from the cel look to Cook-Torrance GGX shading with `metallic` and `roughness` (built-in shapes) or the glTF material's factors and metallic-roughness map (models; green = roughness, blue = metallic).

```
MeshRenderer3D { mesh = "sphere"  color = [230, 190, 90]  pbr = true  metallic = 1  roughness = 0.3 }
MeshRenderer3D { mesh = "cube"  pbr = true  normal_map = @asset("d3a10020")  uv_scale = [3, 1.5] }
```

## Reflections of the sky

```
node Sky { Skybox3D { clouds = 0.5  reflections = 1 } }
node Ball { MeshRenderer3D { mesh = "sphere"  pbr = true  metallic = 1  roughness = 0.2 } }
```

With `Skybox3D.reflections` above 0, PBR meshes and skinned models mirror the sky: sharp at `roughness` 0, blurrier as it rises. 1 is as bright as the sky itself, 0 (the default) keeps the plain two-color ambient. Metals gain the most, they have no color of their own without it.

- Only the sky is mirrored, not the other objects. Indoors, or under a roof, lower it: the sky shines in there too.
- The part below the horizon shows the sky's `bottom` color. Set it close to the color of your ground.
- Cel-shaded meshes (`pbr = false`) and terrains do not change.
- The sky is blurred once, when its picture changes. A painted sky changes with the sun's direction, and painting it takes far longer than the blur, so do not turn the sun every frame: a step now and then is enough.
- The editor's scene view shows no reflections, as it shows no real shadows.

## Outlines

```
node Enemy { MeshRenderer3D { mesh = "cube"  outline_width = 3  outline_color = [255, 60, 40] } }
node Hero { SkinnedModel3D { model = @asset("a3d0f8b1")  outline_width = 2 } }
```

`outline_width` draws a line around a `MeshRenderer3D` or `SkinnedModel3D`, for the cartoon look or to mark a selection. It is off at 0, the default, and can change at any time from code.

- The width is in pixels of a screen 1080 pixels high and scales with the screen. It is the same near and far, so things in the distance may want a thinner line or none.
- It needs no `PostProcess3D` and no extra pass: the mesh is drawn a second time, a little larger. Each outlined mesh costs one more draw call (one per group when instanced) and its triangles again.
- The line is hidden where the mesh is hidden. Inside the shape, lines appear where one part stands in front of another.
- Only opaque meshes have outlines. Flat shapes (`plane`, `grid`, `disc`) have none, nor do meshes with a negative scale, unless they are `double_sided`.

## Linear light

`Environment3D { linear_light = true }` makes the 3D world add up light as it does in reality, instead of adding screen colors. Overlapping lights burn out to white much later, colors keep their hue in bright light, and PBR materials and the `aces` tone mapping work on the numbers they were made for. It is off by default, and a scene without it looks as before.

Colors and textures are still given as they look on the screen. The same light numbers give a darker and foggier picture, so set the lights up anew. A good start is:

| | Change |
|---|---|
| `DirectionalLight3D.intensity`, `PointLight3D.intensity` | about 1.8 times |
| `Environment3D.ambient` | about 1.4 times |
| `Environment3D.fog_density` | about half |

- The bands of the cel look keep their shades. `rim` is weaker on bright colors.
- Unlit meshes, the sky, particles and trails keep their colors.
- With a `PostProcess3D`, transparent things are blended in linear light too, so particles and glass look a little different. `exposure` then scales light: 2 is one stop brighter.
- Without a `PostProcess3D`, or where the GPU has no half-float targets (WebGL 1), blending stays in screen colors.

## Many copies of a mesh

Opaque `MeshRenderer3D`s that look the same are drawn together, in one draw call per mesh (instancing), also into the shadow map. Nothing has to be set up. A forest of 1500 trees made of two shapes takes about 16 draw calls.

- Copies may differ in **place, rotation, scale and `color`**. Everything else must be equal: the mesh or model, textures and pattern, `emissive`, `emissive_strength`, `rim`, the PBR fields, `uv_scale` and the current UV offset, `unlit`, `double_sided`, `receive_shadow`, and which point lights reach them.
- So vary `color` rather than `emissive` or `roughness` between copies, and keep the ranges of point lights short.
- Skinned models, terrains and transparent meshes are drawn one by one.
- `Renderer3D.draw_calls`, `shadow_draw_calls` and `instanced` show the effect; `Renderer3D.instancing = false` turns it off for comparison. In the web build `draw_calls` includes the shadow map's.

## Point lights

Every frame the renderer picks up to 4 point lights for each mesh and skinned model: the brightest ones that reach it. Lights whose range is out of sight are skipped.

- The ground and other things around the camera (a `grid`, a `Terrain3D`, a room you stand in) also get 4 lights in all, the ones that matter most near the camera. With more than 4 in view, some pools of light on the ground are missing and can appear or vanish while the camera moves. Split a large floor into several meshes (not `grid`) if it needs more.

## Post-processing

Off by default. Add one `PostProcess3D` to a scene (or to a node from code) and the 3D world is drawn into a texture first, then graded onto the window. The HUD (Canvas nodes) is drawn afterwards and is never touched.

```
node Post { PostProcess3D { exposure = 1.1  saturation = 1.15  contrast = 1.05  vignette = 0.35 } }
```

| Field | Meaning |
|---|---|
| `exposure` | Brightness before tone mapping (1) |
| `tonemap` | How light brighter than white fits the screen. `soft` (default) bends only the bright end and keeps the other colors; `aces` is the film curve, with more contrast everywhere; `none` cuts it off. |
| `contrast`, `saturation` | 1 = unchanged; saturation 0 = gray |
| `tint` | Multiplies the picture |
| `temperature` | -1 (cold, blue) to 1 (warm, orange); gray keeps its brightness |
| `lift`, `gamma`, `gain` | Grading of the dark, middle and bright parts (see below) |
| `lut`, `lut_strength` | A look-up table from an image editor (see below), and how much of it (0..1) |
| `bloom`, `bloom_threshold`, `bloom_spread` | Bright things glow (see below). `bloom` is the strength, 0 = off |
| `vignette`, `vignette_radius`, `vignette_color` | How strong the corners are covered (0..1), where that starts (0 = middle, 1 = corners) and with which color |
| `vignette_softness`, `vignette_roundness` | How it fades: from a hard edge (0) to all the way into the corners (1, the default); from as wide as the screen (0, the default) to a circle (1) |
| `vignette_center` | Its middle on the screen, `[0, 0]` = top left, `[0.5, 0.5]` = the default |

### Color grading

```
node Post { PostProcess3D { temperature = 0.2  lift = [0, 14, 26]  gain = [255, 240, 215] } }
```

`lift` is light added to black and `gain` is the color white becomes, so a bluish `lift` with a warm `gain` gives the teal-and-orange look of films. `gamma` above 1 brightens the middle tones. They work after the tone mapping, on the colors of the screen.

For anything more, use a look-up table:

1. Make a neutral one: `render3d.neutral_lut(16)` returns the pixels of a 256x16 image (`neutral_lut(32)`: 1024x32). Any neutral strip whose first pixel (top left) is black, with red growing to the right and green downward, works too.
2. Paste it into a screenshot of the game, change the colors of both with an image editor, and cut the strip out again.
3. Save it as PNG (never JPEG) in the assets and set it as `lut`. An image of another size is reported and ignored.

### Bloom

```
node Post { PostProcess3D { bloom = 0.6 } }
node Lamp { MeshRenderer3D { mesh = "sphere"  color = [255, 180, 80]  emissive = [255, 180, 80]  emissive_strength = 4 } }
```

- `bloom_threshold` is how bright a thing must be to glow: 1 is the white of the screen, 0.9 the default. `bloom_spread` goes from a tight glow (0) to a wide one (1).
- `MeshRenderer3D.emissive_strength` multiplies `emissive`. Above 1 the mesh is brighter than white and glows more.
- In daylight, white ground and bright sky are over the default threshold and the picture washes out. Raise `bloom_threshold` to about 1.6 and give the lamps an `emissive_strength` of about 4: then only they glow.
- It looks best with `linear_light`, where the glow keeps its color.
- Where the GPU has no half-float targets (WebGL 1) nothing is brighter than white: thresholds above 0.85 count as 0.85, and the glow is weaker.
- It costs up to 13 small passes, the largest at half the size, and about 3 bytes of GPU memory per pixel.

### Shock waves

```
node Boom { Transform3D { position = [0, 1, 0] }  Shockwave3D { radius = 8  duration = 0.7 } }
```

A `Shockwave3D` sends a ring out from its node that bends the picture behind it. Keep one in the scene with `autoplay = false` and call `wave.play_at(pos)` for every explosion, or let a prefab play its own.

- `radius` and `thickness` are in meters, `duration` in seconds, `strength` (0..1) is how far the picture is bent. `color` adds a shine to the ring, as strong as its alpha: on a plain sky or wall, bending alone cannot be seen. `looping` repeats it.
- It works without a `PostProcess3D`, but draws through the same texture: an active `Shockwave3D` costs that pass and its memory even while no wave runs.
- The screen shows up to 4 waves at once, the youngest ones. They are drawn over everything, also over things in front of them.

### Notes

- Set `enabled = false` on the component to switch it off at run time, e.g. from a quality setting; the texture's memory is given back.
- The texture holds half floats where the GPU can render them, so highlights above white survive until tone mapping; otherwise it is rgba8. It keeps the window's anti-aliasing (`msaa`) on desktop and mobile. The web build anti-aliases the 3D world the same way (see [WebGL](../platforms/webgl.md)).
- `soft` also lowers pure white a little (to about 93%) to leave room for brighter light. Use `none` for a scene that must keep exact whites.
- It costs one more full-screen pass and, with 4x MSAA, about 56 bytes of GPU memory per pixel. Measure on a low-end phone before shipping with it on.

## Models and skinned animation

See [models-and-animation.md](models-and-animation.md) for FBX and glTF/GLB import, skinning and clips.

## Demo

`v run examples/demo3d` shows an FBX hero, slimes, drones, a golem, echo runners, fire, magic and a portal. The WebGL runtime runs the same demo in a browser (see [WebGL](../platforms/webgl.md)).

## Limitations

- Shadows are one directional shadow map (the first sun with `shadows`) around the camera; point lights cast none. Transparent meshes neither cast nor receive them. The editor's scene view draws no shadow maps and no post-processing.
- Post-processing has no blur or depth effects yet.
- PBR meshes mirror only the sky (see [Reflections](#reflections-of-the-sky)), not each other.
- One UV set per mesh.
- ASCII FBX is not read. glTF is read without Draco compression or morph targets.
- The editor's scene view does not show the 3D world.
