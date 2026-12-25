import BDD from "std/bdd"
import Binary from "std/binary"
import Audio from "../src/audio"

private

FIXTURES = "specs/fixtures"
PI = 3.141592653589793
WAIT_MS = 15_000
TONE_S = 5
MAX_WRITE = 1_000_000
INFINITY = 1.0e308 * 10.0

def main() -> Void
  BDD.run([
    BDD.step("{string} of {int} ms plays to its end twice", &plays_twice),
    BDD.step("{string} cut in the middle plays to its end", &cut),
    BDD.step("loading {string} is an {string} error", &refused),
    BDD.step("a paused track of 2 seconds is where these seeks put it:", &paused_seeks),
    BDD.step("a track of a minute follows its seeks", &seeks),
    BDD.step("an MP3 of minutes ends in time after {int} seeks while it plays", &many_seeks),
    BDD.step("a FLAC that does not say its length is measured", &no_length),
    BDD.step("a seek past the cut of a FLAC is an {string} error, and the track goes on", &seek_past_cut),
    BDD.step("a track whose file is removed plays to its end", &removed),
    BDD.step("{int} tracks play to their end at once", &many),
    BDD.step("a track whose output is closed plays to its end", &closed_output),
    BDD.step("a track that two tasks play, pause and move still plays to its end", &two_tasks),
    BDD.step("a task that uses a track which another closes crashes, and nothing else does", &closed_in_use),
    BDD.step("a tone of {int} Hz, on {int} channels at {int} Hz, is in band {int} of 24", &tone_band),
    BDD.step("only the new place is in the bands after a seek", &bands_after_seek),
    BDD.step("silence is in no band", &silent_bands),
    BDD.step("the count of bands is from 1 to 64", &band_counts),
    BDD.step("the output of a system with no device is an {string} error", &no_device),
  ])
end

def plays_twice(ctx: BDD.Context, args: List[String]) -> BDD.Context
  with_output(ctx) do |output, folder|
    track = try Audio.load(output, try sample(args[0], folder))
    seconds = args[1].to_i!.to_f / 1000.0
    length = Audio.length(track)
    try Test.assert((length - seconds).abs < 0.05, "the length is #{length}")
    try Test.eq([Audio.playing?(track), Audio.ended?(track)], [false, false])
    try plays_to_end(track)
    try at_its_end(track)
    try plays_to_end(track)
    at_its_end(track)
  end
end

def cut(ctx: BDD.Context, args: List[String]) -> BDD.Context
  with_output(ctx) do |output, folder|
    whole = try contents(try sample(args[0], folder))
    path = "#{folder}/cut"
    try write(path, whole.take(whole.size / 2))
    track = try Audio.load(output, path)
    try Audio.play(track)
    waited("it ends") do Audio.ended?(track) end
  end
end

def refused(ctx: BDD.Context, args: List[String]) -> BDD.Context
  with_output(ctx) do |output, folder|
    path = "#{folder}/song.mp3"
    case args[0]
      "a NUL byte" -> path = "#{FIXTURES}/tone.mp3#{String.from_code(0)}"
      "an empty file" -> try write(path, "".bytes)
      "text" -> try write(path, ("This is not a song.\n" * 500).bytes)
      "a WAV that says 2^61 samples" -> try write(path, try rf64())
      "a folder" -> path = folder
      _ -> path = "#{folder}/missing.mp3"
    end

    # Windows does not open a folder, and the others open it and find no audio.
    kinds = [args[1]]
    if args[1] == "a folder"
      kinds = ["audio.not_audio", "audio.failed"]
    end

    case Audio.load(output, path)
      ok(_) -> error("it loaded")
      error(e) -> Test.assert(kinds.include?(e.kind), "the error is #{e.kind}: #{e.message}")
    end
  end
end

def paused_seeks(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  rows = BDD.table(ctx).drop(1)
  with_output(ctx) do |output, folder|
    track = try Audio.load(output, try silence(folder, 2.0))
    for row in rows
      try Audio.seek(track, number(row[0]))
      try Test.eq(Audio.position(track), number(row[1]))
      try Test.eq(Audio.ended?(track), false)
    end

    ok()
  end
end

# The waits are shorter than the track, so a seek that does not reach the file fails them.
def seeks(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  with_output(ctx) do |output, folder|
    track = try Audio.load(output, try silence(folder, 60.0))
    try Audio.play(track)
    try Audio.seek(track, 20.0)
    try waited("it plays on from 20.0") do Audio.position(track) > 20.0 end
    try Audio.seek(track, 59.9)
    try at_its_end(track)

    try Audio.seek(track, 30.0)
    try Test.eq([Audio.ended?(track), Audio.playing?(track)], [false, false])
    try Test.eq(Audio.position(track), 30.0)
    try Audio.play(track)
    try waited("it plays on from 30.0") do Audio.position(track) > 30.0 end

    Audio.pause(track)
    stopped = Audio.position(track)
    try Test.assert(stopped < 50.0, "it stopped at #{stopped}")
    try Audio.seek(track, 99.0)
    try Audio.play(track)
    at_its_end(track)
  end
end

def many_seeks(ctx: BDD.Context, args: List[String]) -> BDD.Context
  with_output(ctx) do |output, folder|
    path = "#{folder}/long.mp3"
    try write(path, Bytes.concat(List.repeat(try contents("#{FIXTURES}/tone.mp3"), 400)))
    track = try Audio.load(output, path)
    length = Audio.length(track)
    try Test.assert(length > 400.0, "the length is #{length}")
    try Audio.play(track)
    for turn in 0...args[0].to_i!
      try Audio.seek(track, length - (turn % 60).to_f)
      try Audio.play(track)
    end

    try Audio.seek(track, length - 0.2)
    at_its_end(track)
  end
end

def no_length(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  with_output(ctx) do |output, folder|
    # The count of samples is the last 36 bits before the MD5, at byte 26.
    flac = try contents("#{FIXTURES}/tone.flac")
    path = "#{folder}/no_length.flac"
    unsaid = try Bytes.from_list([flac[21] - flac[21] % 16, 0, 0, 0, 0])
    try write(path, Bytes.concat([flac.take(21), unsaid, flac.drop(26)]))
    track = try Audio.load(output, path)
    try Test.eq(Audio.length(track), 1.0)
    try Audio.seek(track, 9999.0)
    try Test.eq(Audio.position(track), 1.0)
    try Audio.seek(track, 0.9)
    try Audio.play(track)
    try at_its_end(track)

    empty = try Audio.load(output, try sample("no samples", folder))
    try Audio.seek(empty, 5.0)
    Test.eq(Audio.position(empty), 0.0)
  end
end

def seek_past_cut(ctx: BDD.Context, args: List[String]) -> BDD.Context
  with_output(ctx) do |output, folder|
    whole = try contents("#{FIXTURES}/tone.flac")
    path = "#{folder}/cut.flac"
    try write(path, whole.take(whole.size / 2))
    track = try Audio.load(output, path)
    try Audio.seek(track, 0.4)
    case Audio.seek(track, 0.9)
      ok(_) -> return error("it moved to #{Audio.position(track)}")
      error(e) -> try Test.eq(e.kind, args[0])
    end

    try Test.eq(Audio.position(track), 0.4)
    try Audio.play(track)
    try waited("it ends") do Audio.ended?(track) end
    Test.assert(Audio.position(track) < 0.7, "it ended at #{Audio.position(track)}")
  end
end

def removed(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  with_output(ctx) do |output, folder|
    path = try silence(folder, 2.0)
    track = try Audio.load(output, path)
    try Audio.play(track)
    # Windows refuses to remove an open file.
    if System.os() != "windows"
      try Path.remove(path)
    end

    at_its_end(track)
  end
end

def many(ctx: BDD.Context, args: List[String]) -> BDD.Context
  with_output(ctx) do |output, folder|
    path = try silence(folder, 2.0)
    tracks: List[Audio.Track] = []
    for _ in 0...args[0].to_i!
      tracks = tracks.push(try Audio.load(output, path))
    end

    for track in tracks
      try Audio.play(track)
    end

    waited("all end") do tracks.all? { |track| Audio.ended?(track) } end
  end
end

def closed_output(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  with_output(ctx) do |output, folder|
    track = try Audio.load(output, try silence(folder, 2.0))
    Native.close(output)
    plays_to_end(track)
  end
end

def two_tasks(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  with_output(ctx) do |output, folder|
    track = try Audio.load(output, try silence(folder, 2.0))
    first = Task.spawn do stir(track, 300) end
    second = Task.spawn do stir(track, 300) end
    try Task.await(first)
    try Task.await(second)
    Audio.pause(track)
    try Audio.seek(track, 0.0)
    plays_to_end(track)
  end
end

def closed_in_use(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  with_output(ctx) do |output, folder|
    track = try Audio.load(output, try silence(folder, 2.0))
    user = Task.spawn do stir(track, 100_000) end
    try waited("the other task plays it") do Audio.playing?(track) end
    Native.close(track)
    case Task.await(user)
      ok(_) -> error("it used a closed track")
      error(e) -> Test.assert(e.message.include?("RUNTIME-NATIVE-CLOSED"), e.message)
    end
  end
end

# The volume is 0.0, which the bands do not follow. Three bands to each side of the tone are free to have some of it.
def tone_band(ctx: BDD.Context, args: List[String]) -> BDD.Context
  numbers = args.map { |arg| arg.to_i! }
  with_output(ctx) do |output, folder|
    samples = tone(numbers[0], numbers[1], numbers[2])
    track = try Audio.load(output, try pcm("#{folder}/tone.wav", numbers[2], numbers[1], samples))
    try rests(track)
    Audio.set_volume(track, 0.0)
    try Audio.play(track)
    try waited("the tone is in its band") do lit?(track, numbers[3]) end
    Audio.pause(track)
    try rests(track)
    paused = Audio.position(track)
    try Audio.play(track)
    try waited("it plays past the window from before the pause") do Audio.position(track) > paused + 0.1 end
    try waited("the tone is in its band again") do lit?(track, numbers[3]) end
    try Audio.seek(track, Audio.length(track) - 0.2)
    try at_its_end(track)
    rests(track)
  end
end

def bands_after_seek(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  with_output(ctx) do |output, folder|
    samples = Bytes.concat([tone(100, 1, 48_000), tone(8000, 1, 48_000)])
    track = try Audio.load(output, try pcm("#{folder}/two.wav", 48_000, 1, samples))
    try Audio.play(track)
    try Audio.seek(track, TONE_S.to_f)
    try waited("it is high") do lit?(track, 21) end
    try Audio.seek(track, 0.0)
    waited("it is low") do lit?(track, 3) end
  end
end

def silent_bands(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  with_output(ctx) do |output, folder|
    track = try Audio.load(output, try silence(folder, 2.0))
    try Audio.play(track)
    try waited("it plays") do Audio.position(track) > 0.1 end
    try Test.eq(Audio.playing?(track), true)
    rests(track)
  end
end

def band_counts(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  with_output(ctx) do |output, folder|
    track = try Audio.load(output, try silence(folder, 2.0))
    try Test.eq([Audio.bands(track, 1).size, Audio.bands(track, 64).size], [1, 64])
    for count in [0, 65]
      case Task.await(Task.spawn do ok(Audio.bands(track, count)) end)
        ok(_) -> return error("it gave #{count} bands")
        error(e) -> try Test.assert(e.message.include?("from 1 to 64"), e.message)
      end
    end

    ok()
  end
end

def rests(track: Audio.Track) -> Result[Void] = Test.eq(Audio.bands(track), List.repeat(0.0, 24))

# The tone is at half of full scale, which is 0.9, and a band can miss some of it.
def lit?(track: Audio.Track, band: Int) -> Bool
  bands = Audio.bands(track)
  far = (0...24).to_a.select { |i| (i - band).abs > 3 }
  bands[band] > 0.8 and bands[band] < 0.95 and far.all? { |i| bands[i] < 0.05 }
end

def stir(track: Audio.Track, turns: Int) -> Result[Void]
  for turn in 0...turns
    try Audio.play(track)
    try Audio.seek(track, (turn % 4).to_f / 10.0)
    if turn % 3 == 0
      Audio.pause(track)
    end

    Audio.set_volume(track, Audio.position(track))
    _ = Audio.playing?(track)
    _ = Audio.bands(track)
  end

  ok()
end

def no_device(ctx: BDD.Context, args: List[String]) -> BDD.Context
  return BDD.skip(ctx, "AUDIO_NO_DEVICE is not set") if System.env("AUDIO_NO_DEVICE") != ok("1")

  case Audio.open()
    ok(_) -> BDD.assert(ctx, false, "it opened")
    error(e) -> BDD.assert(ctx, e.kind == args[0], "the error is #{e.kind}: #{e.message}")
  end
end

# Everything the body opens is closed before its folder is removed, as Windows needs.
def with_output(ctx: BDD.Context, body: Fn[Audio.Output, String, Result[Void]]) -> BDD.Context
  folder = "_build/audio-#{OpenSSL.Random.uuid()}"
  Dir.mkdir(folder).unwrap!
  result = Native.arena do body.call(Audio.open_silent().unwrap!, folder) end
  Path.remove(folder).unwrap!
  BDD.assert(ctx, result.ok?, result.message)
end

def plays_to_end(track: Audio.Track) -> Result[Void]
  try Audio.play(track)
  if Audio.length(track) > 0.0
    try Test.eq([Audio.playing?(track), Audio.ended?(track)], [true, false])
  end

  try waited("it ends") do Audio.ended?(track) end
  Test.eq(Audio.playing?(track), false)
end

def at_its_end(track: Audio.Track) -> Result[Void]
  try waited("it ends") do Audio.ended?(track) end
  gap = (Audio.position(track) - Audio.length(track)).abs
  Test.assert(gap < 0.01, "it ended at #{Audio.position(track)} of #{Audio.length(track)}")
end

def waited(what: String, done: Fn[Bool]) -> Result[Void]
  limit = Time.monotonic_ms() + WAIT_MS
  while not done.call()
    return error("not in #{WAIT_MS} ms: #{what}") if Time.monotonic_ms() > limit

    Task.sleep(5)
  end

  ok()
end

# The path of the file `name`: a fixture, or a WAV file of two seconds made in `folder`.
def sample(name: String, folder: String) -> Result[String]
  case name
    "tone.mp3" -> ok("#{FIXTURES}/tone.mp3")
    "tone.flac" -> ok("#{FIXTURES}/tone.flac")
    "stereo 96000 Hz" -> wav("#{folder}/stereo.wav", 96_000, 2, 192_000)
    "no samples" -> wav("#{folder}/none.wav", 8000, 1, 0)
    "mono 8000 Hz" -> wav("#{folder}/mono.wav", 8000, 1, 16_000)
    _ -> wav("#{folder}/#{name}", 8000, 1, 16_000)
  end
end

def silence(folder: String, seconds: Float) -> Result[String]
  wav("#{folder}/silence.wav", 8000, 1, (seconds * 8000.0).to_i!)
end

# A WAV file of `frames` frames of 16 bits.
def wav(path: String, rate: Int, channels: Int, frames: Int) -> Result[String]
  pcm(path, rate, channels, try Bytes.from_list(List.repeat(0, frames * channels * 2)))
end

# TONE_S seconds of a sine at half of full scale, with every other channel opposite to the one before. `hz` is a
# multiple of
# 100.
def tone(hz: Int, channels: Int, rate: Int) -> Bytes
  frames = (0...(rate / 100)).to_a.map do |i|
    sample = (Math.sin((2.0 * PI * (hz * i).to_f) / rate.to_f) * 16_384.0).round
    Bytes.concat((0...channels).to_a.map { |c| Binary.write_i16_le((sample - sample * 2 * (c % 2)).to_int16!) })
  end

  Bytes.concat(List.repeat(Bytes.concat(frames), TONE_S * 100))
end

def pcm(path: String, rate: Int, channels: Int, samples: Bytes) -> Result[String]
  size = samples.size
  file = Bytes.concat([
    "RIFF".bytes,
    u32(36 + size),
    "WAVE".bytes,
    fmt_chunk(rate, channels),
    "data".bytes,
    u32(size),
    samples,
  ])

  try write(path, file)
  ok(path)
end

# An RF64 header whose count of samples has only its highest byte: 32 * 2^56.
def rf64() -> Result[Bytes]
  all = [255, 255, 255, 255]
  sizes = [28, 0, 0, 0] + List.repeat(0, 16) + [0, 0, 0, 0, 0, 0, 0, 32] + [0, 0, 0, 0]
  ok(
    Bytes.concat([
      "RF64".bytes,
      try Bytes.from_list(all),
      "WAVEds64".bytes,
      try Bytes.from_list(sizes),
      fmt_chunk(48_000, 1),
      "data".bytes,
      try Bytes.from_list(all),
    ]),
  )
end

def fmt_chunk(rate: Int, channels: Int) -> Bytes
  Bytes.concat([
    "fmt ".bytes,
    u32(16),
    u16(1),
    u16(channels),
    u32(rate),
    u32(rate * channels * 2),
    u16(channels * 2),
    u16(16),
  ])
end

def u16(value: Int) -> Bytes = Binary.write_u16_le(value.to_uint16!)

def u32(value: Int) -> Bytes = Binary.write_u32_le(value.to_uint32!)

def write(path: String, data: Bytes) -> Result[Void]
  file = try File.open(path, "write")
  rest = data
  while rest.size > 0
    try File.write_bytes(file, rest.take(MAX_WRITE))
    rest = rest.drop(MAX_WRITE)
  end

  File.close(file)
end

def contents(path: String) -> Result[Bytes]
  file = try File.open(path, "read")
  data = try File.read_bytes(file, 1_000_000)
  try File.close(file)
  ok(data)
end

def number(text: String) -> Float
  case text
    "NaN" -> INFINITY - INFINITY
    "Infinity" -> INFINITY
    _ -> text.to_f!
  end
end
