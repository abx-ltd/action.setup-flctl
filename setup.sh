#!/usr/bin/env bash
# Set up flci, flctl for CI jobs, on a GitHub Actions runner. Run by action.yml; see
# README.md.
#
#   1. Install the flci binary of a release, for this runner's platform, from the public
#      releases of `repository` (this action's own repository by default).
#   2. Give flci a home it can write (STRATIFY_HOME), unless the job set one.
#   3. With a token (git-auth): let git reach the repositories a flctl workspace lists
#      (.flows/workspace.hcl): name the SSH host aliases its URLs use, send those URLs to
#      https://github.com, and answer for github.com with the token. For this job only: the
#      runner's ~/.gitconfig and ~/.ssh/config are not written.
#
# Inputs arrive as SETUP_FLCTL_* variables (not FLCTL_*, which flci itself reads).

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
git_auth=${SETUP_FLCTL_GIT_AUTH:-auto}
tools="flci"

case "$git_auth" in
  auto) if [ -n "$token" ]; then git_auth=true; else git_auth=false; fi ;;
  true | false) ;;
  *) fail "Not auto, true or false" "git-auth is \`$git_auth\`: write auto, true or false." ;;
esac
[ -n "$repository" ] || fail "repository is empty" "Set the repository input to the GitHub repository whose releases hold the flci tarballs."
[ -n "$release_token" ] || release_token=$token
# gh asks for a token even for a public repository: the job's GITHUB_TOKEN (action.yml's
# default) reads one.
[ -n "$release_token" ] || fail "release-token is empty" "Pass a token that can read the releases of $repository: the job's GITHUB_TOKEN reads a public one."
: "${RUNNER_TEMP:?RUNNER_TEMP is not set: this script runs on a GitHub Actions runner}"
: "${GITHUB_PATH:?GITHUB_PATH is not set: this script runs on a GitHub Actions runner}"
: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is not set: this script runs on a GitHub Actions runner}"
: "${GITHUB_ENV:?GITHUB_ENV is not set: this script runs on a GitHub Actions runner}"
command -v gh >/dev/null || fail "gh is not installed" "The action downloads the release with the GitHub CLI, which GitHub-hosted runners have. Install gh on this runner."

home="$RUNNER_TEMP/setup-flctl"
mkdir -p "$home/bin" "$home/download"

# --- the platform --------------------------------------------------------------------

# A flctl release names a tarball <tool>-<version>-<arch>-<os>.tar.gz.
case "$(uname -s)" in
  Linux) os=linux ;;
  Darwin) os=darwin ;;
  *) fail "Unsupported runner" "flci runs on Linux and macOS; this runner is $(uname -s)." ;;
esac
case "$(uname -m)" in
  x86_64 | amd64) arch=x86_64 ;;
  aarch64 | arm64) arch=aarch64 ;;
  *) fail "Unsupported runner" "flci is built for x86_64 and aarch64; this runner is $(uname -m)." ;;
esac
triple="$arch-$os"

# --- the version -----------------------------------------------------------------------

# The repository's Latest release is the action's own (v2.x.y): `latest` is the newest flci
# release beside it, tagged release/flctl/<version>, that is not a draft or a pre-release.
if [ "$version" = latest ]; then
  released=$(GH_TOKEN=$release_token gh api --paginate "repos/$repository/releases?per_page=100" \
    --jq '.[] | select(.draft | not) | select(.prerelease | not) | .tag_name | select(startswith("release/flctl/")) | ltrimstr("release/flctl/")') ||
    fail "No latest release" "Cannot list the releases of $repository. Check that release-token can read it."
  version=$( (grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' <<<"$released" || true) | sort -V | tail -n 1)
  [ -n "$version" ] || fail "No flci release" "$repository has no release tagged release/flctl/<version> yet."
fi
version=${version#release/flctl/}
version=${version#v}
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] ||
  fail "Not a version" "\`$version\` is not a flctl version. Use one such as 1.1.1, or latest."
tag="release/flctl/$version"

# --- the binary --------------------------------------------------------------------------

for tool in $tools; do
  asset="$tool-$version-$triple.tar.gz"
  if ! GH_TOKEN=$release_token gh release download "$tag" --repo "$repository" \
    --pattern "$asset" --dir "$home/download" --clobber; then
    attached=$(GH_TOKEN=$release_token gh release view "$tag" --repo "$repository" \
      --json assets --jq '[.assets[].name] | join(", ")' 2>/dev/null) ||
      fail "No release $version" "$repository has no release $tag. flci is published with the flctl releases after 1.1.0: for an older version, or for flctl itself, use riverbase-io/action.setup-flctl@v1."
    fail "No $triple build of $version" "The release $tag of $repository has no $asset. It holds: ${attached:-nothing}."
  fi
  # The checksum the release publishes beside it (`<asset>.sha256`): a tarball is installed
  # only when it matches, and a release with no checksum is refused.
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
    fi
    fail "No checksum" "The release $tag of $repository has no $sum, so $asset cannot be verified. Nothing was installed."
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

# --- flci's home -------------------------------------------------------------------------

# flci keeps its repository store (`worktree` members, thin checkouts) and its package
# checkouts under $STRATIFY_HOME, by default /private/stratify, which a runner's user
# cannot create. A home the job chose is kept.
if [ -z "${STRATIFY_HOME:-}" ]; then
  mkdir -p "$home/stratify"
  echo "STRATIFY_HOME=$home/stratify" >>"$GITHUB_ENV"
  echo "STRATIFY_HOME is $home/stratify for the steps after this one."
fi

# --- git, for `flci ws` ------------------------------------------------------------------

if [ "$git_auth" != true ]; then
  if [ -z "$token" ]; then
    echo "No token: git is left as it is, and reaches public repositories only."
  else
    echo "git-auth is false: git is left as it is."
  fi
  exit 0
fi
[ -n "$token" ] || fail "token is not set" "git-auth is true: pass a token that can read the repositories of the workspace, or set git-auth to auto or false."

# Nothing here outlives the job. A self-hosted runner keeps its home between jobs, and every
# job of every repository on it would otherwise inherit what this step wrote there. So the
# runner's ~/.gitconfig and ~/.ssh/config are read, never written:
#
#   - git reads a global config of the job's own, $home/gitconfig (GIT_CONFIG_GLOBAL, for the
#     steps after this one), which includes the user's (or the one the job set) and adds the
#     rewrites and the credential helper below;
#   - `ssh` on PATH, in $home/bin, runs the real ssh with an SSH config of the job's own,
#     $home/ssh_config, which includes the user's and the system's and names the aliases.
#
# Both are in RUNNER_TEMP, which the runner empties after the job.

gitconfig="$home/gitconfig"
if [ "${GIT_CONFIG_GLOBAL:-}" != "$gitconfig" ]; then
  (umask 077 && : >"$gitconfig")
  if [ -n "${GIT_CONFIG_GLOBAL:-}" ]; then
    git config --file "$gitconfig" --add include.path "$GIT_CONFIG_GLOBAL"
  else
    # The two files git reads as the global config, in its order. A missing one is skipped.
    git config --file "$gitconfig" --add include.path "${XDG_CONFIG_HOME:-$HOME/.config}/git/config"
    git config --file "$gitconfig" --add include.path "$HOME/.gitconfig"
  fi
  echo "GIT_CONFIG_GLOBAL=$gitconfig" >>"$GITHUB_ENV"
fi
# Run again in the same job, the action adds to the file it wrote: it includes the user's
# config once.

# A URL of the manifest is sent to https://github.com, where the token answers.
rewrite() {
  local key="url.https://github.com/.insteadOf"
  git config --file "$gitconfig" --get-all "$key" | grep -qxF -- "$1" ||
    git config --file "$gitconfig" --add "$key" "$1"
}

# `Host <alias>` in the job's SSH config, so that `ssh -G <alias>` says github.com: flci asks
# it which host an alias stands for, to give the repository the namespace `github` that pins
# record. Nothing connects over ssh. The user's config comes first: where it names the alias
# already, ssh takes its HostName, as it did when the action wrote ~/.ssh/config.
ssh_config="$home/ssh_config"
real_ssh=""
IFS=: read -ra path_dirs <<<"$PATH"
for dir in "${path_dirs[@]}"; do
  if [ -n "$dir" ] && [ "$dir" != "$home/bin" ] && [ -f "$dir/ssh" ] && [ -x "$dir/ssh" ]; then
    real_ssh="$dir/ssh"
    break
  fi
done
[ -n "$real_ssh" ] || fail "ssh is not installed" "flci asks ssh which host an SSH alias stands for. Install the OpenSSH client on this runner."
if [ ! -f "$ssh_config" ]; then
  (umask 077 && printf 'Include %s/.ssh/config\n' "$HOME" >"$ssh_config")
fi
# Last, so the system's config applies after the user's and the aliases, as without -F.
# `Match all`: an Include after a Host block would apply to that host alone.
finish_ssh_config() {
  printf 'Match all\nInclude /etc/ssh/ssh_config\n' >>"$ssh_config"
}
name_alias() {
  if awk -v alias="$1" '
      tolower($1) == "host" { for (i = 2; i <= NF; i++) if ($i == alias) found = 1 }
      END { exit !found }' "$ssh_config"; then
    return
  fi
  printf 'Host %s\n    HostName github.com\n    User git\n' "$1" >>"$ssh_config"
}
# Drop a `Match all` / Include left by an earlier run in the job, to add aliases before it.
if grep -qx 'Match all' "$ssh_config"; then
  sed -n '/^Match all$/q;p' "$ssh_config" >"$ssh_config.new"
  mv "$ssh_config.new" "$ssh_config"
fi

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
finish_ssh_config
chmod 600 "$ssh_config"
# The real ssh, with the job's config. A -F of the command line comes after it, and wins.
(
  umask 077
  printf '#!/usr/bin/env bash\n# setup-flctl: ssh with this job'"'"'s SSH config (see setup.sh).\nexec %q -F %q "$@"\n' \
    "$real_ssh" "$ssh_config" >"$home/bin/ssh"
)
chmod 700 "$home/bin/ssh"

# The token, in a file only this user reads. The empty value first drops any helper the
# runner already has for github.com (in the configs read before this one), so that this one
# answers.
credentials="$home/git-credentials"
(
  umask 077
  printf 'https://x-access-token:%s@github.com\n' "$token" >"$credentials"
)
git config --file "$gitconfig" --unset-all credential.https://github.com.helper || true
git config --file "$gitconfig" --add credential.https://github.com.helper ""
git config --file "$gitconfig" --add credential.https://github.com.helper "store --file='$credentials'"

echo "git reaches github.com with the token, for this job only; host aliases: ${aliases:-none}."
