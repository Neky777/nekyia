#!/bin/bash
# Package the offline Canvas .fig exporter into the app bundle.
# Usage (from the repo root, as called by scripts/desktop.sh):
#   scripts/package-canvas-fig.sh "$app/Contents/Resources/CanvasFig"
set -euo pipefail

if [[ $# -ne 1 || -z "$1" ]]; then
    echo "usage: scripts/package-canvas-fig.sh <destination>" >&2
    exit 2
fi
dest="${1%/}"
if [[ "$dest" != */CanvasFig || -e "$dest" || -L "$dest" ]]; then
    echo "Use a new CanvasFig directory in the staged app" >&2
    exit 2
fi
root="$(cd "$(dirname "$0")/.." && pwd)"
src="$root/tools/canvas-fig"
for name in export.mjs package.json package-lock.json; do
    if [[ ! -f "$src/$name" ]]; then
        echo "package-canvas-fig: missing tools/canvas-fig/$name" >&2
        exit 1
    fi
done

# Runtime-only closure of export.mjs, pinned by tools/canvas-fig/package-lock.json.
# Update this list if export.mjs starts importing another package. Development,
# unused monorepo packages (shaders, elkjs, vue, etc.) are deliberately omitted.
runtime_packages=(
    @hpcc-js/wasm-zstd
    @jridgewell/sourcemap-codec
    @noble/hashes
    @open-pencil/canvaskit
    @open-pencil/core
    @open-pencil/dom-css
    @open-pencil/emit
    @open-pencil/fig
    @open-pencil/html-engine
    @open-pencil/kiwi
    @open-pencil/scene-graph
    @open-pencil/std
    @open-pencil/taffy
    @sveltejs/acorn-typescript
    @xmldom/xmldom
    acorn
    bidi-js
    character-entities
    character-entities-legacy
    comark
    css-tree
    cssesc
    culori
    dedent
    entities
    es-toolkit
    esrap
    fflate
    fnv1a-64
    harfbuzzjs
    html-void-elements
    idb
    image-size
    js-base64
    jsesc
    linkify-it
    markdown-exit
    mdn-data
    mdurl
    nanoevents
    opencc-js
    pixelmatch
    postcss-value-parser
    property-information
    punycode.js
    quickselect
    rbush
    source-map-js
    std-env
    svgpath
    tailwind-variants
    twirlwind
    uc.micro
    ufo
    unifont
    valibot
)

# Cache the pruned node_modules outside the source tree. The key and ready
# marker both bind it to the exact package-lock.json (and package.json) hashes.
if [[ -n "${NEKYIA_CANVAS_FIG_CACHE:-}" ]]; then
    cache_root="$NEKYIA_CANVAS_FIG_CACHE"
elif [[ -n "${XDG_CACHE_HOME:-}" ]]; then
    cache_root="$XDG_CACHE_HOME/nekyia-canvas-fig"
elif [[ -n "${HOME:-}" ]]; then
    cache_root="$HOME/Library/Caches/nekyia-canvas-fig"
else
    cache_root="${TMPDIR:-/tmp}/nekyia-canvas-fig-cache"
fi
lock_hash="$(shasum -a 256 "$src/package-lock.json" | awk '{print $1}')"
pkg_hash="$(shasum -a 256 "$src/package.json" | awk '{print $1}')"
script_hash="$(shasum -a 256 "$0" | awk '{print $1}')"
marker_text="v1 $lock_hash $pkg_hash $script_hash"
cache_entry="$cache_root/$lock_hash"
use_cache=0
if mkdir -p "$cache_root" 2>/dev/null && [[ -w "$cache_root" ]]; then
    use_cache=1
fi

tmp="$(mktemp -d "${TMPDIR:-/tmp}/nekyia-canvas-fig.XXXXXX")"
stage=""
cache_build=""
cleanup() {
    local status=$?
    if [[ -n "$stage" ]]; then rm -rf "$stage"; fi
    if [[ -n "$cache_build" ]]; then rm -rf "$cache_build"; fi
    rm -rf "$tmp"
    return "$status"
}
trap cleanup EXIT

modules=""
if (( use_cache )) && [[ -d "$cache_entry/node_modules" && -f "$cache_entry/ready" && "$(cat "$cache_entry/ready")" == "$marker_text" ]]; then
    modules="$cache_entry/node_modules"
else
    mkdir -p "$tmp/work" "$tmp/pruned"
    install -m 644 "$src/package.json" "$src/package-lock.json" "$tmp/work/"
    (
        cd "$tmp/work"
        npm ci --ignore-scripts --no-fund --no-audit
    )
    SRC_NODE_MODULES="$tmp/work/node_modules" \
    DEST_NODE_MODULES="$tmp/pruned/node_modules" \
    LOCK_FILE="$src/package-lock.json" \
    RUNTIME_PACKAGES="$(printf '%s\n' "${runtime_packages[@]}")" \
    node <<'NODE'
const fs = require('node:fs')
const path = require('node:path')

const src = process.env.SRC_NODE_MODULES
const dst = process.env.DEST_NODE_MODULES
const lock = JSON.parse(fs.readFileSync(process.env.LOCK_FILE, 'utf8'))
const packages = process.env.RUNTIME_PACKAGES.split('\n').filter(Boolean)

// Non-runtime directories/files: bindings, type sources, tests, fixtures and docs.
const dropDirs = new Set([
  '.bin', 'test', 'tests', '__tests__', 'testing', 'fixtures',
  '__fixtures__', 'docs', 'doc', 'example', 'examples', 'demo', 'demos',
  'demo-app', 'coverage', '.github', '.changeset', 'man', 'manpages',
  'benchmark', 'benchmarks'
])
const dropExts = new Set([
  '.map', '.ts', '.mts', '.cts', '.md', '.markdown', '.svelte', '.flow',
  '.yml', '.yaml', '.tsbuildinfo', '.cjs'
])
const licenseName = /^(licen[cs]e|copying|notice|third[-_ ]?party)/i

function isLicense(pkg, rel, name) {
  if (licenseName.test(name)) return true
  const parts = rel.split('/')
  if (parts.includes('LICENSES') || /licen[cs]e/i.test(name)) return true
  return false
}

function keepFile(pkg, rel, name) {
  if (isLicense(pkg, rel, name)) return true
  if (/^(\.DS_Store|\.gitignore|\.npmignore|\.editorconfig|\.eslintrc|\.prettierrc)/i.test(name)) return false
  if (name.endsWith('.d.ts') || name.endsWith('.d.mts') || name.endsWith('.d.cts')) return false
  if (/^(readme|changelog|history|contributing|code_of_conduct|security)(\.(md|markdown|txt|rst))?$/i.test(name)) return false
  if (/\.(test|spec)\.[cm]?[jt]sx?$/.test(name)) return false
  if (dropExts.has(path.extname(name).toLowerCase())) return false

  // es-toolkit ships ESM (.mjs) plus CJS (.js); the exporter only imports ESM.
  if (pkg === 'es-toolkit' && name.endsWith('.js')) return false
  // core only imports the single Traditional->Simplified character table.
  if (pkg === 'opencc-js') {
    return rel === 'package.json' || rel === 'dist/esm-lib/dict/TSCharacters.js'
  }
  // Export builds plain SVG paths and never invokes the HTML layout wasm.
  if (pkg === '@open-pencil/html-engine' && rel === 'wasm/html-engine.wasm') return false
  // Only the shaping wasm is used; the subset wasm is unused.
  if (pkg === 'harfbuzzjs' && rel === 'dist/harfbuzz-subset.wasm') return false
  return true
}

function dropDir(pkg, rel, name) {
  if (dropDirs.has(name)) return true
  if (pkg === '@open-pencil/html-engine' && rel === 'wasm') return false
  return false
}

function copyTree(from, to, pkg, rel) {
  fs.mkdirSync(to, { recursive: true })
  for (const entry of fs.readdirSync(from, { withFileTypes: true })) {
    const childRel = rel ? rel + '/' + entry.name : entry.name
    const childFrom = path.join(from, entry.name)
    if (entry.isSymbolicLink()) continue
    if (entry.isDirectory()) {
      if (dropDir(pkg, childRel, entry.name)) continue
      copyTree(childFrom, path.join(to, entry.name), pkg, childRel)
    } else if (entry.isFile()) {
      if (!keepFile(pkg, childRel, entry.name)) continue
      fs.copyFileSync(childFrom, path.join(to, entry.name))
    }
  }
}

for (const pkg of packages) {
  const locked = lock.packages && lock.packages['node_modules/' + pkg]
  if (!locked || typeof locked.version !== 'string') {
    throw new Error('package-lock.json has no entry for ' + pkg)
  }
  const from = path.join(src, pkg)
  const manifestPath = path.join(from, 'package.json')
  if (!fs.existsSync(manifestPath)) throw new Error('npm ci did not install ' + pkg)
  const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8'))
  if (manifest.version !== locked.version) {
    throw new Error(pkg + ' version ' + manifest.version + ' does not match lock ' + locked.version)
  }
  copyTree(from, path.join(dst, pkg), pkg, '')
}

const required = [
  '@open-pencil/canvaskit/dist/canvaskit.js',
  '@open-pencil/canvaskit/dist/canvaskit.wasm',
  '@open-pencil/core/assets/InterVariable.ttf',
  '@open-pencil/core/dist/io/formats/fig/index.js',
  '@open-pencil/taffy/dist/taffy.js',
  '@open-pencil/taffy/dist/taffy.wasm',
  'harfbuzzjs/dist/harfbuzz.js',
  'harfbuzzjs/dist/harfbuzz.wasm',
  'opencc-js/dist/esm-lib/dict/TSCharacters.js',
  'image-size/dist/esm/index.js',
  'svgpath/index.js',
  'svgpath/lib/svgpath.js'
]
for (const rel of required) {
  if (!fs.existsSync(path.join(dst, rel))) {
    throw new Error('missing runtime file ' + rel)
  }
}
NODE

    if (( use_cache )); then
        cache_build="$(mktemp -d "$cache_root/.build.XXXXXX")"
        cp -R "$tmp/pruned/node_modules" "$cache_build/node_modules"
        printf '%s\n' "$marker_text" > "$cache_build/ready"
        rm -rf "$cache_entry"
        mv "$cache_build" "$cache_entry"
        cache_build=""
        modules="$cache_entry/node_modules"
    else
        modules="$tmp/pruned/node_modules"
    fi
fi

parent="$(dirname "$dest")"
mkdir -p "$parent"
stage="$(mktemp -d "$parent/.CanvasFig.XXXXXX")"
install -m 644 "$src/export.mjs" "$stage/export.mjs"
install -m 644 "$src/package.json" "$stage/package.json"
install -m 644 "$src/package-lock.json" "$stage/package-lock.json"
cp -R "$modules" "$stage/node_modules"
chmod 755 "$stage"
if [[ -n "$(find "$stage" -type l -print -quit)" ]]; then
    echo "package-canvas-fig: refusing symlinks in staged output" >&2
    exit 1
fi
mv "$stage" "$dest"
stage=""
