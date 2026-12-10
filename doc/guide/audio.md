# Audio

`AudioSource` plays a `.wav` (PCM 8, 16, 24 or 32-bit, or float) or `.ogg` (Vorbis) clip. Sound works in the game, in the editor's Play mode, on phones and on the web. `app` opens the output device and mixes once per frame.

```
node Audio {
  node Music { AudioSource { clip = @asset("5c01a7d4")  looping = true  bus = "music"  volume = 0.35 } }
  node Coin  { AudioSource { clip = @asset("5c01a7d3")  play_on_start = false } }
}
```

## Fields

| Field | What it does |
|---|---|
| `clip` | The sound asset |
| `volume`, `pitch`, `looping` | `pitch` is the playback speed (2 = one octave up) |
| `play_on_start` | Play when the node starts (on by default) |
| `bus` | Volume group: `sfx` (default), `music`, `ui` or `voice` |
| `spatial`, `range` | Quieter with distance from the camera center (silent at `range` world units) and panned to its side |
| `fade_out` | Seconds to fade out when stopped or destroyed, instead of cutting off |

## Code

```v
src.play()
src.play_one_shot()        // overlapping copies: rapid pickups, footsteps
src.stop()
src.pause()
src.resume()
src.is_playing()
src.set_clip(ref)
```

Global control goes through `audio.mixer()`:

```v
mixer.set_bus_volume('music', 0.5)              // options screens
mixer.set_paused(true)
mixer.stop_all()
mixer.play_music(sound, volume, fade)           // cross-fades from the current music
```

The game pauses all sound while it is in the background or minimized.

## Streaming and hot reload

Long `.ogg` files (over 20 seconds, or `stream: true` in the `.meta`) are decoded while they play, instead of all at once. A 3-minute track therefore does not take 60 MB. Set `stream: false` to force full decoding. Keep short effects as `.wav` or short `.ogg`.

Editing a sound file hot reloads it; the next play uses the new file.

## How it works

`velo.audio` pushes samples to [sokol_audio](https://github.com/floooh/sokol) from the game loop, about 45 ms ahead. No audio-thread callback touches V memory, which the garbage collector and the web build could not handle. `.ogg` is decoded by stb_vorbis compiled from V's sources. The mixer (`audio.Mixer`) has no device dependency and is unit tested by mixing into an array.

## Limitations

- No `.mp3`, no effects (reverb, filters), no Doppler effect or 3D audio.
- No seeking.
- 64 sounds at once.
- A frame that takes longer than ~45 ms can make sound stutter.
- Mobile builds link AudioToolbox/AVFoundation (iOS) and AAudio (Android 8+). They have not been tested on devices yet.
