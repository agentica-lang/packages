## XML written and read safely. A tree of elements, attributes and texts goes to text with every text and attribute
## value escaped, and a name or a character that XML 1.0 does not allow is an error, never broken XML. `parse` reads
## text back into the same tree, strictly, with no DTD and no entity but the five predefined ones. A namespace is a
## prefixed name and an `xmlns` attribute: the reader checks that each prefix is declared, and resolves nothing.

import Tree from "tree"
import Reader from "reader"
import Writer from "writer"

export Tree.Attr
export Tree.Element
export Tree.Node
export Tree.Document
export Reader.ParseOptions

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

## The tree of `text`: its root element, with each run of text (character data, references and CDATA sections) as one
## text node, line ends as `\n`, and no comments or processing instructions. A DOCTYPE is an `xml.doctype` error
## unless `options.allow_doctype`, which skips it; an entity other than `lt`, `gt`, `amp`, `quot` and `apos` is
## `xml.entity`; malformed XML is `xml.syntax`; a prefix that is not declared, or a declaration that Namespaces in
## XML forbids, is `xml.namespace`; a limit of `options` passed `xml.limit`; and the errors of `to_s` for names,
## characters and attributes. Each error has `line` and `column` (in characters, from 1) in its `details`.
def parse(text: String, options: Reader.ParseOptions = Reader.ParseOptions()) -> Result[Tree.Document]
  Reader.parse(text, options)
end

## The first child element of `element` named `name`.
def find(element: Tree.Element, name: String) -> Optional[Tree.Element]
  for child in element.children
    case child
      Tree.Node.Element(found) if found.name == name -> return some(found)
      _ -> nil
    end
  end

  none
end

## The child elements of `element` named `name`, in order.
def find_all(element: Tree.Element, name: String) -> List[Tree.Element]
  found: List[Tree.Element] = []
  for child in element.children
    case child
      Tree.Node.Element(e) if e.name == name -> found = found.push(e)
      _ -> nil
    end
  end

  found
end

## The texts of the children of `element`, joined; the texts inside its child elements are not in it.
def text_of(element: Tree.Element) -> String
  parts: List[String] = []
  for child in element.children
    case child
      Tree.Node.Text(value) -> parts = parts.push(value)
      _ -> nil
    end
  end

  parts.join("")
end

## The value of the attribute `name` of `element`.
def attribute(element: Tree.Element, name: String) -> Optional[String]
  for attribute in element.attributes
    return some(attribute.value) if attribute.name == name
  end

  none
end
