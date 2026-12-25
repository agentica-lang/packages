# Every target runs in each folder that has an agentica.toml, with the Agentica version of its AGENTICA_VERSION file:
# tools/agentica-for.sh finds that binary (the rules are in its header).
AGENTICA_FOR := tools/agentica-for.sh
# CI passes the changed packages: make test PACKAGES="prop native-gen" (a command line value wins over this line).
PACKAGES := $(patsubst %/agentica.toml,%,$(wildcard */agentica.toml))
# How many test files and scenarios of a package run at once.
JOBS ?= 4
# The head of the loop of each target: for each package, a subshell with the folder of its binary first on PATH, so
# that `agentica` (and a program that a test starts by that name) is its version; it prints the package and the
# version, and the recipe closes the subshell with `) done`.
EACH_PACKAGE = for p in $(PACKAGES); do a=$$($(AGENTICA_FOR) $$p); ( export PATH="$${a%/*}:$$PATH"; \
	echo "== $$p ($$(agentica --version))";

.PHONY: help install check fmt-check test doc-examples doc-examples-test catalog site site-catalog site-mounts site-serve site-tools

help:
	@echo "install    fetch the packages of each agentica.lock into deps/, and the test data of specs/fetch-suite.sh"
	@echo "check      type-check every .agc file of each package"
	@echo "fmt-check  fail when a file is not formatted (agentica fmt)"
	@echo "test       run the features of specs/ and the tests of test/ of each package"
	@echo "doc-examples run the agentica code blocks of the docs/ of each package (tools/doc_examples.agc)"
	@echo "doc-examples-test check that tools/doc_examples.agc fails on its fixture (doc-examples runs it first)"
	@echo "catalog    check that each package has a category and a description (tools/catalog.py), and the check itself"
	@echo "site       build the documentation site into site/public (the docs/ folder of each package)"
	@echo "site-serve serve the site on localhost for a preview"

# A package with no dependencies has no lock and nothing to fetch. The peer of the specs of a package (a program that
# uses another package) has a manifest of its own in specs/fixtures/ws_client, so that the package does not depend on
# it. specs/fetch-suite.sh fetches what a package does not commit (yaml: the yaml-test-suite), before
# the install builds its native module (audio: miniaudio.h).
install:
	@set -e; $(EACH_PACKAGE) \
		if [ -x $$p/specs/fetch-suite.sh ]; then $$p/specs/fetch-suite.sh; fi; \
		if [ -f $$p/agentica.lock ] || grep -qE '^[[:space:]]*prebuilt[[:space:]]*=' $$p/agentica.toml; then (cd $$p && agentica install); fi; \
		if [ -f $$p/specs/fixtures/ws_client/agentica.lock ]; then \
			echo "== $$p peer"; (cd $$p/specs/fixtures/ws_client && agentica install); \
		fi; \
	) done

check:
	@set -e; $(EACH_PACKAGE) cd $$p && agentica check) done

fmt-check:
	@set -e; $(EACH_PACKAGE) cd $$p && agentica fmt --check) done

test:
	@set -e; $(EACH_PACKAGE) cd $$p && agentica test --jobs $(JOBS)) done

# The examples of each docs/ folder: a block with `def main` runs (and matches the `output` block after it), any other
# is checked; the rules are in the header of tools/doc_examples.agc. The tool runs on the version of the package, so
# it must work on every version that a package declares.
doc-examples: doc-examples-test
	@set -e; $(EACH_PACKAGE) agentica tools/doc_examples.agc "$$a" $$p) done

# The fixture page has one block or fence per rule that fails, so the tool must exit 1 with exactly this summary and
# one located line (page:line:) per failure on stderr.
DOC_EXAMPLES_FIXTURE := tools/fixtures/doc_examples
DOC_EXAMPLES_FIXTURE_FAILED := 9
DOC_EXAMPLES_FIXTURE_SUMMARY := doc examples: 3 passed, $(DOC_EXAMPLES_FIXTURE_FAILED) failed, 1 fragments skipped
# It runs once on each version that PACKAGES declare.
doc-examples-test:
	@set -e; bins=$$(for p in $(PACKAGES); do $(AGENTICA_FOR) $$p || exit 1; done); \
	for a in $$(printf '%s\n' $$bins | sort -u); do \
		errors=$$(mktemp); \
		code=0; summary=$$($$a tools/doc_examples.agc $$a $(DOC_EXAMPLES_FIXTURE) 2>$$errors) || code=$$?; \
		located=$$(grep -cE '^$(DOC_EXAMPLES_FIXTURE)/docs/_index.md:[0-9]+:' $$errors || true); rm -f $$errors; \
		if [ $$code -ne 1 ] || [ "$$summary" != "$(DOC_EXAMPLES_FIXTURE_SUMMARY)" ] \
			|| [ "$$located" != "$(DOC_EXAMPLES_FIXTURE_FAILED)" ]; then \
			echo "doc-examples-test ($$($$a --version)): expected exit 1, '$(DOC_EXAMPLES_FIXTURE_SUMMARY)' and" \
				"$(DOC_EXAMPLES_FIXTURE_FAILED) located lines; got exit $$code, '$$summary' and $$located"; \
			exit 1; \
		fi; echo "doc-examples-test ($$($$a --version)): ok"; \
	done

# The category, the keywords and the description of each package are in the front matter of its docs/_index.md (the
# rules and the reason are in the header of tools/catalog.py); CI runs this in the plan job.
catalog:
	python3 -I tools/catalog.py
	python3 -I tools/catalog_test.py

# The documentation site (Hugo): the look, the layouts and the highlighter come from the docs theme, the submodule
# site/themes/docs-theme; the pages are the docs/ folder of each package. The theme's styles need Dart Sass.
HUGO ?= hugo
THEME := site/themes/docs-theme
DART_SASS ?= $(HOME)/.local/opt/dart-sass
site site-serve: export PATH := $(DART_SASS):$(PATH)
# Each docs/ folder is mounted as content/PACKAGE, so a package adds its docs by having the folder.
PACKAGE_DOCS := $(wildcard $(addsuffix /docs,$(PACKAGES)))
HUGO_CONFIG := --source site --config hugo.toml,mounts.toml

# Rewritten on every run: a new package or a removed docs/ folder shows at once.
site-mounts:
	@{ printf '[[module.mounts]]\n  source = "content"\n  target = "content"\n\n'; \
	for d in $(PACKAGE_DOCS); do \
		printf '[[module.mounts]]\n  source = "../%s"\n  target = "content/%s"\n\n' "$$d" "$${d%/docs}"; \
	done; } > site/mounts.toml

# The data of the home page's table and of the sidebar groups; it fails when a package has no category.
site-catalog:
	python3 -I tools/catalog.py --out site/data/catalog.json

# The theme and Dart Sass must be there before Hugo runs.
site-tools:
	@test -e $(THEME)/hugo.toml || { echo "The site needs its theme: git submodule update --init $(THEME)" >&2; exit 1; }
	@command -v sass >/dev/null || { echo "The site needs Dart Sass, on PATH or in $(DART_SASS)" >&2; exit 1; }

# The highlighter colors the Agentica code blocks after Hugo built the pages.
$(THEME)/highlight/node_modules: $(THEME)/highlight/package.json $(THEME)/highlight/package-lock.json
	npm ci --prefix $(THEME)/highlight --ignore-scripts --no-audit --no-fund
	touch $@

# --panicOnWarning: a link to a page that does not exist fails the build. --strict: the docs have agentica and
# signature blocks; --allow-unused-classes: their code does not use every color class of the grammar.
site: site-tools site-catalog site-mounts $(THEME)/highlight/node_modules
	$(HUGO) $(HUGO_CONFIG) --cleanDestinationDir --panicOnWarning $(HUGO_FLAGS)
	node $(THEME)/highlight/highlight.mjs --strict --allow-unused-classes site/public

# Agentica blocks stay plain here: the highlighter runs in `make site`.
site-serve: site-tools site-catalog site-mounts
	$(HUGO) server $(HUGO_CONFIG)
