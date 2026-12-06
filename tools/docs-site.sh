#!/usr/bin/env bash
# Builds the docs website (mkdocs.yml) from docs/ and README.md, which becomes the home
# page. GitHub Actions runs this on every push to main that changes the docs
# (.github/workflows/docs.yml); you can run it too:
#
#   pip install -r tools/docs-requirements.txt
#   tools/docs-site.sh           # build into build/site/
#   tools/docs-site.sh serve     # preview at http://127.0.0.1:8000 (rebuild to see edits)
set -euo pipefail
cd "$(dirname "$0")/.."

src=build/docs-src
rm -rf -- "$src"
mkdir -p "$src"
cp -r docs/. "$src/"
# The README links to docs/x.md; on the site the docs are at the top.
sed -e 's#](docs/#](#g' README.md > "$src/index.md"

case "${1:-build}" in
  build) mkdocs build --strict ;;   # broken links fail the build
  serve) mkdocs serve ;;
  *) echo "usage: $0 [build|serve]" >&2; exit 1 ;;
esac
