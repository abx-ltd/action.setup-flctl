# Set up flctl

A GitHub Action that installs **flctl** on the runner and lets git reach the repositories
of a flctl workspace. After it, a job runs the same commands a developer runs:

- `flctl ws …` reads **`.flows/workspace.hcl`** and mounts the workspace's repositories;
- `flctl --yes workflow …` reads **`.flows/workflows.hcl`** and runs the project's flow.
  `--yes` answers the questions flctl would ask at a terminal.

```yaml
jobs:
  flows:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v6
      - uses: abx-ltd/action.setup-flctl@v1
        with:
          token: ${{ secrets.FLCTL_TOKEN }}

      # .flows/workspace.hcl: mount the members at the commits of the latest pin.
      - run: flctl ws switch ~latest

      # .flows/workflows.hcl: the project's flow. Install first what its methods need
      # (cargo for rust_tarball, npm for npm_package, …).
      - uses: dtolnay/rust-toolchain@stable
      - run: flctl --yes workflow validate --all
      - run: flctl --yes workflow build --all
```

`~latest` is the pin written last, of `.flows/releases/` and `.flows/pins/`. It is the name
since flctl 1.0.0 (and its release candidates after `rc.5`); **an older flctl calls it
`@latest`**, and each refuses the other's name. A job that installs one with `version:`
writes the name that version takes:

```yaml
      - uses: abx-ltd/action.setup-flctl@v1
        with:
          token: ${{ secrets.FLCTL_TOKEN }}
          version: 0.20.0
      - run: flctl ws switch @latest
```

A workspace with no pin in `.flows/releases/` or `.flows/pins/` mounts its members at the head of their branches
instead: `flctl ws sync --no-update-workspace`. A repository with no
`.flows/workspace.hcl` skips that step.

## Inputs

| Input | Default | Meaning |
|-------|---------|---------|
| `token` | required | A token that can read the contents of every repository of the workspace, and the releases of `repository` unless `release-token` is given. |
| `version` | `1` | The flctl version to install: an exact one, such as `1.0.2`; a line, `1` or `1.0`, for the newest release on it; or `latest` for the latest release, whatever its major. See [The flctl version](#the-flctl-version). |
| `release-token` | the `token` input | A token that can read the releases of `repository`. |
| `repository` | `abx-ltd/rust.flctl-command` | The GitHub repository whose releases hold the tarballs. |
| `ssh-aliases` | `gh_abx` | The SSH host aliases that stand for github.com in the URLs of `.flows/workspace.hcl` (`gh_abx` in `gh_abx:org/repo.git`), separated by spaces or commas. May be empty. |
| `git-auth` | `true` | `false` installs flctl and leaves git alone. |
| `require-checksum` | `auto` | `auto` requires the release's `<tarball>.sha256` from flctl 1.0.0 on, and installs a release before 1.0 (which has none) with a warning. `true` requires it for any version, `false` never. A tarball that does not match its `.sha256` is never installed. |

## Output

| Output | Meaning |
|--------|---------|
| `version` | The version that was installed. |

## The token

The job's own `GITHUB_TOKEN` reads only the repository the workflow runs in, so it
cannot fetch the other repositories of a workspace, nor download flctl from a private
repository. Pass one that can: a fine-grained personal access token, or a GitHub App
installation token, with **Contents: read** on

- `repository` (for the release tarballs), and
- every repository `.flows/workspace.hcl` lists.

Store it as a secret (`FLCTL_TOKEN` above). When two tokens are simpler, `release-token`
reads the releases and `token` reads the workspace.

## The flctl version

`version` takes

- **a line**, `1` or `1.0`: the newest release on it, `1.x.y` or `1.0.y`. A pre-release
  (a version with a label, such as `2.0.0-rc.1`), a draft and a release that
  `flctl release rollback` withdrew (its title ends in `(withdrawn)`) do not count. The
  default is `1`.
- **an exact version**, such as `1.0.2` or `2.0.0-rc.1`, a pre-release too. `release/flctl/1.0.2`
  and `v1.0.2` name it as well.
- **`latest`**: the release GitHub marks latest, whatever its major. When flctl 2.0.0 is
  published, `latest` is flctl 2: a job that wants it on purpose writes it.

flctl 2 changes what some commands and files mean (flctl's migrations 111 to 115), so
`@v1` of this action installs flctl 1.x unless a job asks for another: a job with no
`version` stays on 1.x when flctl 2 comes out, and gets each 1.x fix. A job moves to flctl 2
by writing `version: 2` (or `latest`) once flctl 2.0.0 is out.

The action's output `version` is the exact version it installed.

A step that publishes (`flctl --yes workflow distribute …` with `gh_release`,
`homebrew_oci` or `gh_npm`) runs `gh`: give that step `GH_TOKEN` itself. The action does
not export the token to later steps.

## What it does on the runner

1. Downloads `flctl-<version>-<arch>-<os>.tar.gz` from the release
   `release/flctl/<version>` of `repository` (`releases/gh/<version>` for a release before
   1.0.0-rc.7), with `gh`, and puts the `flctl` binary in
   `$RUNNER_TEMP/setup-flctl/bin`, which it adds to `PATH`. Runners: Linux and macOS,
   `x86_64` and `aarch64`. A release with no tarball for the runner fails the step and
   lists what the release holds. The tarball is checked against the release's
   `<tarball>.sha256` (published from flctl 1.0). A mismatch fails the step, and so does a
   `.sha256` the action cannot read; nothing is installed. A release of 1.0.0 or later with
   no `.sha256` fails too. flctl 0.20.0 and earlier have no checksums: they install with a
   warning that the tarball is not verified (`require-checksum: true` refuses them).
2. Sets **`STRATIFY_HOME`** to `$RUNNER_TEMP/setup-flctl/stratify` for the steps after
   it, unless the job already set one. flctl keeps its repository store there (for
   `worktree` members and thin checkouts) and its package checkouts; its default,
   `/private/stratify`, is not a folder a runner's user can create.
3. With `git-auth`, for the rest of the job only. Everything is in
   `$RUNNER_TEMP/setup-flctl`, which the runner empties after the job; the runner's
   `~/.gitconfig` and `~/.ssh/config` are read, never written, so a self-hosted runner's
   later jobs, of any repository, find git and ssh as they were.
   - **A global git config of the job's own**: `GIT_CONFIG_GLOBAL` points the later steps
     at `$RUNNER_TEMP/setup-flctl/gitconfig`, which includes the runner's (`~/.gitconfig`
     and `~/.config/git/config`, or the file `GIT_CONFIG_GLOBAL` named before) and adds:
     - **`url."https://github.com/".insteadOf`** for `<alias>:`, `git@<alias>:`,
       `ssh://<alias>/`, `ssh://git@<alias>/`, `git@github.com:` and
       `ssh://git@github.com/`: the URLs of the manifest are fetched over https;
     - **`credential.https://github.com.helper`**, which answers for github.com with
       `token`, from a file only the runner's user reads. An empty helper before it drops,
       for this job, the helpers the runner's config has for github.com.
     A step that runs `git config --global` writes to that file too, for the job alone.
   - **An SSH config of the job's own**, with `Host <alias>` / `HostName github.com` for
     each alias of `ssh-aliases`. flctl asks `ssh -G` which host an alias stands for, so
     that a repository gets the namespace `github` that a pin records; nothing connects over
     ssh. An `ssh` in `$RUNNER_TEMP/setup-flctl/bin`, on `PATH`, runs the runner's ssh with
     `-F` on that config, which includes `~/.ssh/config` first (where it names an alias
     already, its `HostName` wins) and the system's last. A `-F` of a later step's own
     comes after it, and wins.
   Git 2.32 or later reads `GIT_CONFIG_GLOBAL`.

`actions/checkout` keeps its own credential for the repository it checked out; the
action does not change it.

Before this release the action wrote the rewrites and the helper into the runner's global
git config, and the aliases into `~/.ssh/config`, where a self-hosted runner kept them for
every later job: HTTPS git lost the runner's own credential for github.com (the helper
pointed at a file gone with the job), and SSH URLs of github.com went to https. Remove them
from such a runner by hand: the `url.https://github.com/.insteadOf` and
`credential.https://github.com.helper` entries of `~/.gitconfig`, and the `Host` blocks the
action appended to `~/.ssh/config`.

## Requirements

- A workflow in a repository of the `abx-ltd` organization. This repository is private,
  and its **Settings → Actions → General → Access** lets the organization's repositories
  use it; a repository outside the organization cannot.
- `gh`, `git` (2.32 or later, with `git-auth`), `tar` and `ssh` on the runner. GitHub-hosted
  runners have them.
- A flctl release with a tarball for the runner. flctl's release workflow (`release.yml`)
  attaches one for `x86_64-linux`, `aarch64-linux` and `aarch64-darwin` to each release; the
  Linux ones need glibc 2.39 (Ubuntu 24.04) or newer, so not `ubuntu-22.04`. There is none
  for an Intel macOS runner, and flctl 0.15.1 and earlier have macOS tarballs only.
- For flctl 1.0.0 and later, a release with its `.sha256` files (flctl's release workflow
  publishes them). Releases before 1.0 have none and install unverified, with a warning.
- `flctl ws switch <PIN>` and `flctl --yes`, both in the example, are in the flctl
  releases after 0.15.1; `~latest` is in flctl 1.0.0 and later (`@latest` before).

## Versions

`@v1` is the latest `v1.x.y` release of this action, and moves to each one; `@v1.0.0`, or
a commit, stays where it is. A change that breaks a workflow comes as `v2`. The `version`
input chooses the flctl release, and is separate from it, but its default is not: `@v1`
installs flctl 1.x when a job gives no `version`, and a `v2` of this action, made with
flctl 2, will install flctl 2.x by default. Up to v1.3.0 the default was `latest`.
