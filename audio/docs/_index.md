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
  case play("../specs/fixtures/tone.mp3")
    ok(seconds) -> puts("played #{seconds} seconds")
    error(e) if e.is_a?("audio.no_device") -> puts("this machine has no sound")
    error(e) -> puts("cannot play it: #{e.message}")
  end
end

def play(path: String) -> Result[Float]
  output = try Audio.open_silent()
  track = try Audio.load(output, path)
  Audio.volume(track, 0.5)
  try Audio.play(track)
  while not Audio.ended?(track)
    Task.sleep(20)
  end

  ok(Audio.length(track))
end
```

```output
played 1.0 seconds
```

## Errors

| Kind | When |
|---|---|
| `audio.no_device` | The system has no sound output that works, or it went away and does not come back. |
| `audio.not_found` | There is no file at the path. |
| `audio.not_audio` | The file is not MP3, FLAC or WAV, or it is empty. |
| `audio.failed` | Anything else, such as a file that you may not read. |

A file that is cut or damaged after its start loads, and ends where it can no longer be read.

## Lifetime

An `Output` and a `Track` belong to the task that made them: open and load in a task that lives as long as the sound. Any task can use them until then.

- When that task ends, or the program does, the sound stops.
- `Native.close(track)` stops a track and frees it. An open track holds about 1 MB, and its file stays open. Close the ones that you no longer need.
- `Native.close(output)` refuses new tracks. Those that it has go on, and the device closes with the last one.
- A call on a closed one crashes with `RUNTIME-NATIVE-CLOSED`, which is not an error that you can handle.

## API

### `Audio.open() -> Result[Output]`

Opens the sound output that the system has chosen. One is enough for a program.

### `Audio.open_silent() -> Result[Output]`

An output with no device: the tracks run in real time and nothing is heard. Use it in tests, so that they need no sound card.

### `Audio.load(output, path) -> Result[Track]`

Loads the file at `path`, paused at its start and at full volume. What the file holds decides the format, not its name. Load a file twice to play it over itself. The file is read as it plays, so an MP3 of an hour takes no more memory than a short one.

### `Audio.play(track) -> Result[Void]`

Plays from the position. A track that ended plays from its start again, and one that plays already goes on.

### `Audio.pause(track) -> Void`

Stops at the position, and `play` goes on from there.

### `Audio.seek(track, second) -> Void`

Moves to `second`, which may have a fraction. Below zero is the start, past the end is the end, and NaN does nothing. A track that plays goes on from there, and a track that is paused or has ended waits for `play`. An MP3 is read again from its start to find the place, which takes about a second for each 20 minutes; the other tracks of the output can stop for that time.

```agentica
import Audio from "pkg/audio/audio"

def main() -> Void
  output = Audio.open_silent().unwrap!
  track = Audio.load(output, "../specs/fixtures/tone.flac").unwrap!
  Audio.seek(track, 0.25)
  puts("#{Audio.position(track)} of #{Audio.length(track)}")
  Audio.seek(track, 60.0)
  puts("#{Audio.position(track)} of #{Audio.length(track)}")
end
```

```output
0.25 of 1.0
1.0 of 1.0
```

### `Audio.volume(track, share) -> Void`

Sets the volume of one track, from `0.0`, silent, to `1.0`, as the file has it. A value out of range counts as the nearest end, and NaN does nothing.

### `Audio.length(track) -> Float`

The length in seconds. It is `0.0` for a file that does not say it, such as a FLAC written to a pipe.

### `Audio.position(track) -> Float`

The position in seconds.

### `Audio.playing?(track) -> Bool`

Whether the track plays now: not paused, and not at its end.

### `Audio.ended?(track) -> Bool`

Whether the track played to its end. A `play` or a `seek` makes it false again.

## Licence

The library holds miniaudio 0.11.26, by David Reid, in the public domain or under [MIT-0](https://github.com/agentica-lang/packages/blob/main/audio/licenses/miniaudio.txt), as you choose.
