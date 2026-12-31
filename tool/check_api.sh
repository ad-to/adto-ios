#!/usr/bin/env bash
# Compares the public API of the built package with tool/public-api.txt, so
# that nothing becomes public, changes or disappears without a line in the diff.
#
#   tool/check_api.sh <the folder with AdtoSDK.swiftmodule> [--update]
#
# The folder must be from a build for a device (Release-iphoneos).
set -euo pipefail
cd "$(dirname "$0")/.."
products="${1:?usage: tool/check_api.sh <the folder with AdtoSDK.swiftmodule> [--update]}"
baseline=tool/public-api.txt
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT

for module in AdtoSDK AdtoShared AdtoAdId; do
  xcrun swift-symbolgraph-extract -module-name "$module" -I "$products" -output-dir "$temp" \
    -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" -target arm64-apple-ios15.0 \
    -minimum-access-level public -skip-synthesized-members
  [ -f "$temp/$module.symbols.json" ] || { echo "error: nothing read from $module" >&2; exit 2; }
done

python3 - "$temp" >"$temp/api.txt" <<'PYTHON'
import glob, json, sys

lines = set()
for path in glob.glob(sys.argv[1] + "/*.symbols.json"):
    graph = json.load(open(path))
    module = graph["module"]["name"]
    names = {s["identifier"]["precise"]: ".".join(s["pathComponents"]) for s in graph["symbols"]}
    for symbol in graph["symbols"]:
        name = names[symbol["identifier"]["precise"]]
        code = "".join(part["spelling"] for part in symbol.get("declarationFragments", []))
        lines.add(f"{module} {name}: {' '.join(code.split())}")
    for relation in graph["relationships"]:
        if relation["kind"] == "conformsTo" and relation["source"] in names:
            target = names.get(relation["target"]) or relation.get("targetFallback") or relation["target"]
            lines.add(f"{module} {names[relation['source']]}: conforms to {target}")
print("\n".join(sorted(lines)) or "(no public API)")
PYTHON

if [ "${2:-}" = "--update" ]; then
  cp "$temp/api.txt" "$baseline"
  echo "wrote $baseline"
elif diff -u "$baseline" "$temp/api.txt"; then
  echo "public API: as in $baseline"
else
  echo "error: the public API changed. If that is wanted: tool/check_api.sh $products --update" >&2
  exit 1
fi
