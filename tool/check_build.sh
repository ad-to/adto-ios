#!/usr/bin/env bash
# Looks at a build of TestApp and fails when:
#
#   - the privacy manifest is not in the app, or is not the one in Sources
#   - the SDK names Apple's advertising id or tracking frameworks, as a linked
#     framework, a symbol or a text
#
#   tool/check_build.sh <the folder with TestApp.app>
set -euo pipefail
source="$(cd "$(dirname "$0")/.." && pwd)/Sources/AdtoShared/Copied/PrivacyInfo.xcprivacy"
products="${1:?usage: tool/check_build.sh <the folder with TestApp.app>}"
status=0

manifest="$products/TestApp.app/adto-ios_AdtoShared.bundle/PrivacyInfo.xcprivacy"
if [ ! -f "$manifest" ]; then
  echo "error: no privacy manifest at $manifest" >&2
  status=1
elif ! diff <(plutil -convert xml1 -o - "$source") <(plutil -convert xml1 -o - "$manifest"); then
  echo "error: the app has another privacy manifest than Sources" >&2
  status=1
else
  echo "privacy manifest: in the app"
fi

# The object files, because a linker drops what an app does not use.
names() { LC_ALL=C grep -a -o -E "$1" "$2" | sort -u | tr '\n' ' ' || true; }
forbidden='AdSupport|AppTrackingTransparency|ASIdentifierManager|ATTrackingManager|advertisingIdentifier'
for file in "$products/AdtoSDK.o" "$products/AdtoShared.o" "$products/TestApp.app/TestApp"; do
  [ -f "$file" ] || { echo "error: $file is missing" >&2; exit 1; }
  found="$(names "$forbidden" "$file")"
  if [ -n "$found" ]; then
    echo "error: $(basename "$file") names $found" >&2
    status=1
  else
    echo "$(basename "$file"): no advertising id, no tracking"
  fi
done
# This way of looking must find the framework that is linked.
[ -n "$(names AdServices "$products/AdtoShared.o")" ] || { echo "error: the check can't see frameworks" >&2; exit 1; }

exit $status
