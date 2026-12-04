Feature: Transforms of images
  Each case is a small image written out in the table and the pixels a transform gives, worked out by hand. Pixels are
  listed row by row, the bands of a pixel next to each other. The source image is closed before the pixels are read,
  since a result keeps what it needs.

  Scenario Outline: Crop, flip and rotate move whole pixels
    Then the <w> by <h> image of <bands> bands of "U8" with the pixels "<pixels>" under "<transform>" is <w2> by <h2> with the pixels "<expected>"

    Examples:
      | w | h | bands | pixels                     | transform    | w2 | h2 | expected    |
      | 3 | 2 | 1     | 1 2 3 4 5 6                | crop 1 0 2 2 | 2  | 2  | 2 3 5 6     |
      | 3 | 2 | 1     | 1 2 3 4 5 6                | crop 2 1 1 1 | 1  | 1  | 6           |
      | 2 | 2 | 3     | 1 2 3 4 5 6 7 8 9 10 11 12 | crop 1 1 1 1 | 1  | 1  | 10 11 12    |
      | 3 | 2 | 1     | 1 2 3 4 5 6                | flip h       | 3  | 2  | 3 2 1 6 5 4 |
      | 3 | 2 | 1     | 1 2 3 4 5 6                | flip v       | 3  | 2  | 4 5 6 1 2 3 |
      | 2 | 1 | 2     | 10 11 20 21                | flip h       | 2  | 1  | 20 21 10 11 |
      | 3 | 2 | 1     | 1 2 3 4 5 6                | rotate 90    | 2  | 3  | 4 1 5 2 6 3 |
      | 3 | 2 | 1     | 1 2 3 4 5 6                | rotate 180   | 3  | 2  | 6 5 4 3 2 1 |
      | 3 | 2 | 1     | 1 2 3 4 5 6                | rotate 270   | 2  | 3  | 3 6 2 5 1 4 |
      | 3 | 2 | 1     | 1 2 3 4 5 6                | rotate -90   | 2  | 3  | 3 6 2 5 1 4 |
      | 3 | 2 | 1     | 1 2 3 4 5 6                | rotate 450   | 2  | 3  | 4 1 5 2 6 3 |
      | 2 | 1 | 2     | 10 11 20 21                | rotate 90    | 1  | 2  | 10 11 20 21 |

  # libvips converts to grey through the luminance of linear light: red is 0.2126 of it, which is 127 in sRGB, and green
  # 0.7152, which is 220. Alpha is kept. A grey image becomes sRGB by copying its band, at its own depth.
  Scenario Outline: Colour conversions
    Then the <w> by <h> image of <bands> bands of "<format>" with the pixels "<pixels>" under "<transform>" is <w2> by <h2> with the pixels "<expected>"

    Examples:
      | w | h | bands | format | pixels                            | transform | w2 | h2 | expected                               |
      | 4 | 1 | 3     | U8     | 0 0 0 255 255 255 255 0 0 0 255 0 | grey      | 4  | 1  | 0 255 127 220                          |
      | 1 | 1 | 4     | U8     | 255 0 0 128                       | grey      | 1  | 1  | 127 128                                |
      | 3 | 1 | 1     | U8     | 0 100 255                         | srgb      | 3  | 1  | 0 0 0 100 100 100 255 255 255          |
      | 1 | 1 | 2     | U8     | 100 50                            | srgb      | 1  | 1  | 100 100 100 50                         |
      | 3 | 1 | 1     | U16    | 0 1000 65535                      | srgb      | 3  | 1  | 0 0 0 1000 1000 1000 65535 65535 65535 |

  # A cast keeps each value, cut toward zero and clamped to the range of the new format.
  Scenario Outline: Cast keeps the values
    Then the <w> by <h> image of 1 bands of "<format>" with the pixels "<pixels>" under "cast <to>" is <w> by <h> with the pixels "<expected>"

    Examples:
      | w | h | format | pixels               | to  | expected   |
      | 3 | 1 | U8     | 0 128 255            | f32 | 0 128 255  |
      | 3 | 1 | U8     | 0 128 255            | u16 | 0 128 255  |
      | 4 | 1 | F32    | -1.5 0.75 2.5 300.25 | u8  | 0 0 2 255  |
      | 4 | 1 | F32    | -1.5 0.75 2.5 300.25 | u16 | 0 0 2 300  |
      | 4 | 1 | F32    | -1.5 0.75 2.5 300.25 | i16 | -1 0 2 300 |
      | 3 | 1 | U16    | 0 300 65535          | u8  | 0 255 255  |

  # Linear enlarges a step edge with the centre of each output pixel at (x + 0.5) / scale - 0.5 of the input: by 2, at
  # -0.25, 0.25, 0.75 and 1.25, so 0, a quarter, three quarters and all of 255; by 3, at -1/3, 0, 1/3, 2/3, 1 and 4/3.
  # The same edge enlarges down a column, and down after a shrink across. Cubic (Catmull-Rom) weighs the four input
  # pixels nearest the second output pixel -0.0703, 0.8672, 0.2266 and -0.0234, so it is 255 * (0.2266 - 0.0234), 52;
  # the ends clamp to 0 and 255. A shrink by 2 with Linear weighs the four nearest pixels 1, 3, 3, 1 (the edge pixel
  # repeats): (255 * 1) / 8 is 32 and (255 * 7) / 8 is 223; a second band shrinks on its own. A shrink by 2 of a bar 2
  # pixels wide gives each kernel its own middle: 139 for Cubic, 140 for Lanczos 2, 148 for Lanczos 3 (their lobes below
  # 0 clamp the ends to 0). A shrink by 8 is a box shrink by 4 (0 and 64), then that shrink by 2 with Linear: 64 / 2.
  # Lanczos 3 keeps a flat image flat. Nearest takes the pixel at the centre of each output pixel.
  Scenario Outline: Resize with a kernel
    Then the <w> by <h> image of <bands> bands of "U8" with the pixels "<pixels>" under "resize <w2> <h2> <kernel>" is <w2> by <h2> with the pixels "<expected>"

    Examples:
      | w | h | bands | pixels                  | kernel   | w2 | h2 | expected           |
      | 2 | 1 | 1     | 0 255                   | linear   | 4  | 1  | 0 64 191 255       |
      | 2 | 1 | 1     | 0 255                   | linear   | 6  | 1  | 0 0 85 170 255 255 |
      | 2 | 1 | 1     | 0 255                   | cubic    | 4  | 1  | 0 52 203 255       |
      | 4 | 1 | 1     | 0 0 255 255             | linear   | 2  | 1  | 32 223             |
      | 4 | 1 | 2     | 0 10 0 10 255 20 255 20 | linear   | 2  | 1  | 32 11 223 19       |
      | 1 | 2 | 1     | 0 255                   | linear   | 1  | 4  | 0 64 191 255       |
      | 2 | 2 | 1     | 0 0 255 255             | linear   | 1  | 4  | 0 64 191 255       |
      | 8 | 1 | 1     | 0 0 0 255 255 0 0 0     | cubic    | 4  | 1  | 0 139 139 0        |
      | 8 | 1 | 1     | 0 0 0 255 255 0 0 0     | lanczos2 | 4  | 1  | 0 140 140 0        |
      | 8 | 1 | 1     | 0 0 0 255 255 0 0 0     | lanczos3 | 4  | 1  | 0 148 148 0        |
      | 8 | 1 | 1     | 0 0 0 0 0 0 0 255       | linear   | 1  | 1  | 32                 |
      | 6 | 1 | 1     | 77 77 77 77 77 77       | lanczos3 | 2  | 1  | 77 77              |
      | 2 | 1 | 1     | 1 2                     | nearest  | 4  | 1  | 1 1 2 2            |
      | 4 | 2 | 1     | 1 2 3 4 5 6 7 8         | nearest  | 2  | 1  | 6 8                |

  Scenario: Lanczos enlarges as Cubic
    Then the pixels "rgb.raw" as 16 by 12 with 3 bands of "U8" enlarged to 40 by 30 are the same for Cubic, Lanczos 2 and Lanczos 3

  Scenario: An enlarge keeps the colour next to a transparent pixel
    Then an enlarge keeps the colour of a pixel that is next to a transparent one

  Scenario: Each kernel gives its own pixels
    Then the pixels "photo.raw" as 64 by 48 with 3 bands of "U8" resized to 40 by 30 differ by kernel

  Scenario: A chain of transforms outlives the images it came through
    Then the pixels "rgba.raw" as 9 by 7 with 4 bands of "U8" turn a quarter and back

  # Each task makes an image of its own: a resource belongs to the task that made it.
  Scenario: Independent lazy images are read in parallel tasks
    Then 4 tasks resize an image of "photo.raw" repeated to 1000 by 750 down to 250 by 188

  # Nothing is read, so the largest sizes cost nothing: the most on one side, and the most pixels.
  Scenario Outline: A resize up to the limits is accepted
    Then a resize to <width> by <height> is accepted

    Examples:
      | width    | height   |
      | 10000000 | 1        |
      | 1        | 10000000 |
      | 16384    | 16384    |
