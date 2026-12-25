## A block with `main def`s, as `std/analysis` gives it from Agentica 0.50.0-beta.2 on, made here from one with
## `compute def`s, which every version parses.

import Analysis from "std/analysis"
import CHeader from "../src/header"
import RustSide from "../src/rust"

def test_the_header_of_a_main_def_has_its_mode_and_needs_api_1_7() -> Result[Void]
  text = try header(try threads(true))
  try has(text, "\"() -> Bool\", threads_native_ui_first_p, AN_MAIN}")
  try has(text, "threads_native_ui_window, AN_MAIN | AN_FRESH}")
  try has(text, "threads_native_pool_first_p, AN_DIRTY}")
  try has(text, "#if AN_API_MINOR < 7\n")
  has(try header(try threads(false)), "#if AN_API_MINOR < 2\n")
end

def test_the_rust_file_of_a_main_def_has_its_mode() -> Result[Void]
  text = try RustSide.render(try threads(true, doc: "A window."), "ThreadsNative", "threads.agc")
  try has(text, "call(env, argc, argv, Mode::Main, types(), |env, _args| {\n            Ok(I::ui_first_p(env)")
  has(text, ".function(\"ui_first?\", \"() -> Bool\", native_ui_first_p::<I>, Mode::Main)")
end

private

# The block of the fixture threads. With `main`, its `ui_` functions are `main def`s and `ui_window` has the doc
# `doc`. It is changed as JSON, since a struct of std/analysis cannot be built here.
def threads(main: Bool, doc: String = "@fresh") -> Result[Analysis.NativeBlock]
  path = "specs/fixtures/threads/threads.agc"
  block = (try Analysis.native_modules(Analysis.open(Analysis.workspace()), path)).blocks[0]
  return ok(block) if !main

  parts = JSON.encode(block).split("{\"name\":").map do |part: String| as_main(part) end
  text = parts.join("{\"name\":").replace("A window.", doc).replace("\"api_minor\":2", "\"api_minor\":7")
  JSON.decode(text, Analysis.NativeBlock)
end

def as_main(part: String) -> String
  return part if !part.start_with?("\"ui_")

  part.replace("\"mode\":\"dirty\"", "\"mode\":\"main\"")
end

def header(block: Analysis.NativeBlock) -> Result[String]
  CHeader.render(block, try CHeader.prefix("threads"), "threads.agc")
end

def has(text: String, part: String) -> Result[Void] = Test.assert(text.include?(part), "no #{part} in #{text}")
