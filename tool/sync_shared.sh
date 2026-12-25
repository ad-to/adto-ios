#!/usr/bin/env bash
# Copies the files this SDK shares with the other AdTo SDKs from flutter_adto,
# byte for byte, or checks that they are still the same:
#
#   - the four Swift files that read the device, and the privacy manifest
#   - the tests of the install dates
#   - the server's sample answers (wire/) and the link cases (url-cases.json)
#
#   tool/sync_shared.sh           copy
#   tool/sync_shared.sh --check   exit 1 when a file differs, is missing or is extra
#
# The commit is in tool/shared-source.txt. The repository is read from
# ../flutter_adto, or from FLUTTER_ADTO_REPO. Its checked-out files don't
# matter: only the commit is read. Without the repository or the commit this
# fails, with --check too.
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
source_repo="${FLUTTER_ADTO_REPO:-$here/../flutter_adto}"
commit="$(grep -E '^[0-9a-f]{40}$' "$here/tool/shared-source.txt" || true)"

fail() {
  echo "error: $1" >&2
  exit 2
}

[ $# -eq 0 ] || [ "$*" = "--check" ] || fail "usage: tool/sync_shared.sh [--check]"
[ -n "$commit" ] || fail "no full commit id in tool/shared-source.txt"
git -C "$source_repo" rev-parse --git-dir >/dev/null 2>&1 ||
  fail "flutter_adto not found at $source_repo (set FLUTTER_ADTO_REPO)"
git -C "$source_repo" cat-file -e "$commit^{commit}" 2>/dev/null ||
  fail "commit $commit is not in $source_repo (fetch it first)"

temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT

# The expected copies, laid out as in this repository.
take() { # <path in flutter_adto> <path here>
  mkdir -p "$temp/$(dirname "$2")"
  git -C "$source_repo" show "$commit:$1" >"$temp/$2" || fail "$1 is not in $commit"
}

for name in AdtoDevice.swift AdtoInstallDates.swift AdtoKeychain.swift AdtoPasteTargetView.swift PrivacyInfo.xcprivacy; do
  take "ios/flutter_adto/Sources/flutter_adto/$name" "Sources/AdtoShared/Copied/$name"
done
take ios/native_tests/Tests/AdtoInstallTests/AdtoInstallDatesTests.swift Tests/Shared/AdtoInstallDatesTests.swift
take test/fixtures/url-cases.json Tests/Fixtures/url-cases.json
wire="$(git -C "$source_repo" ls-tree --name-only "$commit" test/fixtures/wire/)"
[ -n "$wire" ] || fail "no wire files in $commit"
for path in $wire; do
  take "$path" "Tests/Fixtures/wire/$(basename "$path")"
done

# These folders hold copies and nothing else.
folders="Sources/AdtoShared/Copied Tests/Shared Tests/Fixtures"

if [ "${1:-}" = "--check" ]; then
  status=0
  for folder in $folders; do
    diff -rq "$temp/$folder" "$here/$folder" || status=1
  done
  if [ $status -ne 0 ]; then
    echo "error: the shared files differ from flutter_adto $commit" >&2
    exit 1
  fi
  echo "$(find "$temp" -type f | wc -l | tr -d ' ') shared files match flutter_adto $commit"
else
  for folder in $folders; do
    rm -rf "${here:?}/$folder"
    mkdir -p "$here/$(dirname "$folder")"
    cp -R "$temp/$folder" "$here/$folder"
  done
  echo "copied $(find "$temp" -type f | wc -l | tr -d ' ') shared files from flutter_adto $commit"
fi
