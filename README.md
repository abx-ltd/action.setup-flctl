# Set up flci

A GitHub Action that installs **flci**, flctl for CI jobs, on the runner, and lets git reach
the repositories of a flctl workspace. After it, a job runs the commands a developer runs
with flctl:

- `flci ws …` reads **`.flows/workspace.hcl`** and mounts the workspace's repositories;
- `flci --yes workflow …` reads **`.flows/workflows.hcl`** and runs the project's flow.
  `--yes` answers the questions flci would ask at a terminal.

flci is flctl's `workflow`, `workspace`, `package` and `release`, and nothing else: no
`tui`, `manual`, `upgrade`, `suggest`, `doctor` or `ws` shell. It prints no color unless
`--color` asks for it, and asks no AI model to write a commit message or release notes. It
is built and released with flctl, at flctl's version, and published on the releases of this
public repository, where any job downloads it.

```yaml
jobs:
  flows:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v6
      - uses: riverbase-io/action.setup-flctl@v2
        with:
          token: ${{ secrets.FLCTL_TOKEN }} # reads the workspace's repositories

      # .flows/workspace.hcl: mount the members at the commits of the latest pin.
      - run: flci ws switch ~latest

      # .flows/workflows.hcl: the project's flow. Install first what its methods need
      # (cargo for rust_tarball, npm for npm_package, …).
      - uses: dtolnay/rust-toolchain@stable
      - run: flci --yes --no-devbox workflow validate --all
      - run: flci --yes --no-devbox workflow build --all
```

`~latest` is the pin written last, of `.flows/releases/` and `.flows/pins/`. A workspace with
no pin there mounts its members at the head of their branches instead: `flci ws sync
--no-update-workspace`. A repository with no `.flows/workspace.hcl` skips that step.

## Inputs

| Input | Default | Meaning |
|-------|---------|---------|
| `token` | none | A token that can read the contents of every repository of the workspace, for git. Not needed to install flci, nor for a workspace whose repositories are all public. |
| `version` | `latest` | The flctl version whose flci to install, such as `1.1.1`, or `latest`: the newest release of `repository` tagged `release/flctl/<version>` that is not a pre-release. |
| `release-token` | the job's `GITHUB_TOKEN` | A token that can read the releases of `repository`. |
| `repository` | `riverbase-io/action.setup-flctl` | The GitHub repository whose releases hold the flci tarballs. |
| `ssh-aliases` | `gh_abx` | The SSH host aliases that stand for github.com in the URLs of `.flows/workspace.hcl` (`gh_abx` in `gh_abx:org/repo.git`), separated by spaces or commas. May be empty. |
| `git-auth` | `auto` | `auto`: set git up when `token` is given, else leave it alone. `true` requires `token`. `false` installs flci and leaves git alone. |

## Output

| Output | Meaning |
|--------|---------|
| `version` | The version that was installed. |

## The token

flci comes from this repository's public releases: the job's own `GITHUB_TOKEN` downloads it.
That token reads only the repository the workflow runs in, though, so it cannot fetch the
other repositories of a private workspace. Pass one that can as `token`: a fine-grained
personal access token, or a GitHub App installation token, with **Contents: read** on every
repository `.flows/workspace.hcl` lists. Store it as a secret (`FLCTL_TOKEN` above).

A step that publishes (`flci --yes workflow distribute …` with `gh_release`, `homebrew_oci` or
`gh_npm`) runs `gh`: give that step `GH_TOKEN` itself. The action does not export the token to
later steps.

## What it does on the runner

1. Downloads `flci-<version>-<arch>-<os>.tar.gz` from the release `release/flctl/<version>`
   of `repository`, with `gh`, and puts the `flci` binary in `$RUNNER_TEMP/setup-flctl/bin`,
   which it adds to `PATH`. Runners: Linux and macOS, `x86_64` and `aarch64`. A release with
   no tarball for the runner fails the step and lists what the release holds. The tarball is
   checked against the release's `<tarball>.sha256`: a mismatch fails the step, and so does a
   `.sha256` that is missing or that the action cannot read; nothing is installed.
2. Sets **`STRATIFY_HOME`** to `$RUNNER_TEMP/setup-flctl/stratify` for the steps after
   it, unless the job already set one. flci keeps its repository store there (for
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
     each alias of `ssh-aliases`. flci asks `ssh -G` which host an alias stands for, so
     that a repository gets the namespace `github` that a pin records; nothing connects over
     ssh. An `ssh` in `$RUNNER_TEMP/setup-flctl/bin`, on `PATH`, runs the runner's ssh with
     `-F` on that config, which includes `~/.ssh/config` first (where it names an alias
     already, its `HostName` wins) and the system's last. A `-F` of a later step's own
     comes after it, and wins.
   Git 2.32 or later reads `GIT_CONFIG_GLOBAL`.

`actions/checkout` keeps its own credential for the repository it checked out; the
action does not change it.

## Requirements

- `gh`, `git` (2.32 or later, with `git-auth`), `tar` and `ssh` on the runner. GitHub-hosted
  runners have them.
- A flci release with a tarball for the runner. flctl's release workflow attaches one for
  `x86_64-linux`, `aarch64-linux` and `aarch64-darwin` to a release here, tagged
  `release/flctl/<version>` and titled `flci <version>`, for each flctl release after 1.1.0;
  the Linux ones need glibc 2.39 (Ubuntu 24.04) or newer, so not `ubuntu-22.04`. There is
  none for an Intel macOS runner.

## Versions

`@v2` is the latest `v2.x.y` release of this action, and moves to each one; `@v2.0.0`, or a
commit, stays where it is. The `version` input chooses the flctl release, and is separate
from it. This repository's Latest release is always the action's own: the flci releases
beside it are never marked Latest.

### From v1

`@v1` installs `flctl` itself, from flctl's private releases (`riverbase-io/rust.flctl-command`),
with a token that reads them, and keeps doing so. To move a job to `@v2`:

- write `flci` where the job wrote `flctl` (`flci ws switch ~latest`, `flci --yes workflow
  build app`);
- leave out `require-checksum`: every tarball is checked;
- keep `token` only for the workspace's repositories; `git-auth` is `auto`, so a job with no
  `token` leaves git alone;
- a `version` of 1.1.0 or earlier has no flci: stay on `@v1` for it.

A step that runs what flci has not (`flctl doctor`, `flctl suggest`, a `flctl ws` shell
script on standard input) stays on `@v1`.
