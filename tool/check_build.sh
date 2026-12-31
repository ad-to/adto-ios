#!/usr/bin/env bash
# Looks at the builds of TestApp, which has AdtoSDK alone, and TestAppAdId, which also has
# AdtoAdId, and fails when:
#
#   - a privacy manifest is not in its app, or is not the one in Sources
#   - AdtoSDK, or the app with it alone, names Apple's advertising id or tracking frameworks,
#     as a linked framework, a symbol or a text, or has the manifest of AdtoAdId
#   - AdtoAdId does not link them
#
#   tool/check_build.sh <the folder with TestApp.app and TestAppAdId.app>
set -euo pipefail
sources="$(cd "$(dirname "$0")/.." && pwd)/Sources"
products="${1:?usage: tool/check_build.sh <the folder with TestApp.app and TestAppAdId.app>}"
status=0
problem() {
  echo "error: $1" >&2
  status=1
}

for file in AdtoSDK.o AdtoShared.o AdtoAdId.o TestApp.app/TestApp TestAppAdId.app/TestAppAdId; do
  [ -f "$products/$file" ] || { echo "error: $products/$file is missing" >&2; exit 1; }
done

manifest() { # <app> <target> <manifest in Sources>
  local file="$products/$1.app/adto-ios_$2.bundle/PrivacyInfo.xcprivacy"
  if [ ! -f "$file" ]; then
    problem "no privacy manifest at $file"
  elif ! diff <(plutil -convert xml1 -o - "$sources/$3") <(plutil -convert xml1 -o - "$file"); then
    problem "$1 has another privacy manifest of $2 than Sources"
  else
    echo "$1: has the privacy manifest of $2"
  fi
}
manifest TestApp AdtoShared AdtoShared/Copied/PrivacyInfo.xcprivacy
manifest TestAppAdId AdtoShared AdtoShared/Copied/PrivacyInfo.xcprivacy
manifest TestApp AdtoSDK AdtoSDK/PrivacyInfo.xcprivacy
manifest TestAppAdId AdtoSDK AdtoSDK/PrivacyInfo.xcprivacy
manifest TestAppAdId AdtoAdId AdtoAdId/PrivacyInfo.xcprivacy
[ ! -e "$products/TestApp.app/adto-ios_AdtoAdId.bundle" ] || problem "TestApp has the privacy manifest of AdtoAdId"

# The object files, because a linker drops what an app does not use.
names() { LC_ALL=C grep -a -o -E "$1" "$2" | sort -u | tr '\n' ' ' || true; }
forbidden='AdSupport|AppTrackingTransparency|ASIdentifierManager|ATTrackingManager|advertisingIdentifier'
for file in AdtoSDK.o AdtoShared.o TestApp.app/TestApp; do
  found="$(names "$forbidden" "$products/$file")"
  if [ -n "$found" ]; then
    problem "$(basename "$file") names $found"
  else
    echo "$(basename "$file"): no advertising id, no tracking"
  fi
done
# This way of looking must find a framework that is linked.
[ -n "$(names AdServices "$products/AdtoShared.o")" ] || { echo "error: the check can't see frameworks" >&2; exit 1; }

linked="$(otool -L "$products/TestAppAdId.app/TestAppAdId")"
for framework in AdSupport AppTrackingTransparency; do
  [ -n "$(names "$framework" "$products/AdtoAdId.o")" ] || problem "AdtoAdId.o does not name $framework"
  if grep -q "/$framework.framework/" <<<"$linked"; then
    echo "TestAppAdId: links $framework"
  else
    problem "TestAppAdId does not link $framework"
  fi
done

exit $status
