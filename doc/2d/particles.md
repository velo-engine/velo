# Particles

`ParticleSystem` is a built-in component, like `Sprite`. It emits, moves and draws many small sprites in one draw call.

```
node Smoke {
  ParticleSystem { texture = @asset("5d9a0c66")  rate = 30  angle = -90  spread = 15  gravity = [0, -40]
                   start_size = 12  end_size = 40  start_color = [200, 200, 200, 180]  end_color = [120, 120, 120, 0] }
}
```

## Emission

| Field | What it does |
|---|---|
| `texture` | Particle image (frame 0 of a sheet, or a random frame with `random_frame`). Unset = plain squares. |
| `playing`, `looping`, `duration` | Emitting; loop forever, or stop after `duration` seconds |
| `rate`, `burst`, `max_particles` | Particles per second; particles emitted at once when playing starts; live cap |
| `lifetime`, `speed`, `angle`, `spread` | Seconds alive; initial speed; direction in degrees (0 = right, -90 = up; turns with the node), plus or minus `spread` |
| `gravity`, `damping` | Acceleration (world units/s²); fraction of velocity lost per second |
| `shape`, `shape_size` | Where particles are born: `point`, `circle` (radius = `shape_size.x`) or `box` (width, height) |
| `world_space` | On (default): particles stay where they were born when the node moves (trails). Off: they move with the node. |
| `additive` | Additive blending, for fire, sparks and glows |
| `auto_destroy` | Destroy the node once emission has stopped and the last particle died (one-shot effects) |

## Over a particle's life

| Field | What it does |
|---|---|
| `start_size` / `end_size`, `start_color` / `end_color` | Blended over each particle's life. Fade out with an end alpha of 0. |
| `use_mid_color`, `mid_color`, `mid_time` | A third color: start, then mid (at `mid_time`, 0..1 of the life), then end. Fire goes yellow, orange, dark red. |
| `size_ease`, `color_ease` | How size and color progress: `linear` or an easing (`quad_out`, `back_out`, `bounce_out`, ...) |
| `spin`, `random_angle` | Rotation speed in degrees/s; random start rotation |
| `align_to_velocity` | Turn each particle to face its direction (sparks, rain, arrows) |
| `animate_sheet`, `sheet_cycles` | A sprite-sheet texture plays its frames over each particle's life, `sheet_cycles` times (flames, explosions) |
| `trail`, `trail_length`, `trail_interval`, `trail_width` | A fading ribbon behind each particle: `trail_length` points sampled `trail_interval` seconds apart, `trail_width` times the particle's size at the head. Drawn behind the particles. |

`lifetime_var`, `speed_var`, `size_var` and `spin_var` add random variation (plus or minus).

## Presets

`ps.apply_preset('fire')` resets the emitter and applies a ready-made effect. The available presets are `fire`, `smoke`, `sparks`, `explosion`, `rain`, `snow`, `magic`, `dust`, `confetti` and `fountain`. `render.particle_preset_names()` lists them. The texture and `playing` are kept.

Without a texture, particles are plain squares, which suits most presets. Give smoke and dust a soft round texture. `ps.replay()` restarts the effect with no particles, without changing `playing`.

## From code

```v
ps.play()            // restarts and fires the burst again
ps.stop()
ps.emit(n)
ps.clear()
ps.alive()
ps.is_done()
ps.set_texture(ref)
```

The demo's coin pickup is a one-shot burst built in code (`make_sparkle` in `examples/demo/coins.v`). Its fireflies are a looping emitter in `scenes/main.scene`.

## Editor preview

In the editor, add it with **+ Add component**, edit it in the Inspector (`shape` takes `"point"`, `"circle"` or `"box"`), and it previews live in the scene view without pressing Play. One-shot bursts replay every half second, without changing saved fields. Click inside its orange emission outline to select it. The editor shows a button for each preset (one undo step each), plus Restart and Burst.

Any component can preview this way by implementing `render.Previewable` (`preview(dt f32)`).

## Limitations

- No sub-emitters and no collisions.
- No free-form curves: a mid color and an easing each.
- Trails are straight segments between samples. A very short `trail_interval` on fast particles looks smoother.
- Particles draw at their node's place in the draw order; use `z_index` to control it.
- The WebGL runtime does not support the newer fields yet.
