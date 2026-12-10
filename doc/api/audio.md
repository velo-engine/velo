# `audio`

Sound playback. See [Audio](../guide/audio.md) for the workflow.

## Device

| Function | Description |
|---|---|
| `audio.start()` | Open the output device (called by the app) |
| `audio.pump()` | Push samples to the device (called once per frame) |
| `audio.shutdown()` | Close the device |
| `audio.is_started() bool` | Whether the device is open |
| `audio.mixer() &Mixer` | The global mixer |

## Mixer

| Method | Description |
|---|---|
| `m.load(clip &AudioClip) !&Sound` | Decode a clip for playing |
| `m.play(s &Sound, opts PlayOptions) VoiceId` | Start a voice (`volume`, `pan`, `pitch`, `bus`, `looping`) |
| `m.play_music(s &Sound, volume f32, fade f32) VoiceId` | Play music with a cross-fade |
| `m.stop(id VoiceId, fade f32)` / `m.stop_all()` / `m.stop_music(fade)` | Stop |
| `m.pause(id)` / `m.resume(id)` / `m.is_playing(id) bool` | Control one voice |
| `m.set_volume(id, v)`, `set_pan(id, p)`, `set_pitch(id, p)` | Adjust a voice |
| `m.position(id) f32` | Playback position in seconds |
| `m.set_paused(paused bool)` | Pause everything |
| `m.set_bus_volume(bus string, v f32)` / `m.bus_volume(bus) f32` | Bus volume (`sfx`, `music`, `ui`, `voice`) |
| `m.voice_count() int` | Voices playing now (limit 64) |

## Sound

| Function | Description |
|---|---|
| `decode_file(path string, stream string) !Sound` | Decode a `.wav` or `.ogg` file |
| `decode_wav(b []u8) !Sound`, `decode_ogg(b []u8, stream string) !Sound` | Decode from bytes |
| `s.streamed() bool`, `s.duration() f32` | Whether it streams, and its length |

## AudioSource component

Fields: `clip`, `volume`, `pitch`, `looping`, `play_on_start`, `bus`, `spatial`, `range`, `fade_out`.

Methods: `play()`, `play_one_shot()`, `stop()`, `pause()`, `resume()`, `is_playing() bool`, `set_clip(ref)`.

`spatial_gain(p, listener Vec2, range, half_width) (gain, pan)` computes the distance attenuation and the pan.

Register the component with `audio.register_builtins(mut r)`.
