## The lines between `steps.agc` and `driver.agc`.

import Mcp from "../src/mcp"

## `start` (with `server` and `options`), `tools`, `call` (the tool `name`, with `text` as its `text` argument, or no
## argument when it is empty) or `stop`.
struct Request
  op: String
  server: Optional[Mcp.Server] = none
  options: Optional[Mcp.Options] = none
  name: String = ""
  text: String = ""
end

## The value of a call, or its error, and how long it took.
struct Reply
  value: JSON.Value
  error: String = ""
  code: String = ""
  message: String = ""
  ms: Int
end
