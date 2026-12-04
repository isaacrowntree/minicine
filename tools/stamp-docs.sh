#!/bin/sh
# The docs site's CSS and JS are cached for a year (Cloudflare), so index.html links them with a hash of their
# contents: a changed file gets a new URL. Run after editing docs/style.css or docs/site.js.
set -eu
cd "$(dirname "$0")/../docs"
for f in style.css site.js; do
  h=$(shasum "$f" | cut -c1-10)
  sed -i.bak -E "s#${f}(\?v=[0-9a-f]+)?\"#${f}?v=${h}\"#" index.html && rm -f index.html.bak
done
grep -oE '(style\.css|site\.js)\?v=[0-9a-f]+' index.html
