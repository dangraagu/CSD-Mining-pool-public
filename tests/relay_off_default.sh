#!/usr/bin/env bash
# tests/relay_off_default.sh — the bundled relay (csd-relay-node) is OFF by
# default, and a relay that is already running is STOPPED.
#
# WHY: mining does not need the relay, and it keeps asking an explorer address that
# now answers with a web page instead of chain data: up to about 3 GB of downloads
# per day and machine.
#
# HOW: the real mine-auto.sh and hiveos/h-run.sh, with real processes. Every case
# runs on its own sandbox copies in which the process names are replaced by names
# that are unique to this run. A real relay or miner on the machine that runs the
# tests is therefore never touched. The relay, the miner and the network (curl)
# are stand-ins, so nothing leaves the machine.
#
# Linux only (needs /proc). For the Windows launcher see relay_off_default_bat.sh.
#
# Run:   bash tests/relay_off_default.sh
# Exit:  0 = all pass, 1 = at least one failure
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo
echo "=== relay off by default, running relay stopped (mine-auto.sh + h-run.sh) ==="
echo

if [ "$(uname -s)" != "Linux" ] || [ ! -r /proc/self/stat ]; then
  echo "  [SKIP] needs Linux with /proc"
  exit 0
fi

SB="$(mktemp -d)" || exit 1
RUN=$(( $$ % 1000 ))
cleanup() {
  # Only names that this run made up (csdrelay-<5 digits> and so on). Newest first:
  # once a parent is dead, `pkill -P` no longer finds what its child had started.
  local p
  for p in $(pgrep -f "csd(relay|miner|pool|side)-$(printf '%03d' "$RUN")[0-9][0-9]" | sort -rn); do
    pkill -9 -P "$p" 2>/dev/null
    kill -9 "$p" 2>/dev/null
  done
  rm -rf "$SB"
}
trap cleanup EXIT

ok()  { echo "  [PASS] $1"; }
bad() { echo "  [FAIL] $1"; echo "         $2"; }

# Is this PID a live process? A zombie is not.
running() {
  local s
  { read -r _ _ s _ < "/proc/$1/stat"; } 2>/dev/null && [ "$s" != "Z" ]
}
# until_ok <tenths of a second> <command...> — poll until the command succeeds. The
# waits are long, for a busy machine; they end as soon as the condition holds.
until_ok() {
  local n="$1"; shift
  while [ "$n" -gt 0 ]; do "$@" && return 0; sleep 0.1; n=$((n - 1)); done
  "$@"
}
not() { ! "$@"; }

# ── stand-ins ────────────────────────────────────────────────────────────────
# `#!/bin/bash` on purpose (not env): then the kernel names the process after the
# file, exactly as it does for the real binaries.
cat > "$SB/relay" <<'EOF'
#!/bin/bash
if [ "${1:-}" = "wallet" ]; then echo stand-in > "${!#}"; exit 0; fi
[ -e "$CASE_DIR/STUBBORN" ] && trap '' TERM
echo "$$ $*" >> "$CASE_DIR/relay-starts"
while :; do sleep 0.2; done
EOF
cat > "$SB/miner" <<'EOF'
#!/bin/bash
case "${1:-}" in
  --version) echo "csd-gpu-miner 0.2.4"; exit 0 ;;
  check-update|verify-file|devices) exit 2 ;;   # like a build without these commands
esac
echo "$$ $*" >> "$CASE_DIR/miner-starts"
while :; do sleep 0.2; done
EOF
mkdir -p "$SB/shims"
cat > "$SB/shims/curl" <<'EOF'
#!/bin/bash
# Serves $CASE_DIR/release/<asset>; fails like curl when the case is offline.
out=""; url=""
while [ $# -gt 0 ]; do
  case "$1" in -o) out="$2"; shift ;; https://*) url="$1" ;; esac
  shift
done
f="${url##*/}"
echo "$f" >> "$CASE_DIR/fetched"
if [ -s "$CASE_DIR/orphan.pid" ] \
   && { read -r _ _ s _ < "/proc/$(cat "$CASE_DIR/orphan.pid")/stat"; } 2>/dev/null \
   && [ "$s" != "Z" ]; then
  echo "$f" >> "$CASE_DIR/orphan-alive-at-fetch"
fi
[ -e "$CASE_DIR/OFFLINE" ] && exit 6
[ -f "$CASE_DIR/release/$f" ] || exit 22
if [ -n "$out" ]; then cp "$CASE_DIR/release/$f" "$out"; else cat "$CASE_DIR/release/$f"; fi
EOF
chmod +x "$SB/relay" "$SB/miner" "$SB/shims/curl"

# new_case <number 0-99> <tag> — own directory, own process names, own script copies.
new_case() {
  local id; id="$(printf '%03d%02d' "$RUN" "$1")"
  C="$SB/$2"
  RELAY="csdrelay-$id"          # 14 characters, the same length as csd-relay-node
  MINER="csdminer-$id"
  PMINER="csdpool-$id-linux"
  SIDE="csdside-$id"
  export CASE_DIR="$C" PATH="$SB/shims:$PATH" HOME="$C/home"
  unset CSD_RELAY CSD_NO_RELAY XDG_DATA_HOME XDG_CONFIG_HOME CHECK_MIN CSD_GPU_IDS
  DATA="$HOME/.local/share/csd-pool-miner"
  mkdir -p "$DATA" "$HOME/.config/csd-pool-miner" "$C/hive" "$C/release" "$C/old"
  echo 1111111111111111111111111111111111111111 > "$HOME/.config/csd-pool-miner/address.txt"

  render "$REPO_ROOT/mine-auto.sh"           "$C/mine-auto.sh"
  render "$REPO_ROOT/hiveos/h-run.sh"        "$C/hive/h-run.sh"
  render "$REPO_ROOT/hiveos/h-manifest.conf" "$C/hive/h-manifest.conf"

  # What HiveOS + h-config.sh leave behind before h-run.sh starts.
  cp "$SB/miner" "$C/hive/$MINER"
  cp "$SB/relay" "$C/hive/$RELAY"
  echo cpu > "$C/hive/.installed-variant"
  echo 'address = "1111111111111111111111111111111111111111"' > "$C/hive/config.toml"
  echo '--backend cpu' > "$C/hive/extra-flags"

  # A complete release, relay included: if a script asks for it, it gets it.
  echo 0.2.4 > "$C/release/latest-version.txt"
  cp "$SB/miner" "$C/release/$PMINER-cpu"
  cp "$SB/relay" "$C/release/$RELAY"
  ( cd "$C/release" && sha256sum "$PMINER-cpu" "$RELAY" > SHA256SUMS )
}
render() {
  sed -e "s/csd-relay-node/$RELAY/g" -e "s/csd-gpu-miner/$MINER/g" \
      -e "s/csd-pool-miner-linux/$PMINER/g" -e "s/csd-hive-update-sidecar/$SIDE/g" \
      -e "s#/hive/miners/custom/csdpool#$C/hive#g" -e "s#/var/log/miner/csdpool#$C/log#g" \
      -e "s#/var/lib/csd-relay#$C/varlib#g" "$1" > "$2"
  chmod +x "$2"
}
relay_logged() { grep -q "^$1 " "$C/relay-starts" 2>/dev/null; }
# A relay that an earlier start left behind: nobody's child any more.
start_orphan() {
  cp "$SB/relay" "$C/old/$RELAY"
  ORPHAN="$( "$C/old/$RELAY" node --rpc 127.0.0.1:18645 >/dev/null 2>&1 & echo $! )"
  echo "$ORPHAN" > "$C/orphan.pid"
  until_ok 300 relay_logged "$ORPHAN" || { bad "$1" "test setup: stand-in relay did not start"; exit; }
}
# Number of relays started by a script (the orphan does not count).
relay_starts() { grep -vc "^${ORPHAN:-none} " "$C/relay-starts" 2>/dev/null; }
# PID of the first of them, and: was it started the way the real relay wants it?
own_relay() { grep -v "^${ORPHAN:-none} " "$C/relay-starts" 2>/dev/null | head -1 | cut -d' ' -f1; }
own_relay_started() {
  local p; p="$(own_relay)"
  [ -n "$p" ] && grep -q "^$p node --rpc 127.0.0.1:18645 --datadir " "$C/relay-starts"
}

# ── F: the functions, in both scripts ────────────────────────────────────────
# with_functions <script> <code> — source the script's functions, then run code
# under `set -e`, as in mine-auto.sh.
with_functions() {
  ( cd "$(dirname "$1")" && CSD_SOURCE_ONLY=1 bash -c '
      . "$1" cpu >/dev/null 2>&1
      set -e
      eval "$2"
    ' "$1" "$1" "$2" ) 2>&1
}

function_cases() {   # <first case number> <label> <script path inside the case dir>
  local base="$1" label="$2" script="$3" out t0 other longer

  new_case "$base" "$label-enabled"
  out="$(with_functions "$C/$script" '
    t() { if relay_enabled; then printf "on "; else printf "off "; fi; }
    t; CSD_RELAY=0; t; CSD_RELAY=1; t; CSD_NO_RELAY=1; t; CSD_RELAY=; t; CSD_NO_RELAY=; t')"
  if [ "$out" = "off off on off off off " ]; then
    ok "$label F1: off unless CSD_RELAY=1, and CSD_NO_RELAY=1 always wins"
  else
    bad "$label F1: on/off rules" "wanted 'off off on off off off', got '$out'"
  fi

  new_case "$((base + 1))" "$label-stop"
  start_orphan "$label F2"
  tail -f "$C/old/$RELAY" >/dev/null 2>&1 & other=$!        # only MENTIONS the name
  cp "$SB/relay" "$C/old/${RELAY}x"
  "$C/old/${RELAY}x" >/dev/null 2>&1 & longer=$!            # a longer name
  sleep 0.2
  out="$(with_functions "$C/$script" 'stop_relay; echo AFTER')"
  if ! running "$ORPHAN" && grep -q "stopped.*$ORPHAN" <<< "$out" && grep -q AFTER <<< "$out"; then
    ok "$label F2: a running relay is stopped, and the message names its PID"
  else
    bad "$label F2: stop a running relay" "alive=$(running "$ORPHAN" && echo yes || echo no) out=[$out]"
  fi
  if running "$other" && running "$longer"; then
    ok "$label F3: only the exact process name is stopped (a log viewer and a longer name live on)"
  else
    bad "$label F3: exact name" "log viewer alive=$(running "$other" && echo yes || echo no), longer name alive=$(running "$longer" && echo yes || echo no)"
  fi
  kill "$other" "$longer" 2>/dev/null; wait "$other" "$longer" 2>/dev/null
  out="$(with_functions "$C/$script" 'stop_relay; echo AFTER')"
  if [ "$out" = "AFTER" ]; then ok "$label F4: silent when no relay is running"
  else bad "$label F4: nothing to stop" "out=[$out]"; fi

  new_case "$((base + 2))" "$label-stubborn"
  touch "$C/STUBBORN"; start_orphan "$label F5"
  # On a busy machine every pause takes longer. The wait must follow the clock, or
  # the miner would start late.
  t0=$SECONDS; out="$(with_functions "$C/$script" 'sleep() { command sleep 0.6; }; stop_relay; echo AFTER')"
  if ! running "$ORPHAN" && [ $((SECONDS - t0)) -le 10 ] && grep -q AFTER <<< "$out"; then
    ok "$label F5: a relay that ignores the stop signal is killed within 10 s, also on a slow machine"
  else
    bad "$label F5: stubborn relay" "alive=$(running "$ORPHAN" && echo yes || echo no) after $((SECONDS - t0)) s, out=[$out]"
  fi

  # Like a relay that belongs to another user: every kill is refused.
  new_case "$((base + 3))" "$label-refused"
  start_orphan "$label F6"
  t0=$SECONDS; out="$(with_functions "$C/$script" 'kill() { return 1; }; stop_relay; echo AFTER')"
  if [ $((SECONDS - t0)) -le 10 ] && grep -q "sudo pkill -x $RELAY" <<< "$out" \
     && grep -q AFTER <<< "$out" && ! grep -q "stopped" <<< "$out"; then
    ok "$label F6: a relay it may not stop gives a clear message, and the script goes on"
  else
    bad "$label F6: refused" "after $((SECONDS - t0)) s, out=[$out]"
  fi

  # In a container without an init process, a stopped relay stays as a zombie.
  new_case "$((base + 4))" "$label-zombie"
  bash -c '"$1" node >/dev/null 2>&1 & echo $! > "$2"; exec sleep 20' _ "$C/hive/$RELAY" "$C/z.pid" & other=$!
  until_ok 300 test -s "$C/relay-starts"; kill -9 "$(cat "$C/z.pid")"; until_ok 300 not running "$(cat "$C/z.pid")"
  if [ ! -e "/proc/$(cat "$C/z.pid")" ]; then bad "$label F7" "test setup: no zombie"; fi
  t0=$SECONDS; out="$(with_functions "$C/$script" 'stop_relay; echo AFTER')"
  if [ "$out" = "AFTER" ] && [ $((SECONDS - t0)) -le 4 ]; then
    ok "$label F7: a zombie does not count as a running relay"
  else
    bad "$label F7: zombie" "after $((SECONDS - t0)) s, out=[$out]"
  fi
  kill "$other" 2>/dev/null; wait "$other" 2>/dev/null
}

# POSIX promises whole seconds only. On such a system a failing `sleep` must neither end
# the launcher (`set -e`) nor turn the wait into a busy loop.
whole_seconds_case() {   # <case number> <label> <script path inside the case dir>
  local out
  new_case "$1" "$2-whole-seconds"
  touch "$C/STUBBORN"; start_orphan "$2 F8"
  out="$(with_functions "$C/$3" '
    sleep() {
      echo "$1" >> "$CASE_DIR/sleeps"
      case "$1" in *[!0-9]*) echo "sleep: invalid number" >&2; return 1 ;; esac
      command sleep "$1"
    }
    stop_relay; echo AFTER')"
  if ! running "$ORPHAN" && grep -q AFTER <<< "$out" && ! grep -q "invalid number" <<< "$out" \
     && [ "$(wc -l < "$C/sleeps")" -le 20 ]; then      # five rounds of one second, not hundreds
    ok "$2 F8: also where sleep takes whole seconds only, the relay is stopped and the script goes on"
  else
    bad "$2 F8: sleep with whole seconds only" "alive=$(running "$ORPHAN" && echo yes || echo no), $(wc -l < "$C/sleeps") calls to sleep, out=[$(head -c 300 <<< "$out")]"
  fi
}

# ── M: the whole mine-auto.sh ────────────────────────────────────────────────
start_launcher() {   # [VAR=value ...]
  env LIVE_SEC=1 "$@" bash "$C/mine-auto.sh" cpu > "$C/out" 2>&1 &
  LAUNCHER=$!
  # Its command line carries none of the made-up names, so cleanup() cannot find
  # it. Each case therefore stops its own launcher, also when the case ends early.
  trap 'kill -9 "$LAUNCHER" 2>/dev/null' EXIT
}

m_offline() {
  new_case 60 M-offline; start_orphan M1; touch "$C/OFFLINE"
  start_launcher
  if until_ok 300 not running "$ORPHAN" && running "$LAUNCHER"; then
    ok "M1 mine-auto.sh without network: the old relay is stopped, the launcher lives on"
  else
    bad "M1 mine-auto.sh without network" "relay alive=$(running "$ORPHAN" && echo yes || echo no), launcher alive=$(running "$LAUNCHER" && echo yes || echo no); $(tail -n 5 "$C/out")"
  fi
}
m_early_end() {
  new_case 65 M-early; start_orphan M9
  echo not-an-address > "$HOME/.config/csd-pool-miner/address.txt"
  start_launcher
  if until_ok 300 not running "$LAUNCHER" && grep -q "not a valid addr20" "$C/out" && ! running "$ORPHAN"; then
    ok "M9 mine-auto.sh that ends early (no valid address): the old relay is stopped all the same"
  else
    bad "M9 mine-auto.sh that ends early" "relay alive=$(running "$ORPHAN" && echo yes || echo no), launcher alive=$(running "$LAUNCHER" && echo yes || echo no); $(tail -n 3 "$C/out")"
  fi
}
m_default() {
  new_case 61 M-default; start_orphan M2
  cp "$SB/relay" "$DATA/$RELAY"            # an earlier version left the relay on disk
  start_launcher
  until_ok 300 test -s "$C/miner-starts"; sleep 1
  if [ -s "$C/miner-starts" ] && ! running "$ORPHAN" && [ ! -e "$C/orphan-alive-at-fetch" ]; then
    ok "M2 mine-auto.sh default: the old relay is stopped before any network call, and the miner starts"
  else
    bad "M2 mine-auto.sh default" "miner=$(cat "$C/miner-starts" 2>&1), relay alive=$(running "$ORPHAN" && echo yes || echo no), alive at fetch=$(cat "$C/orphan-alive-at-fetch" 2>/dev/null | head -1)"
  fi
  if [ "$(relay_starts)" = "0" ] && [ ! -e "$HOME/.local/share/csd-relay" ]; then
    ok "M3 mine-auto.sh default: no relay is started, although the file is on disk"
  else
    bad "M3 mine-auto.sh default starts no relay" "starts: $(cat "$C/relay-starts")"
  fi
}
m_fresh() {
  new_case 62 M-fresh
  start_launcher
  until_ok 300 test -s "$C/miner-starts"; sleep 1
  if [ -s "$C/miner-starts" ] && ! grep -qx "$RELAY" "$C/fetched" && [ ! -e "$DATA/$RELAY" ] && [ ! -e "$C/relay-starts" ]; then
    ok "M4 mine-auto.sh default: the relay is not downloaded"
  else
    bad "M4 mine-auto.sh default downloads no relay" "fetched: $(tr '\n' ' ' < "$C/fetched")"
  fi
  if grep -q "relay: off" "$C/out"; then ok "M5 mine-auto.sh default: says that the relay is off"
  else bad "M5 says the relay is off" "$(grep -i relay "$C/out")"; fi
}
m_optin() {
  new_case 63 M-optin; start_orphan M6
  start_launcher CSD_RELAY=1
  until_ok 300 test -s "$C/miner-starts"; until_ok 300 own_relay_started
  local pid; pid="$(own_relay)"
  if [ -s "$C/miner-starts" ] && own_relay_started && running "$pid" && ! grep -q "relay: stopped" "$C/out"; then
    ok "M6 mine-auto.sh with CSD_RELAY=1: the relay is downloaded and runs, and so does the miner"
  else
    bad "M6 mine-auto.sh with CSD_RELAY=1" "$(grep -i relay "$C/out")"
  fi
  kill "$LAUNCHER"
  if [ -n "$pid" ] && until_ok 300 not running "$pid"; then ok "M7 mine-auto.sh with CSD_RELAY=1: the relay stops with the launcher"
  else bad "M7 the relay stops with the launcher" "relay ${pid:-never started}"; fi
}
m_optout_wins() {
  new_case 64 M-optout; start_orphan M8
  start_launcher CSD_RELAY=1 CSD_NO_RELAY=1
  until_ok 300 test -s "$C/miner-starts"; sleep 1
  if [ -s "$C/miner-starts" ] && ! running "$ORPHAN" && [ "$(relay_starts)" = "0" ] && ! grep -qx "$RELAY" "$C/fetched"; then
    ok "M8 mine-auto.sh with CSD_NO_RELAY=1: off and stopped, also together with CSD_RELAY=1"
  else
    bad "M8 mine-auto.sh with CSD_NO_RELAY=1" "relay alive=$(running "$ORPHAN" && echo yes || echo no); fetched: $(tr '\n' ' ' < "$C/fetched")"
  fi
}

# ── H: the whole h-run.sh, up to and including the exec of the miner ─────────
start_hive() { "$C/hive/h-run.sh" > "$C/out" 2>&1 & }

h_default() {
  new_case 70 H-default; start_orphan H1
  start_hive
  until_ok 300 test -s "$C/miner-starts"; sleep 1
  if [ -s "$C/miner-starts" ] && ! running "$ORPHAN" && [ -s "$C/fetched" ] && [ ! -e "$C/orphan-alive-at-fetch" ]; then
    ok "H1 h-run.sh default: the old relay is stopped before any network call, and the miner starts"
  else
    bad "H1 h-run.sh default" "miner=$(cat "$C/miner-starts" 2>&1), relay alive=$(running "$ORPHAN" && echo yes || echo no), alive at fetch=$(head -1 "$C/orphan-alive-at-fetch" 2>/dev/null)"
  fi
  if [ "$(relay_starts)" = "0" ] && [ ! -e "$C/varlib" ]; then
    ok "H2 h-run.sh default: the bundled relay is not started and gets no data folder"
  else
    bad "H2 h-run.sh default starts no relay" "starts: $(cat "$C/relay-starts"); data folder: $(ls -d "$C/varlib" 2>/dev/null)"
  fi
  if grep -q "relay: off" "$C/log/csdpool.log"; then ok "H3 h-run.sh default: the log says that the relay is off"
  else bad "H3 the log says that the relay is off" "$(grep -i relay "$C/log/csdpool.log")"; fi
}
h_optin() {
  new_case 71 H-optin; start_orphan H4
  sed -i 's/^#CSD_RELAY=1$/CSD_RELAY=1/' "$C/hive/h-manifest.conf"    # what docs/HIVEOS.md says to do
  start_hive
  until_ok 300 test -s "$C/miner-starts"; until_ok 300 own_relay_started
  if [ -s "$C/miner-starts" ] && own_relay_started && ! grep -q "relay: stopped" "$C/out"; then
    ok "H4 h-run.sh with the '#' in front of CSD_RELAY=1 in h-manifest.conf removed: the relay runs, and so does the miner"
  else
    bad "H4 h-run.sh with CSD_RELAY=1" "$(grep -i relay "$C/out")"
  fi
}
h_optout_wins() {
  new_case 72 H-optout; start_orphan H5
  printf 'CSD_RELAY=1\nCSD_NO_RELAY=1\n' >> "$C/hive/h-manifest.conf"
  start_hive
  until_ok 300 test -s "$C/miner-starts"; sleep 1
  if [ -s "$C/miner-starts" ] && ! running "$ORPHAN" && [ "$(relay_starts)" = "0" ]; then
    ok "H5 h-run.sh with CSD_NO_RELAY=1: off and stopped, also together with CSD_RELAY=1"
  else
    bad "H5 h-run.sh with CSD_NO_RELAY=1" "relay alive=$(running "$ORPHAN" && echo yes || echo no), starts: $(cat "$C/relay-starts")"
  fi
}

# Every case has its own directory and process names, so they can run side by side.
WAIT=()
run() { ( "$@" ) > "$SB/out.$1.${2:-}" 2>&1 & WAIT+=($!); FILES+=("$SB/out.$1.${2:-}"); }
FILES=()
run function_cases 10 mine-auto.sh mine-auto.sh
run function_cases 30 h-run.sh hive/h-run.sh
run whole_seconds_case 20 mine-auto.sh mine-auto.sh
run whole_seconds_case 40 h-run.sh hive/h-run.sh
for c in m_offline m_early_end m_default m_fresh m_optin m_optout_wins h_default h_optin h_optout_wins; do run "$c"; done
wait "${WAIT[@]}"
cat "${FILES[@]}" > "$SB/all"
cat "$SB/all"

PASS="$(grep -c '\[PASS\]' "$SB/all")"; FAIL="$(grep -c '\[FAIL\]' "$SB/all")"
echo
echo "  Passed: $PASS  Failed: $FAIL"
# 8 function results per script, 9 for mine-auto.sh, 5 for h-run.sh. A case that
# dies half-way must not look like a pass.
if [ "$FAIL" -ne 0 ] || [ "$PASS" -ne 30 ]; then
  [ "$FAIL" -eq 0 ] && echo "  [FAIL] expected 30 results, got $PASS: a case stopped early"
  exit 1
fi
