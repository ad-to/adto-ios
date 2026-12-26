#!/usr/bin/env bash
# Formats the Swift files with the toolchain's own swift-format, or checks them.
#
#   tool/format.sh           format
#   tool/format.sh --check   exit 1 when a file is not formatted
#
# The copied files are left out: they are formatted where they come from.
set -euo pipefail
cd "$(dirname "$0")/.."

files=()
while IFS= read -r file; do files+=("$file"); done < <(
  find Package.swift HostTests/Package.swift Sources Tests TestApp Example -name '*.swift' \
    -not -path 'Sources/AdtoShared/Copied/*' -not -path 'Tests/Shared/*' | sort
)

if [ "${1:-}" = "--check" ]; then
  xcrun swift-format lint --strict --parallel "${files[@]}"
  echo "${#files[@]} Swift files are formatted"
else
  xcrun swift-format format --in-place --parallel "${files[@]}"
fi
