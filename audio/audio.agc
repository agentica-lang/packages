## Plays MP3, FLAC and WAV files. An error has one of the kinds `audio.no_device`, `audio.not_found`,
## `audio.not_audio` and `audio.failed`. Seconds are of the file, and a volume goes from 0.0 to 1.0.

extern module "audio"
  resource Output
  resource Track
  ## Opens the sound output of the system.
  compute def open() -> Result[Output]
  ## An output that plays in real time to nowhere, for tests and machines with no sound.
  compute def open_silent() -> Result[Output]
  ## Loads the file at `path`, paused at its start. The tracks of one output play at once.
  compute def load(output: Output, path: String) -> Result[Track]
  ## Plays from the position, or from the start when the track has ended.
  compute def play(track: Track) -> Result[Void]
  ## Stops at the position, where `play` goes on.
  compute def pause(track: Track) -> Void
  ## Moves to `second`, at most to an end of the track; NaN does nothing. A track that has ended stays paused there. On
  ## an error the track goes on from where it was.
  compute def seek(track: Track, second: Float) -> Result[Void]
  ## Sets the volume, 1.0 at first; NaN does nothing.
  def set_volume(track: Track, share: Float) -> Void
  def length(track: Track) -> Float
  def position(track: Track) -> Float
  ## Whether it is played, not paused and not at its end. Also false 2 seconds after the output stops taking sound.
  def playing?(track: Track) -> Bool
  ## Whether it played to its end, until the next `play` or `seek`.
  def ended?(track: Track) -> Bool
end
