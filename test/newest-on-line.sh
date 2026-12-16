#!/usr/bin/env bash
# Tests newest-on-line.sh, which picks the release for `version: 1` or `version: 1.0`,
# against a made-up release list. Needs nothing but bash: run it as `bash test/newest-on-line.sh`.

set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
failed=0

# The releases, as setup.sh asks `gh release list` for them: tag, isDraft, isPrerelease,
# title, separated by tabs. Not in version order, as gh lists them by date.
releases=$(
  t=$'\t'
  cat <<LIST
release/flctl/2.0.0-rc.1${t}false${t}true${t}2.0.0-rc.1
release/flctl/1.0.2${t}false${t}false${t}1.0.2
release/flctl/1.0.10${t}false${t}false${t}1.0.10
release/flctl/1.0.11${t}false${t}false${t}flctl 1.0.11 (withdrawn)
release/flctl/1.1.0${t}false${t}false${t}1.1.0 (withdrawn) 
release/flctl/1.2.0${t}true${t}false${t}1.2.0
release/flctl/1.0.0-rc.7${t}false${t}true${t}1.0.0-rc.7
releases/gh/1.0.0-rc.6${t}false${t}true${t}1.0.0-rc.6
release/flctl/1.0.12-hotfix${t}false${t}false${t}1.0.12-hotfix
releases/gh/0.20.0${t}false${t}false${t}0.20.0
releases/gh/0.9.0${t}false${t}false${t}
releases/gh/0.18.2${t}false${t}false${t}0.18.2
releases/gh/0.4.11${t}false${t}false${t}v0.4.11
releases/gh/v0.3.1${t}false${t}false${t}v0.3.1
release/other/1.9.0${t}false${t}false${t}other 1.9.0
release/flctl/10.0.0${t}false${t}false${t}10.0.0
release/flctl/3.0.0${t}false${t}false${t}3.0.0 (withdrawn)
LIST
)

expect() {
  local line=$1 want=$2 got
  got=$(bash "$here/newest-on-line.sh" "$line" <<<"$releases")
  if [ "$got" = "$want" ]; then
    echo "ok: $line -> ${got:-nothing}"
  else
    echo "FAILED: $line -> ${got:-nothing}, want ${want:-nothing}"
    failed=1
  fi
}

# 1.0.10 is newer than 1.0.2 (not a string sort); 1.0.11 and 1.1.0 are withdrawn (one with a
# space after it), 1.2.0 is a draft, 1.0.12-hotfix has a label, 1.9.0 is another tool's.
expect 1 1.0.10
expect 1.0 1.0.10
expect 1.1 ""
expect 1.2 ""
# A pre-release alone is no release of its line.
expect 2 ""
expect 2.0 ""
# 1 is not 10.
expect 10 10.0.0
expect 3 ""
# The tags before 1.0.0-rc.7, with an empty title, or a `v` in the tag.
expect 0 0.20.0
expect 0.18 0.18.2
expect 0.9 0.9.0
expect 0.3 0.3.1
expect 0.4 0.4.11

for bad in "" 1.0.2 v1 1. x; do
  if bash "$here/newest-on-line.sh" "$bad" <<<"$releases" >/dev/null 2>&1; then
    echo "FAILED: \`$bad\` was taken for a line"
    failed=1
  else
    echo "ok: \`$bad\` is not a line"
  fi
done

exit "$failed"
