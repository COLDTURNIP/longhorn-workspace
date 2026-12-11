---
name: longhorn-build-system
description: >
  Use when selecting, adding, or debugging Longhorn build/test/validate/package
  workflows; checking Buildx or legacy Dapper behavior; or changing shared
  libraries, APIs, dependencies, or lower-layer components that require
  downstream module and version coordination.
metadata:
  applies-to: longhorn-manager, longhorn-engine, longhorn-instance-manager, longhorn-share-manager, backing-image-manager, longhorn-spdk-engine, cli, shared helper repos
  excludes: csi-* repos unless their own Makefile says otherwise
  version: "2.2"
---

# Longhorn Build System

## What I Do

- Explain the current Longhorn Make + Docker Buildx build model.
- Map common Make targets to Dockerfile stages and scripts.
- Keep legacy Dapper guidance scoped to repos that still declare `.dapper` and `Dockerfile.dapper`.
- Provide agent-safe verification rules for build, test, validate, CI, and package work.

## Core Rule

Use the repo Makefile as the authoritative build/test interface.

For current native Longhorn repos, Make usually runs Docker Buildx against
multi-stage Dockerfiles. Do not treat host `go build` or `go test` as final
verification. Quick host-side Go commands can be useful for iteration, but the
result that matters is the repo Make target.

## Dependency Impact

Changes to a shared library, public API, dependency version, or lower-layer
component require impact analysis as well as the repo-local Make workflow.

Use this layer map to find likely dependents; it is a search order, not proof of
a direct dependency:

1. `types`, `go-common-libs` -> helpers, engines, managers
2. `backupstore`, `go-iscsi-helper`, `go-spdk-helper`, `sparse-tools` -> engines
3. `longhorn-engine`, `longhorn-spdk-engine` -> `longhorn-instance-manager`
4. `longhorn-instance-manager` -> `longhorn-manager` -> `longhorn-share-manager`

The arrows include integration and release impact. The current downstream
`go.mod` files determine module dependencies.

### Dependency-change workflow

1. Identify the changed module, exported API, or external component and start
   with the likely dependents above.
2. MUST inspect candidate downstream `go.mod` files. Classify confirmed
   consumers separately from likely integration dependents.
3. MUST coordinate a consumable upstream version and each confirmed
   downstream `go.mod` version update. Update `go.sum` and vendored content
   according to that repo's established module workflow.
4. To build against a sibling change that has no published version yet, follow
   "Unpublished Sibling Dependencies" below. MUST remove such `replace`
   directives before finalizing the change, then run `go mod tidy` and verify
   the resulting `go.mod` and `go.sum`. Preserve intentional module-to-module
   replacements.
5. For CSI sidecar or other centrally tracked external version changes, MUST
   update `repo/dep-versions/versions.json`; inspect the file for the current
   key and schema rather than caching version values here.
6. MUST report confirmed consumers requiring version bumps and likely
   dependents checked without a bump, including the reason. Verify every
   affected repo through its own Makefile as described below.

## Unpublished Sibling Dependencies

A change that spans repositories (for example sparse-tools, types, engine,
instance-manager, manager) has to build downstream before the upstream part is
published.

- Keep the dependency change in its own commit, directly below the feature
  commit: `build(deps): DO NOT MERGE - vendor local <siblings>`. It holds the
  `go.mod` `replace` directives and the regenerated `go.sum` and `vendor/`
  (`go mod tidy`, `go mod vendor`), and its message names the exact sibling
  commits by commit id; name a sibling pull request as
  `longhorn/go-common-libs-237`, never with `#` (`skill://commit-message`).
  The feature commit carries no `vendor/` or `replace` change. The
  build runs in a container that sees only `vendor/`, so a `replace` without
  the vendored result does not build.
  The upper-case `DO NOT MERGE` in the header fails the commitlint check
  (`subject-case`) on purpose: the failed check blocks a merge until the
  siblings merge and the commit is replaced. Do not change the header.
- Default, one writer working through the repositories in order:
  `replace github.com/longhorn/<repo> => ../<repo>`. The path points at the
  sibling's working tree, so vendor only when that tree is at the commit you
  mean, and vendor again after the sibling changes.
- Pin a commit instead when the sibling's working tree cannot be relied on:
  another writer is changing it, or you need a commit below its top. Push the
  sibling to `origin` on the bookmark `<key>-integration`
  (`jj git push --remote origin --bookmark <key>-integration`) and replace
  with the fork's pseudo-version:
  `replace github.com/longhorn/<repo> => github.com/<fork-owner>/<fork-repo> v0.0.0-<UTC time>-<12-char sha>`
  (`go list -m <fork module>@<sha>` prints it). `repo/AGENTS.md` holds the
  rules for that bookmark, including the exception for security fixes: read
  it before the first push.
- After a rebase or an amend of a pinned sibling, move `<key>-integration`
  forward to the new tree with a `DO NOT MERGE` child of its old head:
  `jj new <key>-integration`, `jj restore --from <new commit>`,
  `jj commit -m "build(deps): DO NOT MERGE - move integration to <new commit>"`,
  `jj bookmark set <key>-integration -r @-`, then push it and pin that child.
  Check that its tree equals the new commit
  (`git rev-parse <child>^{tree} <new commit>^{tree}`). Downstream pins then
  stay reachable on `origin`.
- Check each pin and each integration move with `scripts/verify-pin.sh`:
  `pin <consumer> <rev> github.com/longhorn/<repo> repo/<repo> <fork-rev>`
  checks the pseudo-version (hash and UTC time) and that every vendored file
  equals the fork commit; `integration <checkout> <integration-rev> <pr-head>
  <old-integration-rev>` checks the tree and the forward move.
- Before publication, in dependency order, replace each `DO NOT MERGE` commit
  with the real version bump of the published sibling, and check that no
  `replace` to a sibling path or a fork is left.

## Current Native Pattern

Many native repos define explicit Make targets like this:

```makefile
build:
	docker buildx build --target build-artifacts --output type=local,dest=. -f Dockerfile .

validate:
	docker buildx build --target validate -f Dockerfile .

test:
	docker buildx build --target test-artifacts --output type=local,dest=. -f Dockerfile .

ci:
	docker buildx build --target ci-artifacts --output type=local,dest=. -f Dockerfile .

package:
	bash scripts/package

.DEFAULT_GOAL := ci
```

Some repos build a test image first and then run it with `docker run`, often
with privileged flags or host mounts for storage tests. Always read the local
Makefile before assuming a target is pure `docker buildx build`.

## Dockerfile Stages

Current native Dockerfiles usually define these stages:

| Stage | Purpose |
|-------|---------|
| `base` | Toolchain, system packages, vendored module flags, source copy |
| `build` | Runs `./scripts/build` |
| `validate` | Runs `./scripts/validate` |
| `test` | Runs `./scripts/test` when tests can run inside a build stage |
| `build-artifacts` | Copies built binaries to local output |
| `test-artifacts` | Copies coverage or test output to local output |
| `ci-artifacts` | Combines CI outputs such as binaries, validation markers, and coverage |

`GOFLAGS=-mod=vendor` is commonly set in the Dockerfile, not by the host shell.
The Dockerfile is the source of truth for Go version, OS packages, lint version,
build tags, and required native libraries.

## Quick Reference

| Command | Purpose | Notes |
|---------|---------|-------|
| `make` | Default CI target | Usually equivalent to `make ci` |
| `make build` | Build binaries | Usually writes `bin/` artifacts locally |
| `make test` | Run unit tests | May run inside Buildx or a privileged test container |
| `make validate` | Lint/static checks | Usually a Dockerfile `validate` stage |
| `make ci` | CI-equivalent artifact build | Usually writes artifacts locally |
| `make package` | Build/publish image artifacts | Usually delegates to `scripts/package` |
| `make generate` | Repo-specific generation | Common in `longhorn-manager`; inspect Makefile |

An image of a revision other than the checkout (a commit under test while
another ticket uses the checkout, or a throwaway patch): `bash
scripts/build-image-from-rev.sh [--patch <file>] <checkout> <rev>
<repo>/<name>:<tag>`. It works for every repository with `scripts/version`
and `scripts/package`. Do not build from a `git archive` export, which has
no Git data for `scripts/version`, or on a branch named `master`, on which
`scripts/build` of several repositories adds `-cover`.

Run time, as a timeout reference only: in `longhorn-manager`, `make validate`
followed by `make test` took about 10 to over 40 minutes in 2026-11; a cold
Buildx cache is the slow end. The time varies with the cache and the host and
is not a performance target. Give such a run a timeout of an hour, or run it
in the background, so that a slow run does not end as a tool timeout and get
run again.

## Legacy Dapper Repos

Some shared/helper repos may still use the older dynamic script pattern:

```makefile
TARGETS := $(shell ls scripts)

.dapper:
	@echo Downloading dapper
	@curl -sL https://releases.rancher.com/dapper/latest/dapper-`uname -s`-`uname -m` > .dapper.tmp
	@chmod +x .dapper.tmp
	@./.dapper.tmp -v
	@mv .dapper.tmp .dapper

$(TARGETS): .dapper
	./.dapper $@
```

Treat Dapper as a repo-local legacy implementation detail, not the workspace
default. If a repo has both `.dapper` Makefile targets and `Dockerfile.dapper`,
follow that repo's Makefile and inspect `Dockerfile.dapper` for environment
variables such as `DAPPER_ENV`.

## Adding or Changing Build Tasks

For Buildx-native repos:

1. Read the existing Makefile and Dockerfile stages.
2. Add or adjust the script under `scripts/` only when the Dockerfile stage
   already calls it or will be updated to call it.
3. Add or update the Make target when the task must be invokable directly.
4. Keep artifacts explicit with `--output type=local,dest=.` when local files
   are expected.

For legacy Dapper repos, adding an executable file under `scripts/` may still
create a Make target automatically, but only rely on that when the Makefile uses
`TARGETS := $(shell ls scripts)`.

## Debugging Build Issues

1. Inspect `Makefile` to identify the exact command and target.
2. Inspect `Dockerfile` for the stage invoked by Make.
3. Inspect the called script under `scripts/`.
4. Reproduce with the same Make target before using host-side shortcuts.
5. If the target uses `docker run`, check required privileges and mounts such as
   `/dev`, `/proc`, `/sys`, `/tmp`, or bind propagation.

On this workstation, containers on the default Docker network have no
outbound TCP (`~/.pi/agent/AGENTS.md`), and Buildx steps that download
packages fail. A target without `--builder` takes `--network host` on its
`docker buildx build` command. A target that runs Buildx through the named
builder `$(MACHINE)` (`MACHINE := longhorn`; for example go-common-libs
`make ci`) does not: use the host-network builder `longhorn-hostnet` through
the Make variable, without a Makefile change, and report it as a deviation:

```bash
docker buildx inspect longhorn-hostnet >/dev/null 2>&1 ||
  docker buildx create --name longhorn-hostnet --driver docker-container \
    --driver-opt network=host \
    --buildkitd-flags '--allow-insecure-entitlement security.insecure --allow-insecure-entitlement network.host'
make MACHINE=longhorn-hostnet ci
```

Common Buildx checks:

```bash
docker buildx version
docker buildx ls
make validate
make test
```

## longhorn-engine Integration Tests Without iscsiadm

`make integration-test` in longhorn-engine uses the machine's iscsiadm and
iscsid, so on a host without them every iSCSI frontend test fails. Run the
target in a VM of the Incus test cluster (`skill://incus-test-cluster`):

```bash
bash scripts/engine-integration-test.sh [--vm <name>] [<checkout>] [-- <tox args>]
```

- It builds from the checkout as it is on disk, without ignored files; `make
  integration-test` would copy a stale `bin/longhorn` into the image and test
  that instead of the source. The checkout is never written.
- `tox.ini` ends the pytest command with `--exitfirst`. For a whole-suite
  result pass `-- -x 'testenv.commands=py.test core data instance --durations=20'`;
  for selected tests pass `-- -e py3 -- -k <expr>`.
- Exit status is the test command's; 125 means the tests did not run. Search
  the file named by `Full log:` with `grep`.
- `--help` gives the default VM, the cleanup, and what stays behind.

## Agent Verification Rules

- MUST use Make targets for final build/test/validate verification.
- SHOULD mention when verification was skipped because Docker, Buildx, network,
  or privileged mounts were unavailable.
- MAY use host `go test` for fast local debugging only when followed by Make.
- MUST inspect non-native repos, CSI sidecars, UI, and test repos before choosing
  commands; do not assume native Longhorn targets.

## References

- Repo Makefile: target names, Docker Buildx invocations, package commands.
- Repo Dockerfile: build environment and stage behavior.
- Repo scripts: implementation of build, test, validate, ci, package.
- `repo/AGENTS.md`: workspace policy.
