# Animation

Velo has three kinds of 2D animation:

1. **Sprite sheets** with `SpriteAnimator`: play frames at a fixed rate.
2. **State machines** with `Animator` and a `.anim` file: switch between clips based on parameters.
3. **Skeletal animation** with `Kine2D`: play Kine2D or Spine 4.2 exports.

## Sprite sheets

```
node Coin {
  Sprite { texture = @asset("c0149b7d") }
  SpriteAnimator { fps = 10 }
}
```

The texture's `.meta` must define `frame_width` and `frame_height`.

## State machine (`.anim`)

For a character with several animations, describe the states and the switching rules in a text asset instead of writing `if` chains. The graph drives the sprite-sheet frames (`Animator`), or a Kine2D rig through its `controller` field:

```
# hero.anim
default = idle
state idle  frames=0-3   fps=8  loop
state run   frames=4-9   fps=12 loop
state jump  frames=10-12 fps=10 once  event=11:land_dust
any  -> jump  when trigger jump              # from every state; listed first, so it wins
idle -> run   when speed > 0.1
run  -> idle  when speed <= 0.1
jump -> idle  when finished and grounded
```

```
Sprite   { texture = @asset("hero.png") }          # frame size from hero.png.meta
Animator { graph = @asset("hero.anim") }           # Kine2D { controller = @asset("goblin.anim") ... } uses clip=<animation name>
```

```v
mut anim := c.node.get_component[render.Animator]()!
anim.params().set_float('speed', velocity.length())    // also set_bool, set_int
anim.params().set_bool('grounded', on_ground)
anim.params().trigger('jump')                          // one-shot, consumed by the transition that uses it
anim.on_event = fn (name string) { ... }               // or poll anim.params().take_events()
```

### States

- `frames=a-b`: the frame range (default: the whole sheet).
- `clip=Name`: a Kine2D clip.
- `fps=` and `speed=` (time scale).
- `loop` or `once`.
- `event=<frame>:<name>`: any number of events. Each fires once per pass; a frame-0 event fires when entering the state.

### Conditions

Conditions are joined with `and`:

- `param > 0.5` (operators `>= < <= == !=`)
- `grounded` or `not grounded`
- `trigger jump`
- `finished`: a `once` clip reached its end. The last frame is shown for one update first.
- `time >= 0.4`: seconds in the current state.

### Behavior

- Transitions are tried in file order, one per update. Order matters.
- `any` transitions skip the state that is already playing.
- `force('state')` jumps to a state at once. `state_name()` returns the current state.
- Editing the `.anim` file while the game runs reloads it and keeps the parameters and the playing state. A mistake in the file is reported once, and the old machine keeps running.
- Errors name the line, for example `line 4: unknown state option "fsp=8"`.

## Kine2D

The optional `kine2d` module plays skeletal animations made in the Kine2D editor. Its **BUILD** button writes `<name>.skel.json`, `<name>.atlas.json` and `<name>.png`. Copy all three into the assets folder, register the component (`kine2d.register_builtins(mut r)`, see `examples/kine2d/main.v`), and point a `Kine2D` at the two JSON files:

```
node Goblin {
  position = [790, 440]                       # where the editor's canvas center was
  scale = [-1.6, 1.6]                         # negative x = mirrored
  Kine2D { data = @asset("4b1e0c11")  atlas = @asset("4b1e0c12")  animation = "idle" }
}
```

| Field | What it does |
|---|---|
| `data`, `atlas` | The `.skel.json` and `.atlas.json` text assets. The atlas image is found next to the atlas file. |
| `animation` | Clip to play (`''` = the first one). Changing it restarts from frame 0. |
| `skin` | Skin ID or name (`''` = the skin active when exporting) |
| `speed`, `playing`, `looping`, `color` | Playback rate (negative plays backwards), pause, loop or stop at the end, tint |
| `canvas_size` | The editor canvas size the rig was built on. `0` = the export's `canvasSize` (800x600 if it has none). |

From code:

```v
k.play('attack', false)       // then poll k.finished (true once a non-looping clip reached its end)
k.animations()
k.skins()
k.current_animation()
k.duration()
k.time
```

The sample's `PlayOnce` (`examples/kine2d/controls.v`) plays a clip once, then returns to the clip it interrupted.

### Inverse kinematics

A skeleton may list two-bone (or one-bone) IK constraints in a top-level `"ik"` array. They are solved every frame, in order, after the keys. Kine2D bones have no length, so a chain ends at the pivot of `end` (default: the first bone under the chain's last bone):

```json
"ik": [{"name": "leg_r", "bones": ["thigh_r", "shin_r"], "end": "foot_r", "target": "foot_r_ik",
        "mix": 1, "bendPositive": false, "alignEnd": true}]
```

- `bones` are turned, carrying every bone under them, so `end` reaches the `target` bone. The target is keyed like any other bone, for example to plant a foot on the ground.
- `bendPositive` (default true) puts the middle joint clockwise on screen of the root-to-target line.
- `alignEnd` gives the end bone the target's rotation, for a foot flat on the ground.
- `mix` blends from the keyed pose (0) to the solved pose (1).

Targets can follow the game from code:

```v
k.set_ik_target_world('leg_r', ground_point)   // or set_ik_target(name, p) in the node's space (pixels, y down)
k.set_ik_mix('arm', 0.5)                       // < 0 = the export's mix again
k.clear_ik_target('leg_r')                     // back to the keyed target bone
hand := k.bone_point('hand_r') or { ... }      // a bone's pivot this frame (IK applied), node space
```

`k.pose()` returns every bone's pose for this frame with IK applied. `k.ik_constraints()` returns the constraint names.

### Supported features

Region and mesh attachments, weighted meshes (skinning), mesh deform keys, bezier and easing curves on position and rotation keys, scale keys, skins, attachment switching (display index keys), and draw order keys. Editing the exported files hot reloads them.

Kine2D draws textured triangles through the renderer's `render.MeshDrawable` hook. Any component with a `meshes() []render.TexturedMesh` method is drawn the same way.

### Spine 4.2 exports

Spine JSON (`"skeleton": {"spine": "4.2.x"}`) plays directly. Point `data` at the Spine JSON and `atlas` at its text `.atlas`. Both the old (`xy`/`size`/`orig`/`offset`) and the 4.x (`bounds`/`offsets`) atlas forms are read, including rotated regions and several pages. Pages may be PNG or lossless WebP (`velo.webp`, pure V; lossy WebP is rejected). `skin` selects a Spine skin, falling back to `default`.

Applied: bone rotate, translate, scale and shear; slot attachment; rgba, rgb and alpha; draw order and 4.2 deform timelines; linear, stepped and bezier curves; all bone inherit modes; 1- and 2-bone IK (with mix and bendPositive keys); region, weighted mesh and linked-mesh attachments; additive blending.

Not applied (listed in `SpineData.skipped` when a file uses them): transform, path and physics constraints; IK softness, stretch and compress; clipping; sequences; tint black; events; multiply and screen blending.

`tests/spine42_test.v` checks real packs. Poses match the official spine-core 4.2 runtime within 0.01 px.

## Limitations

- State machines: a switch is a cut. Cross-fading, blend trees and layers are not available, and there is no graph editor in the Velo editor.
- The WebGL runtime does not know `Animator` or `controller` yet.
- Kine2D exports: IK mix and bend keys, IK stretch and softness, transform and physics constraints, and event keys are not applied. Bake them into keys.
- Only the JSON skeleton export (`.skel.json`) is read, not the binary `.skel.bin`.
- The editor cannot click-select a skeleton in the scene view. Select it in the Hierarchy.
