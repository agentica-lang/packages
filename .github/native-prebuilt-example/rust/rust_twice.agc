## Prints 42 using the C shim backed by a Rust staticlib.

extern module "rust_twice"
  def twice(n: Int) -> Int
end

def main() -> Void
  puts(twice(21))
end
