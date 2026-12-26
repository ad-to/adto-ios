#!/usr/bin/env bash
# Checks that a commit can get the tag of a release, and prints what the changelog says about that
# version. Run it before you make the tag: Xcode finds a tag as soon as it is pushed.
#
#   tool/check_release.sh v1.2.3
set -euo pipefail
cd "$(dirname "$0")/.."
tag="${1:?usage: tool/check_release.sh v<version>}"
status=0
problem() {
  echo "error: $1" >&2
  status=1
}

[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] || problem "$tag is not a tag like v1.2.3 or v1.2.3-beta.1"

# The tag gets the commit, and the checks below read the files.
[ -z "$(git status --porcelain --untracked-files=no)" ] ||
  problem "there are changes that are not committed, and the tag would not have them"

version="$(sed -n 's/^ *static let current = "\(.*\)"$/\1/p' Sources/AdtoSDK/SDKVersion.swift)"
[ "$tag" = "v$version" ] || problem "the tag is $tag, and SDKVersion.swift says $version"

heading="$(awk '/^## / { print substr($0, 4); exit }' CHANGELOG.md)"
[[ "$heading" == "[$version] - "[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] ]] ||
  problem "CHANGELOG.md starts with '$heading', not with '[$version] - ' and the date"

git merge-base --is-ancestor HEAD origin/main || problem "this commit is not on main"

[ "$status" = 0 ] || exit "$status"
awk '/^## / { if (++section == 2) exit; next } section == 1' CHANGELOG.md
