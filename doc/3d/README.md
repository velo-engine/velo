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
| `DirectionalLight3D` | The sun: `direction`, `color`, `intensity` |
| `PointLight3D` | Light from the node, fading out at `range`. `flicker` for fire. Up to 4 at once. |
| `Environment3D` | Sky and ground ambient light, and distance fog. The background is a sky gradient in the fog color. |
| `MeshRenderer3D` | A built-in shape (`cube`, `sphere`, `cylinder`, `cone`, `capsule`, `plane`, `torus`, `ring`, `disc`, `grid`) or a model. Fields: `texture` or a built-in `pattern`, `color`, `emissive`, `rim`, `blend` (`opaque`, `alpha`, `additive`), `unlit`, `uv_scale`, `uv_scroll`, `shadow`. |
| `SkinnedModel3D` | An animated model. Fields: `clip`, `speed`, `looping`, `in_place` (drops the clip's root motion), `fade` (cross-fade on `play(name)`), `color`, `emissive`, `rim`. Methods: `hit_flash()`, `bone_world(name)`. |
| `BoneAttach3D` | Keeps a child node at a bone (weapons, hand effects) |
| `Particles3D` | Camera-facing particles. Presets: `fire`, `smoke`, `sparkle`, `magic`, `dust`, `explosion`, `fireflies`, `portal`, `snow`, `rain`, `heal`, `embers`. Every field can also be set by hand. `emit(n)` makes bursts. |
| `Trail3D` | A ribbon left behind a moving node (dashes, swords, missiles) |

## Models and skinned animation

See [models-and-animation.md](models-and-animation.md) for FBX and glTF/GLB import, skinning and clips.

## Demo

`v run examples/demo3d` shows an FBX hero, slimes, drones, a golem, echo runners, fire, magic and a portal. The WebGL runtime runs the same demo in a browser (see [WebGL](../platforms/webgl.md)).

## Limitations

- No real-time shadow maps. Round blob shadows are used instead.
- No normal maps and no PBR materials.
- One UV set per mesh.
- ASCII FBX is not read. glTF is read without Draco compression, morph targets or PBR maps.
- The editor's scene view does not show the 3D world.
