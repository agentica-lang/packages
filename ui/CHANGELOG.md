# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [0.3.0] - 2026-12-25

- **Breaking:** a `case` over all of `Ui.Node` needs `Node.Canvas`, and one over all of `Ui.Sub` needs `Sub.Frames`.
- Add `Ui.canvas(key, label = "")`, a place for a picture of rectangles, circles, lines and polygons (`Ui.Shape`), which `App.paint` gives from the model: kind 16 of a line. It needs a screen with the new `Screen.paint`; on another one its label shows.
- Add `Sub.Frames(ms, work)`, a message for a picture that moves: after it only the canvases are painted, so it costs the same beside a long list. `view` is not called for it.

## [0.2.0] - 2026-12-25

- **Breaking:** a `case` over all of `Ui.Node` needs `Node.Image` and `Node.IconButton`.
- Add `Ui.image(file, label = "")`, a picture from a file of the machine, which moves when the file is an animation: kind 14 of a line. It needs a screen that knows the kind.
- Add `Ui.icon_button(file, label, msg)`, a button with the icon of an SVG file in place of a text: kind 15 of a line. It needs a screen that knows the kind.

## [0.1.0] - 2026-12-25

- Add `ui`, moved from `agentica-micro` with no change of behavior: the widgets (`Ui.Node`, `text`, `button`, `toggle`, `checkbox`, `choice`, `slider`, `progress`, `field`, `web`), the lines of a tree (`pkg/ui/wire`) and `Ui.run`, which runs a `Ui.App` on a `Ui.Screen`, the functions that a platform gives. Needs Agentica 0.49.0.
