#!/usr/bin/env bash
# tests/relay_off_default_bat.sh — the relay is OFF by default and a running one
# is STOPPED, also in the Windows launcher. REAL cmd.exe, real processes.
#
# HOW: the two relay blocks are cut out of mine-auto.bat byte for byte (the switch
# with the stop at startup, and the :start_miners subroutine) and run in a small
# harness that only sets the variables they read. The relay and the miner are
# stand-ins with names that are unique to this run, so a real relay or miner on
# this machine is never touched. They end by themselves after a minute.
#
# Every case runs twice: with CRLF line ends (a Windows checkout) and with LF only
# (the file as the release and raw.githubusercontent.com publish it). Both in code
# page 65001: with LF only, cmd.exe then loses its place in a file that has other
# characters than plain ASCII, and starts reading in the middle of a line. The same
# happens on Chinese Windows (936). mine-auto.bat must therefore be plain ASCII.
#
# For mine-auto.sh and HiveOS see relay_off_default.sh.
#
# Run:   bash tests/relay_off_default_bat.sh      (KEEP=1 leaves the work folder)
# Exit:  0 = all pass (or skipped: not Windows), 1 = at least one failure
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 1
BAT="$REPO_ROOT/mine-auto.bat"
ok()   { echo "  [PASS] $1"; }
fail() { echo "  [FAIL] $1"; echo "         $2"; }

echo
echo "=== mine-auto.bat: relay off by default, running relay stopped (REAL cmd.exe) ==="
echo

# This one needs no Windows, so CI on Linux checks it too.
if LC_ALL=C grep -n '[^[:print:][:space:]]' "$BAT"; then
  fail "B0 mine-auto.bat is plain ASCII" "the lines above have other characters"
  B0=1
else
  ok "B0 mine-auto.bat is plain ASCII"
  B0=0
fi

CMD_EXE=""
for c in "${COMSPEC:-}" "/c/Windows/System32/cmd.exe" "$(command -v cmd.exe 2>/dev/null)"; do
  if [ -n "${c:-}" ] && [ -x "$c" ]; then CMD_EXE="$c"; break; fi
done
if [ -z "$CMD_EXE" ] || ! command -v cygpath >/dev/null 2>&1; then
  echo "  [SKIP] cmd.exe and/or cygpath not found — the other tests require Windows." >&2
  exit "$B0"
fi

SANDBOX="$(mktemp -d)" || exit 1
stop_standins() {   # only the names that this run made up
  local n
  for n in "$@"; do taskkill //F //IM "$n" >/dev/null 2>&1; done
  return 0
}
cleanup() {
  stop_standins "csdrelay-$$c.exe" "csdrelay-$$l.exe" "csdminer-$$c.exe" "csdminer-$$l.exe"
  "$CMD_EXE" //c "chcp $OLD_CODE_PAGE" >/dev/null 2>&1
  if [ -n "${KEEP:-}" ]; then echo "  (work folder: $SANDBOX)"; return 0; fi
  sleep 0.5
  rm -rf "${SANDBOX:?}"
}
OLD_CODE_PAGE="$("$CMD_EXE" //c chcp | tr -dc '0-9')"   # the console may be shared
trap cleanup EXIT

# ── stand-in program: writes "<pid> <arguments>" beside itself, then waits ───
STANDIN="$SANDBOX/standin.exe"
powershell -NoProfile -Command "
  Add-Type -OutputType WindowsApplication -OutputAssembly '$(cygpath -w "$STANDIN")' -TypeDefinition '
    using System; using System.IO; using System.Threading; using System.Diagnostics;
    class P { static void Main(string[] a) {
      Process me = Process.GetCurrentProcess();
      File.AppendAllText(me.MainModule.FileName + \".starts\", me.Id + \" \" + String.Join(\" \", a) + \"\\r\\n\");
      Thread.Sleep(60000);
    } }'" >/dev/null 2>&1
if [ ! -s "$STANDIN" ]; then
  fail "test setup" "could not build the stand-in program with Add-Type"
  exit 1
fi

# The waits are long, for a busy machine. They end as soon as the condition holds.
running() { tasklist //FI "IMAGENAME eq $1" 2>/dev/null | grep -qi "$1"; }
until_ok() { local n="$1"; shift; while [ "$n" -gt 0 ]; do "$@" && return 0; sleep 0.2; n=$((n - 1)); done; "$@"; }
not() { ! "$@"; }
# The command line of a running program, from the process list. The relay is started with
# /LOW: on a busy machine it can wait for most of a minute before it gets to write
# anything itself, but it is listed at once.
cmdline_of() {
  powershell -NoProfile -Command "(Get-CimInstance Win32_Process -Filter \"Name='$1'\").CommandLine" 2>/dev/null | tr -d '\r' | tr -s ' '
}

# ── the real blocks ──────────────────────────────────────────────────────────
SWITCH="$SANDBOX/switch.block"; START="$SANDBOX/start.block"
tr -d '\r' < "$BAT" | sed -n '/^REM -- Relay: off by default/,/^REM -- end SP2 constants/p' | sed '$d' > "$SWITCH"
tr -d '\r' < "$BAT" | sed -n '/^:start_miners/,/^goto :eof/p' > "$START"
if [ ! -s "$SWITCH" ] || [ ! -s "$START" ]; then
  fail "extract" "no 'Relay: off by default' block before the end of the SP2 constants, or no :start_miners subroutine"
  exit 1
fi

# run_case <dir> <crlf|lf> <what: startup|start_miners> <set-lines...>
run_case() {
  local dir="$1" eol="$2" what="$3"; shift 3
  local bat="$dir/harness.bat" line
  {
    echo '@echo off'
    echo 'chcp 65001 >nul'
    echo 'setlocal EnableExtensions EnableDelayedExpansion'
    echo 'set "CSD_RELAY="'
    echo 'set "CSD_NO_RELAY="'
    for line in "$@"; do echo "$line"; done
    echo "set \"DIR=$(cygpath -w "$dir")\""
    echo "set \"EXE=$MINER_EXE\""
    echo 'set "BIN=%DIR%\%EXE%"'
    echo "set \"RELAY_EXE=$RELAY_EXE\""
    echo 'set "RELAY_BIN=%DIR%\%RELAY_EXE%"'
    echo 'set "RELAY_DATADIR=%DIR%\relay-data"'
    echo 'set "RELAY_WALLET=%RELAY_DATADIR%\wallet.json"'
    echo 'set "RELAY_BLACKLIST=%DIR%\relay-blacklist.txt"'
    echo 'set "RELAY_LOG=%DIR%\relay.log"'
    echo 'set "RELAY_PUSH_PEERS=%RELAY_DATADIR%\push-peers.txt"'
    echo 'set "ADDR=1111111111111111111111111111111111111111"'
    echo 'set "DEVLIST=0"'
    echo 'set "GPU_ARG="'
    echo 'set "INSTALLED=0.2.4"'
    cat "$SWITCH"
    if [ "$what" = "start_miners" ]; then echo 'call :start_miners'; fi
    echo 'echo REACHED_END'
    echo 'exit /b 0'
    cat "$START"
  } > "$bat"
  if [ "$eol" = "crlf" ]; then sed -i 's/$/\r/' "$bat"; fi
  "$CMD_EXE" //c "$(cygpath -w "$bat")" </dev/null > "$dir/out" 2>&1
}

new_case() {   # new_case <name> — fresh directory with both programs on disk
  stop_standins "$RELAY_EXE" "$MINER_EXE"
  until_ok 100 not running "$RELAY_EXE"; until_ok 100 not running "$MINER_EXE"
  C="$SANDBOX/$1"; mkdir -p "$C" "$C/old"
  cp "$STANDIN" "$C/$RELAY_EXE"; cp "$STANDIN" "$C/$MINER_EXE"; cp "$STANDIN" "$C/old/$RELAY_EXE"
}
old_relay() {  # the relay that an earlier launcher left running
  "$C/old/$RELAY_EXE" node >/dev/null 2>&1 &
  disown
  until_ok 100 test -s "$C/old/$RELAY_EXE.starts" || fail "$1" "test setup: the old relay did not start"
}

cases() {   # cases <crlf|lf> — own program names, so both can run side by side
  local eol="$1"
  RELAY_EXE="csdrelay-$$${eol:0:1}.exe"
  MINER_EXE="csdminer-$$${eol:0:1}.exe"

  new_case "startup-$eol"; old_relay "B1"
  run_case "$C" "$eol" startup
  if until_ok 100 not running "$RELAY_EXE" && grep -q "relay: stopped" "$C/out" && grep -q REACHED_END "$C/out"; then
    ok "B1 ($eol) startup: the old relay is stopped, and it says so"
  else
    fail "B1 ($eol) startup stops the old relay" "running=$(running "$RELAY_EXE" && echo yes || echo no) out=[$(tr -d '\r' < "$C/out" | tail -5)]"
  fi

  run_case "$C" "$eol" startup
  if ! grep -q "relay: stopped" "$C/out" && ! grep -qi "error" "$C/out" && grep -q REACHED_END "$C/out"; then
    ok "B2 ($eol) startup: silent when no relay is running"
  else
    fail "B2 ($eol) nothing to stop" "out=[$(tr -d '\r' < "$C/out" | tail -5)]"
  fi

  new_case "default-$eol"; old_relay "B3"
  run_case "$C" "$eol" start_miners
  until_ok 100 test -s "$C/$MINER_EXE.starts"; sleep 0.5
  if [ -s "$C/$MINER_EXE.starts" ] && [ ! -e "$C/$RELAY_EXE.starts" ] && until_ok 25 not running "$RELAY_EXE" && [ ! -e "$C/relay-data" ]; then
    ok "B3 ($eol) default: the miner starts, the relay on disk does not, and the old one is gone"
  else
    fail "B3 ($eol) default" "miner=[$(cat "$C/$MINER_EXE.starts" 2>&1)] relay=[$(cat "$C/$RELAY_EXE.starts" 2>/dev/null)] running=$(running "$RELAY_EXE" && echo yes || echo no)"
  fi

  new_case "optin-$eol"
  run_case "$C" "$eol" start_miners 'set "CSD_RELAY=1"'
  until_ok 100 test -s "$C/$MINER_EXE.starts"; until_ok 25 running "$RELAY_EXE"
  if [ -s "$C/$MINER_EXE.starts" ] && grep -q ' node --rpc 127.0.0.1:18645 ' <<< "$(cmdline_of "$RELAY_EXE")"; then
    ok "B4 ($eol) CSD_RELAY=1: the relay runs, and so does the miner"
  else
    fail "B4 ($eol) CSD_RELAY=1" "miner=[$(cat "$C/$MINER_EXE.starts" 2>&1)] out=[$(tr -d '\r' < "$C/out" | tail -5)]"
  fi

  new_case "optout-$eol"; old_relay "B5"
  run_case "$C" "$eol" start_miners 'set "CSD_RELAY=1"' 'set "CSD_NO_RELAY=1"'
  until_ok 100 test -s "$C/$MINER_EXE.starts"; sleep 0.5
  if [ -s "$C/$MINER_EXE.starts" ] && [ ! -e "$C/$RELAY_EXE.starts" ] && until_ok 25 not running "$RELAY_EXE"; then
    ok "B5 ($eol) CSD_NO_RELAY=1: off and stopped, also together with CSD_RELAY=1"
  else
    fail "B5 ($eol) CSD_NO_RELAY=1" "relay=[$(cat "$C/$RELAY_EXE.starts" 2>/dev/null)] running=$(running "$RELAY_EXE" && echo yes || echo no)"
  fi
}
( cases crlf ) > "$SANDBOX/crlf.out" 2>&1 &
( cases lf ) > "$SANDBOX/lf.out" 2>&1 &
wait
cat "$SANDBOX/crlf.out" "$SANDBOX/lf.out" > "$SANDBOX/results"
cat "$SANDBOX/results"

PASS="$(grep -c '\[PASS\]' "$SANDBOX/results")"; FAIL="$(grep -c '\[FAIL\]' "$SANDBOX/results")"
echo
echo "  Passed: $PASS  Failed: $FAIL"
# 5 results per kind of line end. A case that dies half-way must not look like a pass.
if [ "$B0" -ne 0 ] || [ "$FAIL" -ne 0 ] || [ "$PASS" -ne 10 ]; then
  [ "$FAIL" -eq 0 ] && echo "  [FAIL] expected 10 results, got $PASS: a case stopped early"
  exit 1
fi
