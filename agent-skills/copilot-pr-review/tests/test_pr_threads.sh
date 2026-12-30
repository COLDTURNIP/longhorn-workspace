#!/usr/bin/env bash
# Offline tests for scripts/pr-threads.sh. A fake gh on PATH serves two pages
# of fixture JSON and records every call, so no request reaches GitHub.
# Run from the skill directory: bash tests/test_pr_threads.sh
set -euo pipefail
export LC_ALL=C

SCRIPT=$(realpath -- "$(dirname -- "${BASH_SOURCE[0]}")/../scripts/pr-threads.sh")
TEMP=$(mktemp -d)
trap 'rm -rf -- "$TEMP"' EXIT
mkdir -p "$TEMP/bin"
export GH_FAKE_LOG="$TEMP/gh.log"
fails=0

cat >"$TEMP/bin/gh" <<'FAKE_GH'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$GH_FAKE_LOG"
case " $* " in *" r=missing "*) echo '{"data":{"repository":{"pullRequest":null}}}'; exit 0 ;; esac
case " $* " in *" r=broken "*) echo 'HTTP 502' >&2; exit 1 ;; esac
case " $* " in *" r=big "*)
  # Two pages: the first one has more thread text than one jq argument can
  # hold (128 KiB), so the script must not pass it as an argument.
  if [[ " $* " == *" after=b1 "* ]]; then
    echo '{"data":{"repository":{"pullRequest":{"url":"https://github.com/o/big/pull/1","headRefOid":"0123456789ab","reviewThreads":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[{"isResolved":true,"isOutdated":false,"path":"b.go","line":1,"originalLine":1,"comments":{"nodes":[{"databaseId":32,"author":{"login":"alice"},"path":"b.go","line":1,"originalLine":1,"outdated":false,"createdAt":"2026-12-01T00:00:00Z","replyTo":null,"body":"short"}]}}]}}}}}'
    exit 0
  fi
  body=$(head -c 200000 /dev/zero | tr '\0' 'x')
  printf '{"data":{"repository":{"pullRequest":{"url":"https://github.com/o/big/pull/1","headRefOid":"0123456789ab","reviewThreads":{"pageInfo":{"hasNextPage":true,"endCursor":"b1"},"nodes":[{"isResolved":false,"isOutdated":false,"path":"a.go","line":1,"originalLine":1,"comments":{"nodes":[{"databaseId":31,"author":{"login":"alice"},"path":"a.go","line":1,"originalLine":1,"outdated":false,"createdAt":"2026-12-01T00:00:00Z","replyTo":null,"body":"%s"}]}}]}}}}}\n' "$body"
  exit 0 ;;
esac
case " $* " in
  *" after=c1 "*)
    echo '{"data":{"repository":{"pullRequest":{"url":"https://github.com/o/r/pull/7","headRefOid":"0123456789ab",'
    echo '"reviewThreads":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[{"isResolved":true,"isOutdated":true,"path":"b.go","line":null,"originalLine":3,'
    echo '"comments":{"nodes":[{"databaseId":21,"author":null,"path":"b.go","line":null,"originalLine":3,"outdated":true,"createdAt":"2026-12-02T00:00:00Z","replyTo":null,"body":"old note"}]}}]}}}}}' ;;
  *)
    echo '{"data":{"repository":{"pullRequest":{"url":"https://github.com/o/r/pull/7","headRefOid":"0123456789ab",'
    echo '"reviewThreads":{"pageInfo":{"hasNextPage":true,"endCursor":"c1"},"nodes":[{"isResolved":false,"isOutdated":false,"path":"a.go","line":12,"originalLine":12,'
    echo '"comments":{"nodes":[{"databaseId":11,"author":{"login":"copilot-pull-request-reviewer"},"path":"a.go","line":12,"originalLine":12,"outdated":false,"createdAt":"2026-12-01T00:00:00Z","replyTo":null,"body":"line one\r\nline two"},'
    echo '{"databaseId":12,"author":{"login":"alice"},"path":"a.go","line":12,"originalLine":12,"outdated":false,"createdAt":"2026-12-01T01:00:00Z","replyTo":{"databaseId":11},"body":"Fixed."}]}}]}}}}}' ;;
esac
FAKE_GH
chmod +x "$TEMP/bin/gh"
export PATH="$TEMP/bin:$PATH"
# Each check reads the status of the command before it.
set +e

check() { # <name> <condition result 0/1>
  if [ "$2" -eq 0 ]; then printf 'ok   %s\n' "$1"; else printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); fi
}
has() { grep -qF -- "$2" <<<"$1"; }

out=$(bash "$SCRIPT" o/r#7)
has "$out" "== https://github.com/o/r/pull/7  head 01234567"; check "prints the pull request and the head" $?
has "$out" "threads: 2, open: 1"; check "counts the threads of both pages" $?
has "$out" "--- thread 1/2: open, current, a.go:12"; check "prints the state and place of a thread" $?
has "$out" "comment 12 reply-to 11 author alice at 2026-12-01T01:00:00Z a.go:12"; check "prints the reply link of a comment" $?
has "$out" "$(printf '    line one\n    line two')"; check "prints the full body, indented, without CR" $?
has "$out" "--- thread 2/2: resolved, outdated, b.go:3"; check "falls back to the original line" $?
has "$out" "comment 21 reply-to - author ghost at 2026-12-02T00:00:00Z outdated b.go:3"; check "prints a deleted author and an outdated comment" $?
grep -q 'after=c1' "$GH_FAKE_LOG"; check "reads the next page with the cursor" $?
! grep -qE -- '(^| )(-X|--method)( |$)|mutation' "$GH_FAKE_LOG"; check "sends only read queries" $?

msg=$(bash "$SCRIPT" o/r#7 --out "$TEMP/threads.txt")
has "$msg" "wrote 2 thread(s) of o/r#7"; check "--out reports the file" $?
[ "$(cat "$TEMP/threads.txt")" = "$out" ]; check "--out writes the same report" $?

big=$(bash "$SCRIPT" o/big#1 2>&1)
has "$big" "threads: 2, open: 1"; check "reads more thread text than a jq argument holds" $?

bash "$SCRIPT" o/missing#1 >/dev/null 2>&1; s1=$?
bash "$SCRIPT" o/broken#1 >/dev/null 2>&1; s2=$?
bash "$SCRIPT" o/r >/dev/null 2>&1; s3=$?
bash "$SCRIPT" o/r#x >/dev/null 2>&1; s4=$?
[ "$s1" -eq 2 ]; check "a missing pull request exits 2" $?
[ "$s2" -eq 2 ]; check "a gh error exits 2" $?
[ "$s3" -eq 2 ] && [ "$s4" -eq 2 ]; check "a bad target exits 2" $?

if [ "$fails" -ne 0 ]; then
  printf '%s test(s) failed\n' "$fails"
  exit 1
fi
printf 'all tests passed\n'
