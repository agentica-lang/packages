## The threads of the three modes, and of the free functions of what they make. `rust/gen-check` runs it on a Rust module
## too.

private

extern module "threads"
  resource Window
  def short_first?() -> Bool
  compute def pool_first?() -> Bool
  compute def pool_window(id: Int) -> Window
  ## Whether the call runs on the first thread of the process.
  main def ui_first?() -> Bool
  main def ui_title(id: Int) -> Result[String]
  ## A window.
  ##
  ## @fresh
  main def ui_window(id: Int) -> Window
  main def ui_window_id(window: Window) -> Int
  ## The number of windows freed on the first thread, and on any other.
  main def ui_frees() -> List[Int]
end

def main() -> Void
  puts([short_first?(), pool_first?(), ui_first?()])
  puts([ui_title(7), ui_title(-1)])
  window = ui_window(7)
  puts(ui_window_id(window))
  Native.close(window)
  puts(ui_frees())
  Native.close(pool_window(8))
  puts(ui_frees())
  ui_window(-1)
end
