# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [0.3.0] - 2026-12-02

- Add `Xml.parse`, a strict XML 1.0 reader into the tree that `Xml.to_s` writes: no DTD (`xml.doctype`), no entity but the five predefined ones and character references (`xml.entity`), limits on size, nodes, depth and attributes (`Xml.ParseOptions`, `xml.limit`), and the line and column of each error in `details`.
- `Xml.parse` checks namespaces: an undeclared prefix or a forbidden declaration is `xml.namespace`, and `Xml.ParseOptions.max_prefixes` bounds the prefixes in scope.
- `Xml.ParseOptions(allow_doctype: true)` skips a DOCTYPE whose internal subset holds only comments, processing instructions and element type and notation declarations; one that declares entities or attributes is still `xml.doctype`.
- Add `Xml.find`, `Xml.find_all`, `Xml.text_of` and `Xml.attribute` to read a parsed tree.

## [0.2.0] - 2026-11-30

- **Breaking:** needs Agentica 0.40.0. `xml.agc` moved to `src/`, because Agentica 0.40 resolves `pkg/xml/xml` only inside `src/` of a package that has one; the import does not change.

## [0.1.0] - 2026-11-30

- Add `xml`, a safe XML writer. `Xml.to_s` writes a tree of `Xml.Element`, attributes and text nodes (`Xml.element`, `Xml.text`, `Xml.attr`) after the XML declaration, escapes every text and attribute value, and refuses a name or a character that XML 1.0 does not allow (`xml.invalid_name`, `xml.invalid_char`) and an attribute written twice (`xml.duplicate_attribute`). Needs Agentica 0.39.1.
