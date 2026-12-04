## Decodes the frames of test/fixtures in a process of its own, where the step budget of a test does not count.
##
##   frames      ->  one line per row of frames.tsv: `NAME SHA256_OF_DATA` or `NAME error KIND`
##   cuts NAME   ->  the error kinds of the frame cut at every length below its own, sorted, or `read` for a cut it reads
##   flips NAME  ->  the frame with each of its bits flipped in turn: `same=N other=N refused=N KINDS`, where same gave
##                   the data of frames.tsv, other gave other data, refused an error, and KINDS are the sorted kinds

import Zstd from "../../src/zstd"

def main() -> Void
  args = System.args()
  case args[0]
    "frames" -> frames()
    "cuts" -> cuts(fixture(args[1]))
    _ -> flips(fixture(args[1]), digest_named(args[1]))
  end
end

private

FOLDER = "test/fixtures"
LIMIT = 100_000_000
MAX_FILE = 1_048_576

def rows() -> List[List[String]]
  text = File.read_text("#{FOLDER}/frames.tsv").unwrap!
  text.split("\n").select { |line| line != "" }.map { |line| line.split("\t") }
end

def fixture(name: String) -> Bytes = File.open("#{FOLDER}/#{name}.zst", ->(f) { File.read_bytes(f, MAX_FILE) }).unwrap!

def digest_named(name: String) -> String = rows().find { |row| row[0] == name }.unwrap![1]

def digest_of(data: Bytes) -> String = OpenSSL.Digest.hexencode(OpenSSL.Digest.sha256(data))

def frames() -> Void
  for row in rows()
    case Zstd.decompress(fixture(row[0]), LIMIT)
      ok(data) -> puts("#{row[0]}\t#{digest_of(data)}")
      error(e) -> puts("#{row[0]}\terror\t#{e.kind}")
    end
  end
end

def cuts(frame: Bytes) -> Void
  kinds: Set[String] = Set.new([])
  for n in 0...frame.size
    case Zstd.decompress(frame.take(n), LIMIT)
      ok(_) -> kinds = kinds.add("read")
      error(e) -> kinds = kinds.add(e.kind)
    end
  end

  puts(kinds.to_a.sort.join(","))
end

def flips(frame: Bytes, digest: String) -> Void
  same = 0
  other = 0
  refused = 0
  kinds: Set[String] = Set.new([])
  for i in 0...frame.size
    for bit in 0...8
      flipped = frame.take(i) + Bytes.from_list([frame[i].bit_xor(1.shift_left(bit))]).unwrap! + frame.drop(i + 1)
      case Zstd.decompress(flipped, LIMIT)
        ok(data) ->
          if digest_of(data) == digest
            same += 1
          else
            other += 1
          end

        error(e) ->
          refused += 1
          kinds = kinds.add(e.kind)
      end
    end
  end

  puts("same=#{same} other=#{other} refused=#{refused} #{kinds.to_a.sort.join(",")}")
end
