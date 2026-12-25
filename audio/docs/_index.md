---
title: audio
description: Play MP3, FLAC and WAV files, several at once, on the sound output of the system or on a silent one for tests.
category: Data formats
keywords: [sound, music, player, mp3, flac, wav, miniaudio]
---

`audio` plays sound files: load one, play, pause, move, set its volume and know when it ends. It does not know of any UI, so a desktop app, a terminal program and a game use it the same way. It is a native module over [miniaudio](https://miniaud.io), which reads MP3, FLAC and WAV by itself.

## Install

It needs Agentica 0.48.0, and runs on `linux-x86_64` and `linux-arm64` (glibc 2.28 or later), `macos-x86_64` and `macos-arm64` (macOS 12 or later) and `windows-x86_64`. Add it in a project with an `agentica.toml`:

```sh
agentica add audio agentica-lang/packages --tag audio-0.1.0 --subdir audio
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
audio = { git = "https://github.com/agentica-lang/packages", tag = "audio-0.1.0", subdir = "audio" }
```

`agentica install` downloads the library (under 1 MB), so there is nothing to compile. It cannot be built from the package: a system or a `[native_policy]` with no prebuilt library is a `PKG-NATIVE-BUILD` error.

## Example

An output plays any number of tracks. This one is silent, and `Audio.open()` gives the one that you hear. The file is a tone of one second from the specs of the package:

```agentica
import Audio from "pkg/audio/audio"

def main() -> Void
  case play("../specs/fixtures/tone.flac")
    ok(seconds) -> puts("played #{seconds} seconds")
    error(e) if e.is_a?("audio.no_device") -> puts("this machine has no sound")
    error(e) -> puts("cannot play it: #{e.message}")
  end
end

def play(path: String) -> Result[Float]
  output = try Audio.open_silent()
  track = try Audio.load(output, path)
  Audio.set_volume(track, 0.5)
  try Audio.play(track)
  while Audio.playing?(track)
    Task.sleep(20)
  end

  ok(Audio.length(track))
end
```

```output
played 1.0 seconds
```

The loop asks for `playing?` and not for `ended?`: when the sound device goes away, the track may stop at its position and never end. `playing?` is then false after 2 seconds. A player that wants to go on calls `play` again, which starts a device that stopped, or is an `audio.no_device` error. A device that is gone can still say that it runs, and then `play` is ok with no sound: if `playing?` is false again 2 seconds later, open a new output.

## Errors

| Kind | When |
|---|---|
| `audio.no_device` | The system has no sound output that works, or it went away and does not come back. |
| `audio.not_found` | There is no file at the path. |
| `audio.not_audio` | The file is not MP3, FLAC or WAV, or it is empty. |
| `audio.failed` | Anything else, such as a file that you may not read, or a `seek` to a part that is cut or damaged. |

A file that is cut or damaged after its start loads, and ends where it can no longer be read.

## Lifetime

An `Output` and a `Track` belong to the task that made them: open and load in a task that lives as long as the sound. Any task can use them until then.

- When that task ends, or the program does, the sound stops.
- `Native.close(track)` stops a track and frees it. An open track usually holds about 160 KB, and its file stays open. Close the ones that you no longer need.
- `Native.close(output)` refuses new tracks. Those that it has go on, and the device closes with the last one.
- A close waits for the sound that is being mixed, some milliseconds, and the last one also for the device to stop.
- A call on a closed one crashes with `RUNTIME-NATIVE-CLOSED`, which is not an error that you can handle.

## API

### `Audio.open() -> Result[Output]`

Opens the sound output that the system has chosen. One is enough for a program.

### `Audio.open_silent() -> Result[Output]`

An output with no device: the tracks run in real time and nothing is heard. Use it in tests, so that they need no sound card.

### `Audio.load(output, path) -> Result[Track]`

Loads the file at `path`, paused at its start and at full volume. What the file holds decides the format, not its name. Load a file twice to play it over itself. The file is read as it plays, so put it on a disk that answers fast. An MP3, and a FLAC that does not say its length, are read in full here to find it.

### `Audio.play(track) -> Result[Void]`

Plays from the position. A track that ended plays from its start again, and one that plays already goes on.

### `Audio.pause(track) -> Void`

Stops at the position, and `play` goes on from there.

### `Audio.seek(track, second) -> Result[Void]`

Moves to `second`, which may have a fraction. Below zero is the start, past the end is the end, and NaN does nothing. A track that plays goes on from there, and a track that is paused or has ended waits for `play`. An error is a place that cannot be read, and the track goes on from where it was.

```agentica
import Audio from "pkg/audio/audio"

def main() -> Void
  output = Audio.open_silent().unwrap!
  track = Audio.load(output, "../specs/fixtures/tone.flac").unwrap!
  Audio.seek(track, 0.25).unwrap!
  puts("#{Audio.position(track)} of #{Audio.length(track)}")
  Audio.seek(track, 60.0).unwrap!
  puts("#{Audio.position(track)} of #{Audio.length(track)}")
end
```

```output
0.25 of 1.0
1.0 of 1.0
```

### `Audio.set_volume(track, share) -> Void`

Sets the volume of one track, from `0.0`, silent, to `1.0`, as the file has it. A value out of range counts as the nearest end, and NaN does nothing.

### `Audio.length(track) -> Float`

The length in seconds, as the file says it. A file that is cut can end before.

### `Audio.position(track) -> Float`

The position in seconds.

### `Audio.playing?(track) -> Bool`

Whether the track plays: not paused and not at its end. It is also false when the output has taken no sound for 2 seconds, which can be so for a moment after the machine wakes.

### `Audio.ended?(track) -> Bool`

Whether the track played to its end. A `play` or a `seek` makes it false again.

### `Audio.bands(track, count = 24) -> List[Float]`

How strong the sound of the track is now, in `count` bands from low to high, for a picture that moves with the music. Ask for it as often as you draw, such as 30 times a second.

- The bands go from 40 Hz to 16 kHz, in equal steps for the ear. With 24, about three of them are an octave.
- `0.0` is silence, or 60 dB or more below full scale, and `1.0` is about a pure tone at full scale on both sides. Between them, each 0.1 is 6 dB. The lowest bands show a little less of a tone, and with many bands the low ones move together, as they are narrower than what can be told apart.
- The values are those of the last 43 to 46 ms, on a device of 48000 or 44100 Hz, with nothing smoothed: let the picture fall slowly if you want that. After a `seek`, the old place is out of them in that time.
- They are taken before the volume of the track, so that the picture goes on when the user turns the sound down.
- All are `0.0` when `playing?` is false.
- A `count` below 1 or above 64 crashes with `RUNTIME-NATIVE-ERROR`.

```agentica
import Audio from "pkg/audio/audio"

def main() -> Void
  output = Audio.open_silent().unwrap!
  track = Audio.load(output, "../specs/fixtures/tone.flac").unwrap!
  puts(Audio.bands(track, 4))
  bands = Audio.bands(track)
  while not bands.any? { |band| band > 0.5 }
    Audio.play(track).unwrap!
    Task.sleep(20)
    bands = Audio.bands(track)
  end

  puts("the tone is in some of #{bands.size} bands")
end
```

```output
[0.0, 0.0, 0.0, 0.0]
the tone is in some of 24 bands
```

## Licence

The library holds miniaudio 0.11.26, by David Reid, in the public domain or under [MIT-0](https://github.com/agentica-lang/packages/blob/main/audio/licenses/miniaudio.txt), as you choose.
