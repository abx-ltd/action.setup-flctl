#!/usr/bin/env bash
# Set up flctl on a GitHub Actions runner. Run by action.yml; see README.md.
#
#   1. Install the flctl binary of a release, for this runner's platform.
#   2. Give flctl a home it can write (STRATIFY_HOME), unless the job set one.
#   3. Let git reach the repositories a flctl workspace lists (.flows/workspace.hcl):
#      name the SSH host aliases its URLs use, send those URLs to https://github.com,
#      and answer for github.com with the token. For this job only: the runner's
#      ~/.gitconfig and ~/.ssh/config are not written.
#
# Inputs arrive as SETUP_FLCTL_* variables (not FLCTL_*, which flctl itself reads).

set -euo pipefail

fail() {
  echo "::error title=$1::$2"
  exit 1
}

version=${SETUP_FLCTL_VERSION:-1}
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
# A line, `1` or `1.0`: the newest release on it, with no label, that is not withdrawn.
if [[ "$version" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
  line=$version
  releases=$(GH_TOKEN=$release_token gh release list --repo "$repository" --limit 1000 \
    --json tagName,isDraft,isPrerelease,name \
    --jq '.[] | [.tagName, (.isDraft | tostring), (.isPrerelease | tostring), .name] | join("\t")') ||
    fail "No releases" "Cannot list the releases of $repository to find the newest $line.x. Check that the token can read them."
  version=$(bash "$(dirname "${BASH_SOURCE[0]}")/newest-on-line.sh" "$line" <<<"$releases")
  [ -n "$version" ] ||
    fail "No release of $line.x" "$repository has no release $line.x that counts: a pre-release (a version with a label, such as 2.0.0-rc.1), a draft and a release withdrawn by \`flctl release rollback\` do not. Use an exact version, or latest."
  echo "version $line: flctl $version, the newest release $line.x."
fi
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] ||
  fail "Not a version" "\`$version\` is not a flctl version. Use one such as 1.0.2, a line such as 1 or 1.0, or latest."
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

# `Host <alias>` in the job's SSH config, so that `ssh -G <alias>` says github.com: flctl asks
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
[ -n "$real_ssh" ] || fail "ssh is not installed" "flctl asks ssh which host an SSH alias stands for. Install the OpenSSH client on this runner."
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
