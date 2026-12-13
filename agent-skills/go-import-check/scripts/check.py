#!/usr/bin/env python3
"""Check the imports of the Go files that a change adds or modifies.

A repository with its own checker (.github/scripts/check_go_imports.py, as in
longhorn-manager and cli) enforces one import order in CI: that checker runs
on each changed file. Every other repository asks to follow the grouping of
the file: there, each import that the base version of a file already has must
keep its place and its group, and a new import gets a note when it joins a
group of another origin. A new file gets the longhorn-manager order as notes.
Notes do not fail the check.
"""

import argparse
import re
import subprocess
import sys
from pathlib import Path

EXCLUDED_PARTS = {"vendor", "generated", "dist"}
OWN_CHECKER = ".github/scripts/check_go_imports.py"
IMPORT_SPEC = re.compile(r'^\s*(?:(?P<alias>[._A-Za-z][._A-Za-z0-9]*)\s+)?"(?P<path>[^"]+)"')
SINGLE_IMPORT = re.compile(r'^import\s+(?:(?P<alias>[._A-Za-z][._A-Za-z0-9]*)\s+)?"(?P<path>[^"]+)"')
BLOCK_START = re.compile(r"^import\s*\(\s*$")
DECLARATION = re.compile(r"^(func|type|var|const)\b")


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
    candidate = Path(path)
    return (
        candidate.suffix == ".go"
        and not any(part in EXCLUDED_PARTS for part in candidate.parts)
        and not candidate.name.startswith("zz_generated.")
    )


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
            "--diff-filter=ACM",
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


def run_checker(checker: Path, repo: Path, files: list[str], capture: bool = False) -> subprocess.CompletedProcess:
    return subprocess.run(
        [sys.executable, str(checker)],
        cwd=repo,
        input="\n".join(files) + "\n",
        text=True,
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.STDOUT if capture else None,
    )


Spec = tuple[str, str]  # (alias or "", import path)


def import_groups(text: str) -> list[list[Spec]]:
    """Return the imports of a Go file as groups of (alias, path).

    A blank line or the end of an import block ends a group. A comment line
    does not. A block comment, such as a cgo preamble, is skipped.
    """
    groups: list[list[Spec]] = []
    current: list[Spec] = []
    in_block = False
    in_comment = False

    def close() -> None:
        nonlocal current
        if current:
            groups.append(current)
            current = []

    for line in text.splitlines():
        stripped = line.strip()
        if in_comment:
            in_comment = "*/" not in stripped
            continue
        if stripped.startswith("/*") and "*/" not in stripped:
            in_comment = True
            continue
        if in_block:
            if stripped.startswith(")"):
                in_block = False
                close()
            elif not stripped:
                close()
            elif not stripped.startswith("//"):
                match = IMPORT_SPEC.match(line)
                if match:
                    current.append((match.group("alias") or "", match.group("path")))
        elif BLOCK_START.match(line):
            in_block = True
        elif match := SINGLE_IMPORT.match(line):
            groups.append([(match.group("alias") or "", match.group("path"))])
        elif DECLARATION.match(line):
            break
    close()
    return groups


def show(spec: Spec) -> str:
    alias, path = spec
    return f'{alias} "{path}"' if alias else f'"{path}"'


def moved_imports(base_groups: list[list[Spec]], head_groups: list[list[Spec]]) -> list[str]:
    """Return what the change did to the imports that the base already has."""
    head_place = {spec: (g, i) for g, group in enumerate(head_groups) for i, spec in enumerate(group)}
    base_group = {spec: g for g, group in enumerate(base_groups) for spec in group}
    kept = [spec for group in base_groups for spec in group if spec in head_place]
    problems = []
    for first, second in zip(kept, kept[1:]):
        together = base_group[first] == base_group[second]
        if head_place[first] > head_place[second]:
            problems.append(f"{show(second)} moved above {show(first)}")
        elif together != (head_place[first][0] == head_place[second][0]):
            if together:
                problems.append(f"{show(first)} and {show(second)} were in one group and are now apart")
            else:
                problems.append(f"{show(first)} and {show(second)} were in two groups and are now in one")
    return problems


def origin(path: str, module: str) -> str:
    if "." not in path.split("/", 1)[0]:
        return "standard library"
    if path == module or path.startswith(module + "/"):
        return "this repository"
    if path.startswith("github.com/longhorn/"):
        return "other Longhorn"
    return "third-party"


def misplaced_imports(base_groups: list[list[Spec]], head_groups: list[list[Spec]], module: str) -> list[str]:
    """Return the new imports that joined a group of imports of another origin."""
    old = {spec for group in base_groups for spec in group}
    notes = []
    for group in head_groups:
        origins = {origin(spec[1], module) for spec in group if spec in old}
        for spec in group:
            if origins and spec not in old and origin(spec[1], module) not in origins:
                notes.append(
                    f"new {origin(spec[1], module)} import {show(spec)} is in a group of "
                    f"{', '.join(sorted(origins))} imports"
                )
    return notes


def module_path(repo: Path) -> str:
    for line in (repo / "go.mod").read_text(encoding="utf-8").splitlines():
        if line.startswith("module "):
            return line.split()[1]
    return ""


def check_kept_imports(root: Path, repo: Path, files: list[str], base: str | None) -> bool:
    """Check a repository that has no import checker of its own."""
    print(f"Checking {repo.name}: {len(files)} Go file(s); no own checker, so existing imports must stay in place")
    module = module_path(repo)
    passed = True
    new_files = []
    for path in files:
        base_text = git_ok(repo, "show", f"{base}:{path}") if base else None
        if base_text is None:
            new_files.append(path)
            continue
        base_groups = import_groups(base_text)
        head_groups = import_groups((repo / path).read_text(encoding="utf-8", errors="replace"))
        for problem in moved_imports(base_groups, head_groups):
            print(f"{path}: existing imports changed: {problem}")
            passed = False
        for note in misplaced_imports(base_groups, head_groups, module):
            print(f"note: {path}: {note}")
    if not passed:
        print(
            "Restore the import block of the base, then add only the new import lines, "
            "each in the group where the file keeps imports of that kind."
        )
    reference = root / "repo/longhorn-manager" / OWN_CHECKER
    if new_files and reference.is_file():
        result = run_checker(reference, repo, new_files, capture=True)
        if result.returncode != 0:
            print(f"note: new file(s) differ from the longhorn-manager import order; follow the AGENTS.md of {repo.name}:")
            for line in result.stdout.splitlines():
                if line.strip():
                    print(f"note:   {line}")
    return passed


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
        checked_repositories = 0
        checked_files = 0
        passed = True
        for repo in repository_paths(root, args.repositories):
            if not (repo / "go.mod").is_file() or not (repo / ".git").exists():
                raise RuntimeError(f"not a Go repository: {repo}")
            files, base, base_label = changed_go_files(repo, args.base)
            if not files:
                if args.repositories:
                    print(f"{repo.name}: no changed Go files since {base_label}")
                continue
            checked_repositories += 1
            checked_files += len(files)
            own = repo / OWN_CHECKER
            if own.is_file():
                print(f"Checking {repo.name}: {len(files)} Go file(s) with its own checker")
                passed = run_checker(own, repo, files).returncode == 0 and passed
            else:
                passed = check_kept_imports(root, repo, files, base) and passed

        if not passed:
            return 1
        print(
            f"Go import check passed for {checked_files} file(s) "
            f"in {checked_repositories} repository/repositories."
        )
        return 0
    except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
        print(f"go-import-check: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
