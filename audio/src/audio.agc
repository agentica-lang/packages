## Plays MP3, FLAC and WAV files. An error has one of the kinds `audio.no_device`, `audio.not_found`,
## `audio.not_audio` and `audio.failed`. Seconds are of the file, and a volume goes from 0.0 to 1.0.

import Miniaudio from "miniaudio"

export Miniaudio.Output
export Miniaudio.Track
export Miniaudio.open
export Miniaudio.open_silent
export Miniaudio.load
export Miniaudio.play
export Miniaudio.pause
export Miniaudio.seek
export Miniaudio.set_volume
export Miniaudio.length
export Miniaudio.position
export Miniaudio.playing?
export Miniaudio.ended?

## How strong the sound of the track is now, in `count` bands from low to high, each from 0.0 to 1.0. All are 0.0
## when it does not play.
def bands(track: Miniaudio.Track, count: Int = 24) -> List[Float] = Miniaudio.bands(track, count)
