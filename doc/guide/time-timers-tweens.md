# Time, timers and tweens

## Time and pause

`scene.time_scale` changes the game speed (0.5 = slow motion). `scene.paused = true` stops components, timers, tweens and physics. Drawing, input and sound keep running.

A node with `unscaled_time = true` (inherited by its children) ignores both. Put it on pause menus and HUDs so they keep working while the game is paused.

- `update(dt)` receives the scaled time.
- `scene.time` and `scene.dt` are scaled; `scene.real_time` and `scene.unscaled_dt` are not.

## Timers

Timers belong to a node. They run in its update, so they pause with it and use its time, and they end with it. Timers due in the same frame run in the order they were created.

```v
node.after(2, fn [mut node] () { node.destroy() })
mut t := node.every(0.5, fn [mut spawner] () { spawner.spawn() })   // t.cancel() stops it
scene.after(1, fn () { println('one second of game time later') })   // on the scene root
```

## Tweens

```v
node.tween()
	.move_by(core.vec2(0, -40), 0.3, .quad_out).also().scale_to(core.vec2(1.5, 1.5), 0.3, .back_out)
	.wait(0.5)
	.call(fn [mut node] () { node.destroy() })

render.fade_to(mut node, 0, 0.4, .quad_in)                          // alpha of the node's Sprite / Label / Panel / TileMap
render.color_to(mut node, core.rgba(255, 80, 80, 255), 0.2, .linear)
```

| Step | Purpose |
|---|---|
| `move_to` / `move_by`, `rotate_to` / `rotate_by`, `scale_to` | Node transform, absolute or relative to where the step starts |
| `value(get, set, to, seconds, ease)` | Any number, for example a ProgressBar's `progress`. `progress(set, seconds, ease)` passes 0..1 |
| `also()` | The next step runs at the same time as the previous one; each keeps its own duration |
| `wait(seconds)`, `call(fn)`, `delay(seconds)` | Pause, run code, or wait before starting |
| `repeat(times, yoyo)`, `on_complete(fn)` | `-1` repeats forever; `yoyo` plays every other pass backwards |
| `kill()`, `pause()`, `resume()`, `finish()`, `is_playing()` | `finish` jumps to the end. `node.kill_tweens()` stops all of a node's tweens |

Starting values are read when each step starts, so steps build on each other.

### Easing

`linear`, `quad`/`cubic`/`sine`/`expo` with `_in`, `_out` or `_in_out`, `back_in`/`back_out`/`back_in_out` (overshoot), `elastic_out`, `bounce_out`.

In the demo, coins pop and fade when picked up, the score bounces, **P** pauses (the HUD has `unscaled_time`), and **T** toggles slow motion.

## Limitations

- A Button re-tints its target every frame, so tween something else for button feedback.
- Fading a node does not fade its children.
- Closures that capture variables should not be created every frame on the web (see [Web](../platforms/web.md)).
