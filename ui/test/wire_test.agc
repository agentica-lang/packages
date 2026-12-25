import {Align, Look, Node, Shape, Tone, WebEvent} from "../src/node"
import Wire from "../src/wire"

enum Msg
  Pressed
  On(Bool)
  Picked(Int)
  Level(Float)
  Typed(String)
  Page(WebEvent)
end

def main() -> Void
  Test.run([
    Test.test("the numbers of each widget are the ones that the platforms read") do
      # Kind, flags, value and children of each line, then its texts.
      Test.eq(
        Wire.flat(tree(), Wire.Flat()).lines.map { |line| words(line) },
        [
          "1 0 0 17 ",
          "0 0 0 2 ",
          "3 16 0 0 ",
          "5 20 1 0 a",
          "2 0 0 1 ",
          "4 16 0 1 k",
          "5 8 2 0 b",
          "6 3 0 0 c",
          "6 0 0 0 d",
          "7 1 1 0 e",
          "8 0 0 0 f",
          "9 1 1 0 g|h",
          "9 1 -1 0 g",
          "10 1 250 0 ",
          "10 0 0 0 ",
          "11 0 500 0 ",
          "12 33 0 0 i|j|l",
          "13 64 0 0 m|n",
          "13 0 0 0 m|n",
          "14 16 0 0 o|r",
          "15 3 0 0 p|q",
          "16 16 0 0 s|t",
        ],
      )
    end,
    Test.test("a widget says the message of its value, and nothing for one it cannot have") do
      flat = Wire.flat(tree(), Wire.Flat())
      said = ->(number: Int, value: Int, text: String) { Wire.message(flat.nodes[number], value, text) }
      try Test.eq(said.call(7, 0, ""), some(Msg.Pressed))
      try Test.eq(said.call(9, 0, ""), some(Msg.On(false)))
      try Test.eq(said.call(11, 1, ""), some(Msg.Picked(1)))
      try Test.eq(said.call(11, 2, ""), none)
      try Test.eq(said.call(13, 500, ""), some(Msg.Level(4.0)))
      try Test.eq(said.call(14, 500, ""), none)
      try Test.eq(said.call(16, 0, "x"), some(Msg.Typed("x")))
      try Test.eq(said.call(17, 1, "url\nwhy\nmore"), some(Msg.Page(WebEvent.Failed("url", "why\nmore"))))
      try Test.eq(said.call(17, 4, ""), none)
      try Test.eq(said.call(19, 0, ""), none)
      try Test.eq(said.call(20, 0, ""), some(Msg.Pressed))
      Test.eq(said.call(0, 0, ""), none)
    end,
    Test.test("a picture has only the shapes that a screen can draw") do
      endless = 1.0e308 * 10.0
      drawn = [
        Shape.Rect(-0.5, 2.0, 0.0, 0.5, 0.0, -1),
        Shape.Circle(1000.0, -1000.0, 1000.0, 0),
        Shape.Line(0.0, 0.0, 1.0, 1.0, 0.01, 0xFFFFFFFF),
        Shape.Polygon([0.0, 0.0, 1.0, 0.0, 0.5, 1.0], 0xFFFFFFFF),
      ]

      left_out = [
        Shape.Rect(endless - endless, 0.0, 1.0, 1.0, 0.0, 0),
        Shape.Rect(0.0, 0.0, -0.1, 1.0, 0.0, 0),
        Shape.Rect(0.0, 0.0, 1.0, 1.0, -0.1, 0),
        Shape.Circle(0.0, 1000.5, 1.0, 0),
        Shape.Circle(0.0, 0.0, endless, 0),
        Shape.Line(0.0, 0.0, 1.0, -endless, 0.01, 0),
        Shape.Polygon([], 0),
        Shape.Polygon([0.0, 0.0, 1.0, 1.0], 0),
        Shape.Polygon([0.0, 0.0, 1.0, 0.0, 0.5, 1.0, 0.5], 0),
        Shape.Polygon([0.0, 0.0, 1.0, 0.0, 0.5, endless], 0),
      ]

      Test.eq(Wire.picture("bars", drawn + left_out).shapes, drawn)
    end,
  ])
end

def tree() -> Node[Msg]
  on = ->(value: Bool) { Msg.On(value) }
  picked = ->(index: Int) { Msg.Picked(index) }
  level = ->(value: Float) { Msg.Level(value) }
  page = ->(event: WebEvent) { Msg.Page(event) }
  Node.Col([
    Node.Row([Node.Spacer, Node.Fill(Node.Text("a", Look.Title, Align.Middle))]),
    Node.Box(Node.Scroll("k", Node.Text("b", Look.Note, Align.End))),
    Node.Button("c", Msg.Pressed, Tone.Strong, true),
    Node.Button("d", Msg.Pressed, Tone.Quiet, false),
    Node.Toggle("e", true, on, true),
    Node.Checkbox("f", false, on, false),
    Node.Choice(["g", "h"], 1, picked, true),
    Node.Choice(["g"], 5, picked, true),
    Node.Slider(3.0, 2.0, 6.0, level, true),
    Node.Slider(3.0, 2.0, 2.0, level, true),
    Node.Progress(0.5),
    Node.Field("i", "j", "l", ->(text: String) { Msg.Typed(text) }, true, true),
    Node.Web("m", "n", page, true),
    Node.Web("m", "n", page, false),
    Node.Fill(Node.Image("o", "r")),
    Node.IconButton("p", "q", Msg.Pressed, Tone.Strong, true),
    Node.Canvas("s", "t"),
  ])
end

def words(line: Wire.Line) -> String
  "#{line.kind} #{Wire.flags(line)} #{line.value} #{line.children} #{line.texts.join("|")}"
end
