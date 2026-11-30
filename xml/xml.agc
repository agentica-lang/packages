## XML written safely. A tree of elements, attributes and texts goes to text with every text and attribute value
## escaped, and a name or a character that XML 1.0 does not allow is an error, never broken XML. A namespace is a
## prefixed name and an `xmlns` attribute; nothing resolves it.

import Tree from "src/tree"
import Writer from "src/writer"

export Tree.Attr
export Tree.Element
export Tree.Node

## An attribute.
def attr(name: String, value: String) -> Tree.Attr = Tree.Attr(name: name, value: value)

## A text node.
def text(value: String) -> Tree.Node = Tree.Node.Text(value)

## An element as a child of another.
def element(name: String, attributes: List[Tree.Attr] = [], children: List[Tree.Node] = []) -> Tree.Node
  Tree.Node.Element(Tree.Element(name: name, attributes: attributes, children: children))
end

## The XML of `root`, after the XML declaration unless `declaration` is false. An element with no children is
## written as `<name/>`. Fails with `xml.invalid_name`, `xml.invalid_char` or `xml.duplicate_attribute`.
def to_s(root: Tree.Element, declaration: Bool = true) -> Result[String] = Writer.write(root, declaration)
