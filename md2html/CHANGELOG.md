# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [0.4.0] - 2026-12-04

- Read GFM bare autolinks for `www.` addresses, HTTP and HTTPS URLs, and email addresses, with GFM punctuation and domain rules. The same scheme allow-list, escaping and `Options.rel` apply.
- **Breaking:** `Options` has a new field, `autolinks: Bool = true`, so a record built with every field needs it, and bare addresses now link by default. Set `autolinks: false` to keep them as text.

## [0.3.0] - 2026-12-04

- Read GFM pipe tables: a header row, a delimiter row whose colons align the columns, and body rows, with inlines and `\|` in the cells. An alignment is the `align` attribute, which a strict CSP allows. Tables count toward `max_depth`, and a text without a table gives the same HTML as before.
- **Breaking:** with tables on by default, a text that holds a table now renders it as one; `Options.tables: false` keeps it a paragraph. `Block` has the new variant `Table`, with the new enum `Align`, so a `case` on `Block` needs a branch for it.

## [0.2.0] - 2026-11-30

- **Breaking:** needs Agentica 0.40.0. `md2html.agc` moved to `src/`, because Agentica 0.40 resolves `pkg/md2html/md2html` only inside `src/` of a package that has one; the import does not change.
- Depends on `grammy` 0.2.0.

## [0.1.0] - 2026-11-30

- Add `md2html`: Markdown to safe HTML. `Md2html.parse` reads the CommonMark blocks (paragraphs, ATX and setext headings, thematic breaks, indented and fenced code, block quotes, nested lists) into a public tree, `Md2html.render` writes it with every text escaped and raw HTML as text, and `Md2html.to_html` does both; `Options` has CSS classes per tag and a depth limit, which `render` also holds to for a tree built by hand. Needs Agentica 0.39.1.
- Read the inlines: emphasis, strong emphasis, code spans, links, images, autolinks, backslash escapes, entities and hard line breaks, with the `Inline` variants `Code`, `HardBreak`, `Emphasis`, `Strong`, `Link` and `Image`.
- Write a link only to `http`, `https` and `mailto`, with `rel="nofollow"` or the new `Options.rel`; write images only with the new `Options.images` and from `http` or `https`.
- Depend on grammy 0.1.0, which splits the inlines into tokens.
