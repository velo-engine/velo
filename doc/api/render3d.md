# `render3d`

3D rendering and components. See [3D](../3d/README.md) for the scene setup and the component fields.

## Setup

```v
mut game := app.new(assets_dir: 'assets', scene: 'scenes/main.scene')!
render3d.install(mut game)   // registers the 3D components and draws the 3D pass every frame
game.run()
```

## Components

| Component | Purpose |
|---|---|
| `Transform3D` | Position, rotation (Euler degrees) and scale. Methods: `forward()`, `face(dir)`, `turn_toward(dir, deg)`. |
| `Camera3D` | View: `fov`, `near`, `far`, `target`. Methods: `world_to_screen`, `screen_ray`. |
| `DirectionalLight3D` | `direction`, `color`, `intensity` |
| `PointLight3D` | `color`, `intensity`, `range`, `flicker` (each mesh is lit by the 4 that matter most to it) |
| `PostProcess3D` | `exposure`, `tonemap`, `contrast`, `saturation`, `tint`, `vignette`, `vignette_radius`, `vignette_softness`, `vignette_roundness`, `vignette_center`, `vignette_color`, `temperature`, `lift`, `gamma`, `gain`, `lut`, `lut_strength`, `bloom`, `bloom_threshold`, `bloom_spread` |
| `Shockwave3D` | `radius`, `thickness`, `duration`, `strength`, `color`, `autoplay`, `looping`. Methods: `play()`, `play_at(pos)` |
| `Environment3D` | `sky`, `ground`, `ambient`, `fog_density`, fog color, `linear_light` |
| `Skybox3D` | `texture`, or `top`, `horizon`, `bottom`, `sun_size`, `sun_color`, `clouds`, `cloud_color`, `seed`; `rotation`, `brightness`, `tint`, `reflections` |
| `MeshRenderer3D` | `mesh` or `texture`/`pattern`, `color`, `emissive`, `emissive_strength`, `rim`, `blend`, `unlit`, `uv_scale`, `uv_scroll`, `shadow`, `grid_cells`, `outline_width`, `outline_color` |
| `SkinnedModel3D` | `model`, `clip`, `speed`, `looping`, `in_place`, `fade`, `outline_width`, `outline_color`. Methods: `play(name)`, `clips()`, `hit_flash()`, `bone_world(name) ?Mat4`, `update(dt)`. |
| `BoneAttach3D` | Keeps a child at a bone of a SkinnedModel3D |
| `Particles3D` | `preset`, plus every particle field; `emit(n)` |
| `Trail3D` | A ribbon behind a moving node |

## Functions

| Function | Description |
|---|---|
| `render3d.install(mut app.App)` | Register the components and the 3D pass |
| `render3d.world_matrix(n &core.Node) Mat4` | A node's world transform |

## Types

- `Renderer3D`: the 3D renderer, used by `install`.
- `ViewOptions`: options for the 3D view.
