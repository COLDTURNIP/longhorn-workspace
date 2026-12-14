#!/usr/bin/env python3
"""Check the imports of the Go files that a change adds or modifies.

Every changed non-vendor Go file must pass the longhorn-manager import checker
(.github/scripts/check_go_imports.py), which is the written form of the team
convention. A repository that has that checker uses its own copy, as its CI
does. Every other repository uses the copy on the upstream default branch of
repo/longhorn-manager, read with git show at run time, so the gate follows the
CI checker without a vendored copy that can go stale. The checker reads the
module path from the go.mod of the repository.
"""

import argparse
import subprocess
import sys
import tempfile
from pathlib import Path

OWN_CHECKER = ".github/scripts/check_go_imports.py"
MANAGER = "repo/longhorn-manager"
MANAGER_REFS = ("upstream/HEAD", "upstream/master", "upstream/main")


def workspace_root() -> Path:
    for parent in Path(__file__).resolve().parents:
        if (
            (parent / "AGENTS.md").is_file()
            and (parent / "agent-skills").is_dir()
            and (parent / "repo").is_dir()
        ):
            return parent
    raise RuntimeError("Longhorn workspace root not found")


def git_lines(repo: Path, *args: str) -> set[str]:
    result = subprocess.run(
        ["git", "-C", str(repo), *args],
        check=True,
        stdout=subprocess.PIPE,
        text=True,
    )
    return {line for line in result.stdout.splitlines() if line}


def eligible_go_file(path: str) -> bool:
    """Select the files that the CI workflow selects: Go files outside vendor."""
    candidate = Path(path)
    return candidate.suffix == ".go" and "vendor" not in candidate.parts[:-1]


UPSTREAM_REFS = (
    "refs/remotes/upstream/HEAD",
    "refs/remotes/upstream/master",
    "refs/remotes/upstream/main",
    "refs/remotes/origin/HEAD",
)


def git_ok(repo: Path, *args: str) -> str | None:
    result = subprocess.run(
        ["git", "-C", str(repo), *args],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
    )
    return result.stdout.strip() if result.returncode == 0 else None


def diff_base(repo: Path, requested: str | None) -> tuple[str | None, str]:
    """Return the commit to diff against and a label for it.

    Committed work counts as changed: the base is the merge base of HEAD with
    the upstream default branch, not HEAD. A jj working copy is usually an
    empty change on top of committed work, so a diff against HEAD sees nothing.
    """
    if git_ok(repo, "rev-parse", "--verify", "HEAD") is None:
        return None, "no commits"
    if requested:
        base = git_ok(repo, "merge-base", "HEAD", requested)
        if base is None:
            raise RuntimeError(f"{repo.name}: cannot resolve base {requested!r}")
        return base, requested
    for ref in UPSTREAM_REFS:
        base = git_ok(repo, "merge-base", "HEAD", ref)
        if base is not None:
            return base, ref.removeprefix("refs/remotes/")
    print(
        f"go-import-check: {repo.name}: no upstream ref found; "
        "checking uncommitted files only (pass --base to name one)",
        file=sys.stderr,
    )
    return "HEAD", "HEAD"


def changed_go_files(repo: Path, requested_base: str | None) -> tuple[list[str], str | None, str]:
    base, label = diff_base(repo, requested_base)
    changed = (
        git_lines(
            repo,
            "diff",
            "--diff-filter=ACMRT",
            "--name-only",
            base,
            "--",
            "*.go",
            ":!vendor/**",
        )
        if base is not None
        else set()
    )
    untracked = git_lines(
        repo,
        "ls-files",
        "--others",
        "--exclude-standard",
        "--",
        "*.go",
        ":!vendor/**",
    )
    files = sorted(path for path in changed | untracked if eligible_go_file(path))
    return files, base, label


def repository_paths(root: Path, requested: list[str]) -> list[Path]:
    if requested:
        repositories = []
        for value in requested:
            path = Path(value)
            if not path.is_absolute():
                path = root / path
            repositories.append(path.resolve())
        return repositories

    return sorted(
        path.resolve()
        for path in (root / "repo").iterdir()
        if path.is_dir() and (path / "go.mod").is_file() and (path / ".git").exists()
    )


def run_checker(checker: Path, repo: Path, files: list[str]) -> bool:
    result = subprocess.run(
        [sys.executable, "-I", str(checker)],
        cwd=repo,
        input="\n".join(files) + "\n",
        text=True,
    )
    return result.returncode == 0


def manager_checker(root: Path) -> tuple[str, str]:
    """Return the source of the longhorn-manager checker and its revision."""
    manager = root / MANAGER
    for ref in MANAGER_REFS:
        revision = git_ok(manager, "rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}")
        if revision is None:
            continue
        source = git_ok(manager, "show", f"{revision}:{OWN_CHECKER}")
        if source:
            return source + "\n", f"{MANAGER} {ref} {revision[:12]}"
    raise RuntimeError(
        f"cannot read {OWN_CHECKER} from {MANAGER} at any of {', '.join(MANAGER_REFS)}; "
        f"run git -C {MANAGER} fetch upstream"
    )


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Check changed Go imports in Longhorn workspace repositories."
    )
    parser.add_argument("repositories", nargs="*", help="repo/* paths to check")
    parser.add_argument(
        "--base",
        help="revision to diff against (default: merge base with the upstream "
        "default branch); committed, uncommitted and untracked files since it "
        "are checked",
    )
    args = parser.parse_args()

    try:
        root = workspace_root()
        with tempfile.TemporaryDirectory(prefix="go-import-check-") as temporary:
            return check_repositories(root, args, Path(temporary))
    except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
        print(f"go-import-check: {error}", file=sys.stderr)
        return 2


def check_repositories(root: Path, args: argparse.Namespace, temporary: Path) -> int:
    """Run the import checker on the changed Go files of each repository."""
    fallback: Path | None = None
    checked_repositories = 0
    checked_files = 0
    passed = True
    for repo in repository_paths(root, args.repositories):
        if not (repo / "go.mod").is_file() or not (repo / ".git").exists():
            raise RuntimeError(f"not a Go repository: {repo}")
        files, _, base_label = changed_go_files(repo, args.base)
        if not files:
            if args.repositories:
                print(f"{repo.name}: no changed Go files since {base_label}")
            continue
        checked_repositories += 1
        checked_files += len(files)
        checker = repo / OWN_CHECKER
        if checker.is_file():
            source = f"its own {OWN_CHECKER}"
        else:
            if fallback is None:
                text, fallback_label = manager_checker(root)
                fallback = temporary / "check_go_imports.py"
                fallback.write_text(text, encoding="utf-8")
            checker, source = fallback, f"the checker of {fallback_label}"
        print(f"Checking {repo.name}: {len(files)} Go file(s) with {source}", flush=True)
        passed = run_checker(checker, repo, files) and passed

    if not passed:
        return 1
    print(
        f"Go import check passed for {checked_files} file(s) "
        f"in {checked_repositories} repository/repositories."
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
