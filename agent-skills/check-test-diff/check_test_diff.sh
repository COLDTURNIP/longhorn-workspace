#!/usr/bin/env bash
set -euo pipefail

# check_test_diff.sh
# Guard script to prevent accidental deletion or large removals of *_test.go files
# Usage: check_test_diff.sh [--repo <path> | -C <path>] [--upstream [--base <ref>]]
resolve_script_dir() {
  local source_path=${BASH_SOURCE[0]} source_dir target
  while [ -h "$source_path" ]; do
    source_dir=$(CDPATH= cd -- "$(dirname -- "$source_path")" && pwd -P)
    target=$(readlink "$source_path")
    case "$target" in
      /*) source_path=$target ;;
      *) source_path="$source_dir/$target" ;;
    esac
  done
  CDPATH= cd -- "$(dirname -- "$source_path")" && pwd -P
}
SCRIPT_DIR=$(resolve_script_dir)
WORKSPACE_ROOT=$SCRIPT_DIR
while [ ! -f "$WORKSPACE_ROOT/AGENTS.md" ] || [ ! -d "$WORKSPACE_ROOT/agent-skills" ] || [ ! -d "$WORKSPACE_ROOT/repo" ]; do
  PARENT_DIR=$(dirname "$WORKSPACE_ROOT")
  if [ "$PARENT_DIR" = "$WORKSPACE_ROOT" ]; then
    echo "Longhorn workspace root not found" >&2
    exit 3
  fi
  WORKSPACE_ROOT=$PARENT_DIR
done
cd "$WORKSPACE_ROOT"


repo=""
upstream=false
upstream_base=""

usage(){
  cat <<EOF
Usage: $0 [--repo <path> | -C <path>] [--upstream [--base <ref>]]

With --upstream: lists every test file that exists on the upstream default
branch (or on --base <ref>) and has lines changed or removed since then,
committed or not. Exits with status 1 if there is any: such a change touches
an existing test case and needs the user's explicit approval. A Go test file
is compared declaration by declaration (scripts/lib/test_case_diff.go): moved
imports, new declarations, and new rows of a table literal are additions; a
line changed, removed, or added inside an existing declaration is a change.
Files with only additions are listed for information and do not fail.

Without --upstream:
Runs git diff against HEAD in the current repository (or the one given by --repo / -C).
Exits with status 1 if any *_test.go file is deleted, or if any *_test.go file
has more than 100 deleted lines in the diff. Otherwise exits 0.
EOF
}

if [ "$#" -gt 0 ]; then
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --repo|-C)
        shift
        if [ "$#" -eq 0 ]; then
          echo "Error: missing path for $1" >&2
          usage
          exit 2
        fi
        repo="$1"
        shift
        ;;
      --upstream)
        upstream=true
        shift
        ;;
      --base)
        shift
        if [ "$#" -eq 0 ]; then
          echo "Error: missing ref for --base" >&2
          usage
          exit 2
        fi
        upstream_base="$1"
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        echo "Unknown argument: $1" >&2
        usage
        exit 2
        ;;
    esac
  done
fi

git_cmd=(git)
if [ -n "$repo" ]; then
  if [ ! -d "$repo" ]; then
    echo "Error: repository path '$repo' does not exist" >&2
    exit 2
  fi
  # Verify this is a git repository
  if ! git -C "$repo" rev-parse --git-dir >/dev/null 2>&1; then
    echo "Error: '$repo' is not a git repository" >&2
    exit 2
  fi
  git_cmd+=( -C "$repo" )
fi

# Upstream mode: an "existing test case" is one that is on the upstream default
# branch. Compare the working tree (committed and uncommitted work) with the
# merge base, so that a jj working copy that is an empty change still shows the
# committed work below it.
if [ "$upstream" = true ]; then
  base_ref=$upstream_base
  if [ -z "$base_ref" ]; then
    for candidate in refs/remotes/upstream/HEAD refs/remotes/upstream/master \
      refs/remotes/upstream/main refs/remotes/origin/HEAD; do
      if "${git_cmd[@]}" rev-parse -q --verify "$candidate" >/dev/null 2>&1; then
        base_ref=$candidate
        break
      fi
    done
  fi
  if [ -z "$base_ref" ]; then
    echo "Error: no upstream ref found; name one with --base <ref>" >&2
    exit 2
  fi
  if ! base=$("${git_cmd[@]}" merge-base HEAD "$base_ref" 2>/dev/null); then
    echo "Error: cannot find the merge base of HEAD and '$base_ref'" >&2
    exit 2
  fi
  # The ref moves when someone fetches; name the commits compared so a report
  # can be checked against the upstream head the ticket expects.
  echo "Comparing with ${base_ref#refs/remotes/} at $("${git_cmd[@]}" rev-parse --short "$base_ref"), merge base $("${git_cmd[@]}" rev-parse --short "$base")"

  # A Go test file is also compared declaration by declaration
  # (scripts/lib/test_case_diff.go): moved imports and new table rows are
  # additions; a line changed or added inside an existing declaration is a
  # modification. Without Go, the line counts decide.
  ast_tool="$WORKSPACE_ROOT/scripts/lib/test_case_diff.go"
  go_bin=$(command -v go || true)
  repo_abs=$(CDPATH= cd -- "${repo:-.}" && pwd -P)
  ast_out=""
  ast_dir=$(mktemp -d)
  trap 'rm -rf "$ast_dir"' EXIT
  ast_built=""
  ast_check() { # <path>: sets ast_out; status 0 no modification, 1 modified, 3 not run
    local path=$1 rc
    ast_out=""
    case "$path" in *.go) ;; *) return 3 ;; esac
    [ -n "$go_bin" ] && [ -f "$ast_tool" ] && [ -f "$repo_abs/$path" ] || return 3
    if [ -z "$ast_built" ]; then
      if (cd "$ast_dir" && GOFLAGS= GOWORK=off "$go_bin" build -o "$ast_dir/test_case_diff" "$ast_tool") >/dev/null 2>&1; then
        ast_built=yes
      else
        ast_built=no
      fi
    fi
    [ "$ast_built" = yes ] || return 3
    "${git_cmd[@]}" show "$base:$path" > "$ast_dir/base.go" 2>/dev/null || return 3
    set +e
    ast_out=$("$ast_dir/test_case_diff" "$ast_dir/base.go" "$repo_abs/$path" 2>&1)
    rc=$?
    set -e
    ast_out=${ast_out//"$repo_abs/$path: "/}
    case $rc in 0|1) return "$rc" ;; *) return 3 ;; esac
  }

  declare -a touched=() grown=()
  while IFS=$'\t' read -r added deleted path; do
    [ -n "$path" ] || continue
    if [ ! -e "$repo_abs/$path" ]; then
      touched+=("$path (deleted)")
      continue
    fi
    rc=0
    ast_check "$path" || rc=$?
    note=""
    case "$path" in *.go) [ "$rc" -eq 3 ] && note="; declaration check did not run, line counts only" ;; esac
    if [ "$rc" -eq 1 ]; then
      touched+=("$path (-$deleted +$added); existing declarations changed:")
      while IFS= read -r line; do touched+=("    $line"); done <<<"$ast_out"
    elif [ "$deleted" = "-" ] || [ "$deleted" -gt 0 ]; then
      if [ "$rc" -eq 0 ]; then
        grown+=("$path (-$deleted +$added; the removed lines are moved imports or unchanged existing declarations)")
      else
        touched+=("$path (-$deleted +$added$note)")
      fi
    else
      grown+=("$path (+$added$note)")
    fi
  done < <("${git_cmd[@]}" diff --numstat --no-renames --diff-filter=MD "$base" -- \
    ':(glob)**/*_test.go' ':(glob)**/test_*.py' ':(glob)**/*_test.py' \
    ':(exclude)vendor' 2>/dev/null || true)

  if [ "${#grown[@]}" -gt 0 ]; then
    echo "Upstream test files with only additions since ${base_ref#refs/remotes/} (new test functions, new table"
    echo "rows, moved imports; a Go file is compared declaration by declaration, other files by line counts):"
    for entry in "${grown[@]}"; do
      echo "  - $entry"
    done
  fi
  if [ "${#touched[@]}" -gt 0 ]; then
    echo "Error: upstream test files with changed or removed lines since ${base_ref#refs/remotes/}:" >&2
    for entry in "${touched[@]}"; do
      case "$entry" in
        "    "*) echo "$entry" >&2 ;;
        *) echo "  - $entry" >&2 ;;
      esac
    done
    echo "Each change to an existing test case needs the user's explicit approval for that case." >&2
    exit 1
  fi
  echo "OK: no upstream test file has changed or removed lines since ${base_ref#refs/remotes/}"
  exit 0
fi

# jj-first: use jj diff when available and no explicit --repo was given.
# Subrepos under repo/ are always plain git; jj only manages the workspace root.
USE_JJ=false
if [ -z "$repo" ] && test -d .jj && command -v jj >/dev/null 2>&1; then
  USE_JJ=true
fi

# 1) Detect deleted test files
if [ "$USE_JJ" = true ]; then
  mapfile -t deleted_tests < <(jj diff --summary 2>/dev/null | grep '^D ' | cut -d' ' -f2- | grep -E '_test\.go$' || true)
else
  # git --name-status outputs tab-separated: D<TAB>path
  mapfile -t deleted_tests < <("${git_cmd[@]}" diff --name-status --diff-filter=D HEAD 2>/dev/null | cut -f2 | grep -E '_test\.go$' || true)
fi

if [ "${#deleted_tests[@]}" -gt 0 ]; then
  echo "Error: the following *_test.go files were deleted in git diff HEAD:" >&2
  for f in "${deleted_tests[@]}"; do
    echo "  - $f" >&2
  done
  exit 1
fi

# 2) Check deleted line counts for added/changed/modified files
declare -a too_many_deleted=()

# Iterate numstat lines: added\tdeleted\tpath
# jj diff --git produces a unified diff; parse it to extract per-file removed-line counts
if [ "$USE_JJ" = true ]; then
  # Parse unified diff from jj: count removed lines per file.
  # Check and reset happen at each '--- a/' header (when the previous file's count is complete).
  current_file=""
  deleted_count=0
  while IFS= read -r line; do
    case "$line" in
      "--- a/"*)
        # Flush previous file before starting the next one
        if [ -n "$current_file" ] && [ "$deleted_count" -gt 100 ]; then
          case "$current_file" in
            *_test.go) too_many_deleted+=("$current_file:$deleted_count") ;;
          esac
        fi
        current_file="${line#--- a/}"
        deleted_count=0
        ;;
      "-"*)
        # Count removed lines; '--- a/' is caught above so only real removals reach here
        case "$current_file" in
          *_test.go) deleted_count=$((deleted_count + 1)) ;;
        esac
        ;;
    esac
  done < <(jj diff --git 2>/dev/null || true)
  # Flush last file
  if [ -n "$current_file" ] && [ "$deleted_count" -gt 100 ]; then
    case "$current_file" in
      *_test.go) too_many_deleted+=("$current_file:$deleted_count") ;;
    esac
  fi
else
  while IFS=$'\t' read -r added deleted path; do
    case "$path" in
      *_test.go)
        if [[ "$deleted" =~ ^[0-9]+$ ]]; then
          if [ "$deleted" -gt 100 ]; then
            too_many_deleted+=("$path:$deleted")
          fi
        fi
        ;;
    esac
  done < <("${git_cmd[@]}" diff --numstat --diff-filter=ACM HEAD 2>/dev/null || true)
fi

if [ "${#too_many_deleted[@]}" -gt 0 ]; then
  echo "Error: the following *_test.go files have more than 100 deleted lines in git diff HEAD:" >&2
  for entry in "${too_many_deleted[@]}"; do
    IFS=':' read -r p c <<<"$entry"
    echo "  - $p : $c deleted lines" >&2
  done
  exit 1
fi

echo "OK: no deleted *_test.go files and no *_test.go with >100 deleted lines in diff"
exit 0
