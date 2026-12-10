# Scenes and saved data

## Changing scenes

Any component can switch scenes. The app fades out, loads the new scene, and fades back in:

```v
c.scene().change_scene('scenes/level2.scene')                  // path or asset ID; fades 0.25 s each way
c.scene().change_scene('scenes/menu.scene', fade: 0.6, color: core.rgba(255, 255, 255, 255))
c.scene().reload()                                              // play the current scene again
```

The switch happens after the current frame. The old scene is destroyed, and assets only it used are freed.

### Persistent nodes

A direct child of the root with `persistent = true` moves to the new scene untouched: no `on_destroy` / `on_load`, and its timers and tweens keep going. Use it for music that keeps playing, or a player carried to the next level.

If the new scene has a root child with the same name, that child is dropped in favour of the one already running. Both scenes can therefore include the same persistent prefab (the demo's `prefabs/audio.scene`).

In the editor, Play follows scene changes too, without the fade. Reloading the edited scene plays its unsaved state.

## Loading progress and preloading

While the next scene's textures and sounds are decoded in the background, the covered screen shows a thin progress bar. Pass `progress: false` to `change_scene` to hide it. `scene.loading` (0..1, 1 when idle) lets a component draw its own progress, for example in a persistent overlay.

To avoid the wait, decode a scene's assets in advance while the current one keeps running:

```v
c.scene().preload('scenes/level2.scene')   // call when the player nears the exit
c.scene().cancel_preload()                 // drop the decoded assets early
```

The next `change_scene` then switches immediately. Decoded assets are held until a scene change finishes.

## Saved data: `scene.store`

`scene.store` is the player's saved data, shared by every scene. It holds whole numbers, decimals, true/false values and text.

```v
mut st := c.scene().store
st.set_int('coins', st.get_int('coins', 0) + 5)   // get_* take the value to use when the key is missing
st.set_bool('music', false)
st.save()!                                         // optional: the app also saves on quit and in the background
```

Storage locations:

| Platform | Location |
|---|---|
| macOS | `~/Library/Application Support/<app_id>/save.txt` |
| Linux | `~/.config/<app_id>/save.txt` |
| Windows | `%AppData%\<app_id>\save.txt` |
| Android, iOS | The app's private storage |
| Web | `localStorage` |

The file is readable text (`coins = 5`, one entry per line). It is written every second while it changes on the web.

- Set `app_id` in `app.new`. It defaults to a name made from the title. **Keep it once the game ships.**
- `save_file` in `app.new` selects another path.
- A save is written to a temporary file and then renamed, so a crash never leaves a half-written save.
- Editor Play keeps its own save data in memory, so testing never touches the real save.

The demo starts on a title screen (`scenes/menu.scene`) that shows the saved best score. Play (or Enter) starts the game, **M** goes back, and the music continues between them.

## Limitations

- Building a scene is synchronous. A very large scene still takes one frame to build.
- The save file is not encrypted or signed.
- A killed process (not a normal quit) loses changes made since the last save on desktop. Call `store.save()` at checkpoints.
