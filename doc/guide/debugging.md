# Debugging

The developer tools are on by default. Turn them off for a shipped game with `debug_tools: false` in `app.new`.

## Keys

| Key | Shows |
|---|---|
| **F1** | Node bounds, colliders, and a stats line: FPS, node count, loaded assets, draw calls, memory |
| **F2** | Profiler: a frame-time graph (green < 17.5 ms, red > 20 ms) and the slowest scopes, smoothed |
| **`** (backquote) | Console: the log and a command line. Tab completes, Up/Down is the history, Esc closes |

While the console is open, the game receives no keys.

## Console commands

Built-in commands: `help`, `stats`, `timescale 0.5`, `pause`, `scene <path>`, `reload`, `lang vi`, `profiler on|off`, `debug on|off`, `loglevel`, `clear`, `quit`.

Add your own:

```v
game.console.register('give', 'give <n>: add coins', fn [mut game] (args []string) string {
	// game.scene.store ...
	return 'ok'
})
```

## Profiler

The profiler times `update`, `draw` (the whole frame, drawing included; `render` is the part that walks the scene tree), `audio`, and `update:<Component type>` (all instances of a type added together).

Time your own code with:

```v
c.scene().profiler.begin('ai')
// ...
c.scene().profiler.end('ai')
```

## Logging

```v
core.log_info('...')
core.log_warn('...')
core.log_error('...')
core.log_debug('...')
```

The console shows the last 200 lines. The engine's own `[velo]` messages still go straight to the terminal and are not yet shown in the console.

## Other tools

- Asset tool: `v run tools/assetdb.v <assets dir> list | unused <scene> | users <asset>` (see [Assets](assets.md)).
- Scene hot reload and asset hot reload work while the game runs (see [Assets](assets.md)).

## Limitations

- Engine `[velo]` messages are not in the console yet.
