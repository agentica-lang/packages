## The writer: one pass over the tree with a stack of frames, so a tree as deep as memory allows is written with no
## nested calls. Every name and text is checked as it is written, and the first failure is the result.

import Errors from "errors"
import Rules from "rules"
import Tree from "tree"

DECLARATION = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"

def write(root: Tree.Element, declaration: Bool) -> Result[String]
  names = Rules.names()
  parts: List[String] = []
  if declaration
    parts = parts.push(DECLARATION)
  end

  parts = parts.push(try open_tag(names, root))
  stack = Stack(items: [], count: 0)
  if !root.children.empty?
    stack = push(stack, Frame(element: root, index: 0))
  end

  while stack.count > 0
    frame = stack.items[stack.count - 1]
    if frame.index == frame.element.children.size
      parts = parts.push("</#{frame.element.name}>")
      stack = stack.with(count: stack.count - 1)
      next
    end

    stack = stack.with(items: stack.items.set(stack.count - 1, frame.with(index: frame.index + 1)))
    case frame.element.children[frame.index]
      Tree.Node.Text(value) ->
        try Rules.check_text(value, "the text of <#{frame.element.name}>")
        parts = parts.push(escape_text(value))
      Tree.Node.Element(child) ->
        parts = parts.push(try open_tag(names, child))
        if !child.children.empty?
          stack = push(stack, Frame(element: child, index: 0))
        end
    end
  end

  ok(parts.join(""))
end

private

struct Frame
  element: Tree.Element
  index: Int
end

struct Stack
  items: List[Frame]
  count: Int
end

# A slot past `count` is free, so a pop copies nothing.
def push(stack: Stack, frame: Frame) -> Stack
  if stack.count < stack.items.size
    return stack.with(items: stack.items.set(stack.count, frame), count: stack.count + 1)
  end

  stack.with(items: stack.items.push(frame), count: stack.count + 1)
end

# The tag that opens `element`, closed with `/>` when it has no children.
def open_tag(names: Rules.Names, element: Tree.Element) -> Result[String]
  try Rules.check_name(names, element.name, "element")
  attributes = try attributes_text(names, element)
  end_mark = ">"
  if element.children.empty?
    end_mark = "/>"
  end

  ok("<#{element.name}#{attributes}#{end_mark}")
end

def attributes_text(names: Rules.Names, element: Tree.Element) -> Result[String]
  return ok("") if element.attributes.empty?

  seen: Set[String] = Set.new([])
  parts: List[String] = []
  for attribute in element.attributes
    try Rules.check_name(names, attribute.name, "attribute")
    if seen.include?(attribute.name)
      return Errors.duplicate_attribute("attribute \"#{attribute.name}\" is written twice on <#{element.name}>")
    end

    seen = seen.add(attribute.name)
    try Rules.check_text(attribute.value, "the attribute \"#{attribute.name}\" of <#{element.name}>")
    parts = parts.push(" #{attribute.name}=\"#{escape_attribute(attribute.value)}\"")
  end

  ok(parts.join(""))
end

# A carriage return is a reference, for a reader would turn the character into a line feed.
def escape_text(text: String) -> String
  text.replace("&", "&amp;")
    .replace("<", "&lt;")
    .replace(">", "&gt;")
    .replace("\"", "&quot;")
    .replace("'", "&apos;")
    .replace("\r", "&#13;")
end

# A reader turns each of these three into a space, so they are references too.
def escape_attribute(text: String) -> String = escape_text(text).replace("\t", "&#9;").replace("\n", "&#10;")
