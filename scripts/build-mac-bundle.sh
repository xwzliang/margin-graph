#!/bin/bash
# Build both executables for a relocatable .app. SwiftPM's native resource
# accessor searches beside the executable package and in the build tree.
# Use the signed Resources directory in an app, without editing checkouts.
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${1:-debug}"
bin_dir="$(swift build -c "$configuration" --show-bin-path)"
overlay="$bin_dir/math-resources.json"
mkdir -p "$bin_dir"
python3 - "$bin_dir" "$overlay" "$configuration" <<'PY'
import json, pathlib, sys
root = pathlib.Path(sys.argv[1]).resolve()
config_dir = sys.argv[3].capitalize()
accessor = root / 'SwiftMath.build/DerivedSources/resource_bundle_accessor.swift'
if not accessor.exists():
    out_accessor = pathlib.Path('.build/out/Intermediates.noindex').resolve() / f'SwiftMath.build/{config_dir}/SwiftMath-t.build/DerivedSources/resource_bundle_accessor.swift'
    if out_accessor.exists():
        accessor = out_accessor
replacement = pathlib.Path('scripts/MathResources.swift').resolve()
output = pathlib.Path(sys.argv[2])
contents = json.dumps({'version': 0, 'roots': [
    {'type': 'file', 'name': str(accessor), 'external-contents': str(replacement)}
]})
if not output.exists() or output.read_text() != contents:
    output.write_text(contents)
PY
for product in MarginGraphApp margingraph-org-sync; do
    swift build -c "$configuration" --product "$product" -Xswiftc -vfsoverlay -Xswiftc "$overlay"
done
# Fail at packaging time if a toolchain update changes accessor generation.
grep -aFq 'Missing bundled math fonts' "$bin_dir/MarginGraphApp"
test -s "$bin_dir/SwiftMath_SwiftMath.bundle/mathFonts.bundle/latinmodern-math.otf" \
    || test -s "$bin_dir/SwiftMath_SwiftMath.bundle/Contents/Resources/mathFonts.bundle/latinmodern-math.otf"
