# `kine2d`

Plays skeletal animations exported from the Kine2D editor and from Spine 4.2. See [Animation](../2d/animation.md) for the fields.

Register the component with `kine2d.register_builtins(mut r)`.

## Kine2D component

Fields: `data`, `atlas`, `animation`, `skin`, `speed`, `playing`, `looping`, `color`, `canvas_size`.

| Method | Description |
|---|---|
| `k.play(name string, looping bool)` | Play a clip. Use `''` to restart the current one. |
| `k.finished bool` | True once a non-looping clip reached its end |
| `k.animations() []string` / `k.skins() []string` | Names of the clips and skins |
| `k.current_animation() string` | The clip now playing |
| `k.duration() f32` | Length of the current clip |
| `k.time` | Current time in seconds |
| `k.set_ik_target(name string, p Vec2)` / `set_ik_target_world(name, p)` | Move an IK target |
| `k.set_ik_mix(name string, mix f32)` | Set the IK mix; negative = the export's value |
| `k.clear_ik_target(name string)` | Return the target to its keyed bone |
| `k.bone_point(name string) ?Vec2` | A bone's pivot this frame, in node space |
| `k.pose() Pose` | Every bone's pose this frame, with IK applied |
| `k.ik_constraints() []string` | Names of the IK constraints |

## Types

- `SkeletonData`: the parsed skeleton (bones, slots, skins, animations, IK constraints).
- `SpineData`: the parsed Spine 4.2 skeleton; `skipped` lists the features it does not apply.
- `Atlas`, `Region`, `Mesh`: texture atlas data.
- `Pose`, `Stats`: per-frame data and counters for debugging.
