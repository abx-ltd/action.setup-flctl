#!/usr/bin/env bash
# Set up flctl on a GitHub Actions runner. Run by action.yml; see README.md.
#
#   1. Install the flctl binary of a release, for this runner's platform.
#   2. Give flctl a home it can write (STRATIFY_HOME), unless the job set one.
#   3. Let git reach the repositories a flctl workspace lists (.flows/workspace.hcl):
#      name the SSH host aliases its URLs use, send those URLs to https://github.com,
#      and answer for github.com with the token.
#
# Inputs arrive as SETUP_FLCTL_* variables (not FLCTL_*, which flctl itself reads).

set -euo pipefail

fail() {
  echo "::error title=$1::$2"
  exit 1
}

version=${SETUP_FLCTL_VERSION:-latest}
repository=${SETUP_FLCTL_REPOSITORY:-}
token=${SETUP_FLCTL_TOKEN:-}
release_token=${SETUP_FLCTL_RELEASE_TOKEN:-}
aliases=${SETUP_FLCTL_SSH_ALIASES:-}
git_auth=${SETUP_FLCTL_GIT_AUTH:-true}
require_checksum=${SETUP_FLCTL_REQUIRE_CHECKSUM:-auto}
tools="flctl"

[ -n "$release_token" ] || release_token=$token
case "$require_checksum" in
  auto | true | false) ;;
  *) fail "Not auto, true or false" "require-checksum is \`$require_checksum\`: write auto, true or false." ;;
esac
[ -n "$repository" ] || fail "repository is empty" "Set the repository input to the GitHub repository whose releases hold the flctl tarballs."
[ -n "$release_token" ] || fail "token is not set" "Pass a token that can read the releases of $repository (the token input, or release-token)."
: "${RUNNER_TEMP:?RUNNER_TEMP is not set: this script runs on a GitHub Actions runner}"
: "${GITHUB_PATH:?GITHUB_PATH is not set: this script runs on a GitHub Actions runner}"
: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is not set: this script runs on a GitHub Actions runner}"
: "${GITHUB_ENV:?GITHUB_ENV is not set: this script runs on a GitHub Actions runner}"
command -v gh >/dev/null || fail "gh is not installed" "The action downloads the release with the GitHub CLI, which GitHub-hosted runners have. Install gh on this runner."

home="$RUNNER_TEMP/setup-flctl"
mkdir -p "$home/bin" "$home/download"

# --- the platform --------------------------------------------------------------------

# flctl names a release tarball <tool>-<version>-<arch>-<os>.tar.gz.
case "$(uname -s)" in
  Linux) os=linux ;;
  Darwin) os=darwin ;;
  *) fail "Unsupported runner" "flctl runs on Linux and macOS; this runner is $(uname -s)." ;;
esac
case "$(uname -m)" in
  x86_64 | amd64) arch=x86_64 ;;
  aarch64 | arm64) arch=aarch64 ;;
  *) fail "Unsupported runner" "flctl is built for x86_64 and aarch64; this runner is $(uname -m)." ;;
esac
triple="$arch-$os"

# --- the version -----------------------------------------------------------------------

if [ "$version" = latest ]; then
  tag=$(GH_TOKEN=$release_token gh release view --repo "$repository" --json tagName --jq .tagName) ||
    fail "No latest release" "Cannot read the latest release of $repository. Check that the token can read it."
  version=$tag
fi
version=${version#release/flctl/}
version=${version#releases/gh/}
version=${version#v}
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] ||
  fail "Not a version" "\`$version\` is not a flctl version. Use one such as 0.16.0, or latest."
# flctl tags a release release/flctl/<version> from 1.0.0-rc.7 on; the releases before it
# keep their tag releases/gh/<version>.
tag="release/flctl/$version"
if ! GH_TOKEN=$release_token gh release view "$tag" --repo "$repository" --json tagName >/dev/null 2>&1; then
  tag="releases/gh/$version"
fi
# auto: flctl publishes a `.sha256` beside each tarball from 1.0 on (its release fails without
# one), so from 1.0.0 (an rc of 1.0 too) a missing one is refused; before 1.0 none has one.
if [ "$require_checksum" = auto ]; then
  if [ "${version%%.*}" -ge 1 ]; then require_checksum=true; else require_checksum=false; fi
fi

# --- the binary --------------------------------------------------------------------------

for tool in $tools; do
  asset="$tool-$version-$triple.tar.gz"
  if ! GH_TOKEN=$release_token gh release download "$tag" --repo "$repository" \
    --pattern "$asset" --dir "$home/download" --clobber; then
    attached=$(GH_TOKEN=$release_token gh release view "$tag" --repo "$repository" \
      --json assets --jq '[.assets[].name] | join(", ")' 2>/dev/null) ||
      fail "No release $version" "Cannot read the release $tag of $repository. Check the version, and that the token can read the repository."
    fail "No $triple build of $version" "The release $tag of $repository has no $asset. It holds: ${attached:-nothing}."
  fi
  # The checksum the release publishes beside it (`<asset>.sha256`, from flctl 1.0): a
  # tarball is installed only when it matches. A release with no checksum is refused when
  # require-checksum is true (auto: from 1.0.0 on), and installed with a warning otherwise.
  sum="$asset.sha256"
  if GH_TOKEN=$release_token gh release download "$tag" --repo "$repository" \
    --pattern "$sum" --dir "$home/download" --clobber 2>/dev/null; then
    expected=$(awk '{print tolower($1); exit}' "$home/download/$sum" 2>/dev/null) || expected=""
    [[ "$expected" =~ ^[0-9a-f]{64}$ ]] ||
      fail "Unreadable checksum" "The release $tag has $sum, but it does not start with a sha256 (64 hex digits), so $asset cannot be verified. Nothing was installed."
    if command -v sha256sum >/dev/null; then
      actual=$(sha256sum "$home/download/$asset" | awk '{print $1}')
    else
      actual=$(shasum -a 256 "$home/download/$asset" | awk '{print $1}')
    fi
    [ "$expected" = "$actual" ] ||
      fail "Checksum mismatch" "$asset has sha256 $actual; the release's $sum says $expected. Nothing was installed."
  else
    attached=$(GH_TOKEN=$release_token gh release view "$tag" --repo "$repository" \
      --json assets --jq '.assets[].name' 2>/dev/null) ||
      fail "Unreadable checksum" "Cannot download $sum from the release $tag of $repository, nor list its assets, so $asset cannot be verified. Nothing was installed."
    if grep -qxF -- "$sum" <<<"$attached"; then
      fail "Unreadable checksum" "The release $tag has $sum, but it could not be downloaded, so $asset cannot be verified. Nothing was installed."
    elif [ "$require_checksum" = true ]; then
      fail "No checksum" "The release $tag of $repository has no $sum, so $asset cannot be verified. Nothing was installed. flctl publishes a checksum beside each tarball from 1.0 on; for a release before 1.0, require-checksum auto or false installs it unverified."
    fi
    echo "::warning title=No checksum::The release $tag has no $sum (flctl before 1.0 publishes none): $asset is installed unverified."
  fi
  # Only the binary, whatever else the tarball holds.
  tar -xzf "$home/download/$asset" -C "$home/bin" "$tool" ||
    fail "Unexpected tarball" "$asset does not hold $tool at its top."
  chmod +x "$home/bin/$tool"
done
rm -rf "$home/download"

echo "$home/bin" >>"$GITHUB_PATH"
echo "version=$version" >>"$GITHUB_OUTPUT"
for tool in $tools; do
  "$home/bin/$tool" --version
done

# --- flctl's home ------------------------------------------------------------------------

# flctl keeps its repository store (`worktree` members, thin checkouts) and its package
# checkouts under $STRATIFY_HOME, by default /private/stratify, which a runner's user
# cannot create. A home the job chose is kept.
if [ -z "${STRATIFY_HOME:-}" ]; then
  mkdir -p "$home/stratify"
  echo "STRATIFY_HOME=$home/stratify" >>"$GITHUB_ENV"
  echo "STRATIFY_HOME is $home/stratify for the steps after this one."
fi

# --- git, for `flctl ws` -----------------------------------------------------------------

if [ "$git_auth" != true ]; then
  echo "git-auth is $git_auth: git is left as it is."
  exit 0
fi
[ -n "$token" ] || fail "token is not set" "Pass a token that can read the repositories of the workspace, or set git-auth to false."

# A URL of the manifest is sent to https://github.com, where the token answers.
rewrite() {
  local key="url.https://github.com/.insteadOf"
  git config --global --get-all "$key" | grep -qxF -- "$1" || git config --global --add "$key" "$1"
}

# `Host <alias>` in ~/.ssh/config, so that `ssh -G <alias>` says github.com: flctl asks it
# which host an alias stands for, to give the repository the namespace `github` that pins
# record. Nothing connects over ssh.
name_alias() {
  local config="$HOME/.ssh/config"
  mkdir -p "$HOME/.ssh"
  chmod 700 "$HOME/.ssh"
  if [ -f "$config" ] && awk -v alias="$1" '
      tolower($1) == "host" { for (i = 2; i <= NF; i++) if ($i == alias) found = 1 }
      END { exit !found }' "$config"; then
    return
  fi
  printf '\nHost %s\n    HostName github.com\n    User git\n' "$1" >>"$config"
  chmod 600 "$config"
}

for alias in ${aliases//,/ }; do
  [[ "$alias" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] ||
    fail "Not a host alias" "\`$alias\` in ssh-aliases is not an SSH host alias."
  name_alias "$alias"
  rewrite "$alias:"
  rewrite "git@$alias:"
  rewrite "ssh://$alias/"
  rewrite "ssh://git@$alias/"
done
rewrite "git@github.com:"
rewrite "ssh://git@github.com/"

# The token, in a file only this user reads. The empty value first drops any helper the
# runner already has for github.com, so that this one answers.
credentials="$home/git-credentials"
(
  umask 077
  printf 'https://x-access-token:%s@github.com\n' "$token" >"$credentials"
)
git config --global --replace-all credential.https://github.com.helper ""
git config --global --add credential.https://github.com.helper "store --file='$credentials'"

echo "git reaches github.com with the token; host aliases: ${aliases:-none}."
