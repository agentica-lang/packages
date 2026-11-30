# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

- Add `md2html`: Markdown to safe HTML. `Md2html.parse` reads the CommonMark blocks (paragraphs, ATX and setext headings, thematic breaks, indented and fenced code, block quotes, nested lists) into a public tree, `Md2html.render` writes it with every text escaped and raw HTML as text, and `Md2html.to_html` does both; `Options` has CSS classes per tag and a depth limit, which `render` also holds to for a tree built by hand. Needs Agentica 0.39.1.
