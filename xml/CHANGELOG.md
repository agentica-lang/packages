# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [0.1.0] - 2026-11-30

- Add `xml`, a safe XML writer. `Xml.to_s` writes a tree of `Xml.Element`, attributes and text nodes (`Xml.element`, `Xml.text`, `Xml.attr`) after the XML declaration, escapes every text and attribute value, and refuses a name or a character that XML 1.0 does not allow (`xml.invalid_name`, `xml.invalid_char`) and an attribute written twice (`xml.duplicate_attribute`). Needs Agentica 0.39.1.
