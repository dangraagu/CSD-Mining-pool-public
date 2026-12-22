#!/usr/bin/env bash
# tests/bat_files_stored_crlf.sh — every .bat file is stored with CRLF line ends and in
# plain ASCII, in git itself.
#
# WHY: with LF alone, cmd.exe does not always find a label ("goto x", "call :x"): the
# published mine-auto.bat ended with "The system cannot find the batch label specified".
# People get the bytes that git stores: the installer fetches the .bat files raw from
# main, and the release is built on Linux. A Windows checkout hid this, because git put
# the CRs back there. ".gitattributes" now says "*.bat -text": git leaves the files alone.
#
# Runs everywhere, no cmd.exe needed.   Run: bash tests/bat_files_stored_crlf.sh
# Exit: 0 = all pass, 1 = at least one failure
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 1
cd "$REPO_ROOT" || exit 1
PASS=0; FAIL=0
ok()   { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
fail() { echo "  [FAIL] $1"; echo "         $2"; FAIL=$((FAIL + 1)); }

echo
echo "=== .bat files: CRLF and ASCII, as stored ==="
echo

# "unset" is what "-text" gives. Outside a git checkout (an unpacked archive) there is no answer.
mapfile -t files < <(find . -name '*.bat' -not -path './target/*' -not -path './tests/.it-*' | sed 's|^\./||' | sort)
attrs="$(git check-attr text -- "${files[@]}" 2>/dev/null)"
[ -n "$attrs" ] || echo "  [SKIP] not a git checkout: the rule in .gitattributes is not checked"
[ "${#files[@]}" -gt 0 ] || fail "find the .bat files" "there are none"
for f in "${files[@]}"; do
  hex="$(od -An -v -tx1 "$f")"; hex="${hex//[$'\r\n']/}"     # as hex: some tools on Windows drop a CR on their way
  rest="${hex// 0d 0a/}"
  case "$rest" in
    *" 0a"*|*" 0d"*) fail "$f: every line ends in CRLF" "found a line that does not; an editor or a git setting changed it" ;;
    *) ok "$f: every line ends in CRLF" ;;
  esac
  if [[ "$rest" =~ \ [89a-f][0-9a-f] ]]; then
    fail "$f: plain ASCII" "$(LC_ALL=C grep -n '[^[:print:][:space:]]' "$f" | head -3)"
  else
    ok "$f: plain ASCII"
  fi
  case "$attrs" in
    '') ;;
    *"$f: text: unset"*) ok "$f: git stores it as it is" ;;
    *) fail "$f: git stores it as it is" ".gitattributes needs '*.bat -text' below '* text=auto'" ;;
  esac
done

echo
echo "  Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ]
