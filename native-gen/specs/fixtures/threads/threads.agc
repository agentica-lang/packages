## The threads of the three modes. The `compute def ui_` functions become `main def` in the copy that a step makes, as
## Agentica 0.40.0 cannot parse one.

private

extern module "threads"
  resource Window
  def short_first?() -> Bool
  compute def pool_first?() -> Bool
  ## Whether the call runs on the first thread of the process.
  compute def ui_first?() -> Bool
  compute def ui_title(id: Int) -> Result[String]
  ## A window.
  compute def ui_window(id: Int) -> Window
  compute def ui_window_id(window: Window) -> Int
end

def main() -> Void
  puts([short_first?(), pool_first?(), ui_first?()])
  puts([ui_title(7), ui_title(-1)])
  puts(ui_window_id(ui_window(7)))
  ui_window(-1)
end
