#!/usr/bin/env bash
# Print the newest flctl release on a line: `1` is every 1.x.y, `1.0` every 1.0.y. Run by
# setup.sh; tested by test/newest-on-line.sh.
#
#   newest-on-line.sh <line> < releases
#
# Reads the releases of the flctl repository on stdin, one a line, fields separated by a
# tab: <tag> <isDraft> <isPrerelease> <title> (what setup.sh asks `gh release list` for).
# A release counts when its tag is release/flctl/<version> or, before 1.0.0-rc.7,
# releases/gh/<version>; its version has no label (1.0.2, not 1.0.0-rc.7); it is neither a
# draft nor a pre-release; and its title does not end in `(withdrawn)`, which
# `flctl release rollback` adds to a release it withdraws. Prints nothing when none counts.

set -euo pipefail

line=${1:-}
[[ "$line" =~ ^[0-9]+(\.[0-9]+)?$ ]] || {
  echo "newest-on-line.sh: \`$line\` is not a line such as 1 or 1.0" >&2
  exit 2
}

while IFS=$'\t' read -r tag draft prerelease title; do
  [ "$draft" = false ] && [ "$prerelease" = false ] || continue
  [[ "$title" =~ \(withdrawn\)[[:space:]]*$ ]] && continue
  case "$tag" in
    release/flctl/*) version=${tag#release/flctl/} ;;
    releases/gh/*) version=${tag#releases/gh/} ;;
    *) continue ;;
  esac
  version=${version#v}
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
  [[ "$version" == "$line".* ]] || continue
  echo "$version"
done | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1
