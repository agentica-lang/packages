import Audio from "../../src/audio"

def main() -> Void
  output = Audio.open_silent().unwrap!
  track = Audio.load(output, "fixtures/tone.mp3").unwrap!
  Audio.play(track).unwrap!
  puts(Audio.playing?(track))
end
