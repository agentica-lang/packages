import BDD from "std/bdd"
import Binary from "std/binary"
import Audio from "../audio"

private

FIXTURES = "specs/fixtures"
WAIT_MS = 15_000
INFINITY = 1.0e308 * 10.0

def main() -> Void
  BDD.run([
    BDD.step("{string} of {int} ms plays to its end twice", &plays_twice),
    BDD.step("{string} cut in the middle plays to its end", &cut),
    BDD.step("loading {string} is an {string} error", &refused),
    BDD.step("a paused track of 2 seconds is where these seeks put it:", &paused_seeks),
    BDD.step("a track of 2 seconds follows its seeks", &seeks),
    BDD.step("a track plays with the volumes {string}", &volumes),
    BDD.step("a track whose file is removed plays to its end", &removed),
    BDD.step("{int} tracks play to their end at once", &many),
    BDD.step("a track whose output is closed plays to its end", &closed_output),
    BDD.step("a track that two tasks play, pause and move still plays to its end", &two_tasks),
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
    try Test.assert((Audio.position(track) - length).abs < 0.05, "it ended at #{Audio.position(track)}")
    plays_to_end(track)
  end
end

def cut(ctx: BDD.Context, args: List[String]) -> BDD.Context
  with_output(ctx) do |output, folder|
    file = try File.open(try sample(args[0], folder), "read")
    whole = try File.read_bytes(file, 100_000)
    try File.close(file)
    path = "#{folder}/cut"
    try write(path, whole.take(whole.size / 2))
    plays_to_end(try Audio.load(output, path))
  end
end

def refused(ctx: BDD.Context, args: List[String]) -> BDD.Context
  with_output(ctx) do |output, folder|
    path = "#{folder}/song.mp3"
    case args[0]
      "a NUL byte" -> path = "#{FIXTURES}/tone.mp3#{String.from_code(0)}"
      "an empty file" -> try write(path, "".bytes)
      "text" -> try write(path, ("This is not a song.\n" * 500).bytes)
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
      Audio.seek(track, number(row[0]))
      try Test.eq(Audio.position(track), number(row[1]))
      try Test.eq(Audio.ended?(track), false)
    end

    ok()
  end
end

def seeks(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  with_output(ctx) do |output, folder|
    track = try Audio.load(output, try silence(folder, 2.0))
    try Audio.play(track)
    Audio.seek(track, 1.0)
    try waited("it plays on from 1.0") do Audio.position(track) > 1.0 end
    try Test.assert(Audio.position(track) < 1.9, "it is at #{Audio.position(track)}")

    Audio.seek(track, 1.999)
    try waited("it ends after a seek near its end") do Audio.ended?(track) end

    Audio.seek(track, 0.5)
    try Test.eq([Audio.ended?(track), Audio.playing?(track)], [false, false])
    try Test.eq(Audio.position(track), 0.5)
    try Audio.play(track)
    try waited("it plays on from 0.5") do Audio.position(track) > 0.5 end

    Audio.pause(track)
    stopped = Audio.position(track)
    try Test.assert(stopped < 1.5, "it stopped at #{stopped}")
    Audio.seek(track, 99.0)
    try Audio.play(track)
    try waited("it ends after a seek past its end") do Audio.ended?(track) end
    Test.eq(Audio.position(track), 2.0)
  end
end

def volumes(ctx: BDD.Context, args: List[String]) -> BDD.Context
  with_output(ctx) do |output, folder|
    track = try Audio.load(output, try silence(folder, 0.2))
    args[0].split(" ").each do |share| Audio.volume(track, number(share)) end
    plays_to_end(track)
  end
end

def removed(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  with_output(ctx) do |output, folder|
    # The output reads two seconds ahead, so the file is longer than that.
    path = try silence(folder, 3.0)
    track = try Audio.load(output, path)
    try Audio.play(track)
    # Windows refuses to remove an open file.
    if System.os() != "windows"
      try Path.remove(path)
    end

    try waited("it ends") do Audio.ended?(track) end
    Test.assert((Audio.position(track) - 3.0).abs < 0.05, "it ended at #{Audio.position(track)}")
  end
end

def many(ctx: BDD.Context, args: List[String]) -> BDD.Context
  with_output(ctx) do |output, folder|
    path = try silence(folder, 1.0)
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
    track = try Audio.load(output, try silence(folder, 0.3))
    Native.close(output)
    plays_to_end(track)
  end
end

def two_tasks(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  with_output(ctx) do |output, folder|
    track = try Audio.load(output, try silence(folder, 0.3))
    first = Task.spawn do stir(track) end
    second = Task.spawn do stir(track) end
    try Task.await(first)
    try Task.await(second)
    Audio.pause(track)
    Audio.seek(track, 0.0)
    plays_to_end(track)
  end
end

def stir(track: Audio.Track) -> Result[Void]
  for turn in 0...300
    try Audio.play(track)
    Audio.seek(track, (turn % 4).to_f / 10.0)
    if turn % 3 == 0
      Audio.pause(track)
    end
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
  length = Audio.length(track)
  try Audio.play(track)
  if length > 0.1
    try Test.eq([Audio.playing?(track), Audio.ended?(track)], [true, false])
    try Test.assert(Audio.position(track) < length / 2.0, "it starts at #{Audio.position(track)}")
  end

  try waited("it ends") do Audio.ended?(track) end
  Test.eq(Audio.playing?(track), false)
end

def waited(what: String, done: Fn[Bool]) -> Result[Void]
  limit = Time.monotonic_ms() + WAIT_MS
  while not done.call()
    return error("not in #{WAIT_MS} ms: #{what}") if Time.monotonic_ms() > limit

    Task.sleep(5)
  end

  ok()
end

# The path of the file `name`: a fixture, or a WAV file of 0.3 seconds made in `folder`.
def sample(name: String, folder: String) -> Result[String]
  case name
    "tone.mp3" -> ok("#{FIXTURES}/tone.mp3")
    "tone.flac" -> ok("#{FIXTURES}/tone.flac")
    "stereo 96000 Hz" -> wav("#{folder}/stereo.wav", 96_000, 2, 28_800)
    "no samples" -> wav("#{folder}/none.wav", 8000, 1, 0)
    "mono 8000 Hz" -> wav("#{folder}/mono.wav", 8000, 1, 2400)
    _ -> wav("#{folder}/#{name}", 8000, 1, 2400)
  end
end

def silence(folder: String, seconds: Float) -> Result[String]
  wav("#{folder}/silence.wav", 8000, 1, (seconds * 8000.0).to_i!)
end

# A WAV file of `frames` frames of 16 bits.
def wav(path: String, rate: Int, channels: Int, frames: Int) -> Result[String]
  size = frames * channels * 2
  file = Bytes.concat([
    "RIFF".bytes,
    u32(36 + size),
    "WAVEfmt ".bytes,
    u32(16),
    u16(1),
    u16(channels),
    u32(rate),
    u32(rate * channels * 2),
    u16(channels * 2),
    u16(16),
    "data".bytes,
    u32(size),
    try Bytes.from_list(List.repeat(0, size)),
  ])

  try write(path, file)
  ok(path)
end

def u16(value: Int) -> Bytes = Binary.write_u16_le(value.to_uint16!)

def u32(value: Int) -> Bytes = Binary.write_u32_le(value.to_uint32!)

def write(path: String, data: Bytes) -> Result[Void]
  file = try File.open(path, "write")
  try File.write_bytes(file, data)
  File.close(file)
end

def number(text: String) -> Float
  case text
    "NaN" -> INFINITY - INFINITY
    "Infinity" -> INFINITY
    _ -> text.to_f!
  end
end
