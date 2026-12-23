#!/usr/bin/env bash
# tests/launcher_start_offline.sh — mine-auto.sh starts while GitHub does not answer.
#
# WHY: mine-auto.sh asks GitHub for the latest version before it starts the first miner.
# Without an answer it said nothing, started nothing, and asked again after 15 minutes.
# That happens when a machine starts faster than its network after a power cut. It can also
# happen right after the script has replaced itself, and v0.2.5 is the first release in
# which rigs do that in the field: the old script stops the miners, and the new one asks
# GitHub first.
#
# The whole script runs here, with its normal times. Only its clock is fast: "sleep" moves
# a clock in a file, and "date +%s" reads it. No network: "curl" serves a local folder, and
# fails as long as the case says so. The miner is a stand-in that notes when it starts.
#
# The last cases are about a line that is open but silent. Then curl waits for ever, and
# wget for hours, unless they are told how long it may take.
#
# Run:   bash tests/launcher_start_offline.sh
# Exit:  0 = all pass, 1 = at least one failure
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 1
SRC="${SRC:-$REPO_ROOT/mine-auto.sh}"
PASS=0; FAIL=0
ok()   { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
fail() { echo "  [FAIL] $1" >&2; echo "         $2" >&2; FAIL=$((FAIL + 1)); }

SANDBOX="$(mktemp -d)" || exit 1
LAUNCHER=""
end_launcher() { [ -z "$LAUNCHER" ] || { kill -TERM -- "-$LAUNCHER" 2>/dev/null; wait "$LAUNCHER" 2>/dev/null; LAUNCHER=""; }; }
trap 'end_launcher; rm -rf "${SANDBOX:?}"' EXIT
REAL_SLEEP="$(command -v sleep)"; REAL_DATE="$(command -v date)"

mkdir -p "$SANDBOX/shims" "$SANDBOX/release"
cat > "$SANDBOX/shims/sleep" <<EOF
#!/usr/bin/env bash
echo \$(( \$(cat "\$CASE/clock") + \${1%%.*} )) > "\$CASE/clock.new" && mv "\$CASE/clock.new" "\$CASE/clock"
exec "$REAL_SLEEP" 0.02
EOF
cat > "$SANDBOX/shims/date" <<EOF
#!/usr/bin/env bash
[ "\${1:-}" = "+%s" ] && exec cat "\$CASE/clock"
exec "$REAL_DATE" "\$@"
EOF
cat > "$SANDBOX/shims/curl" <<'EOF'
#!/usr/bin/env bash
out=""; url=""
limit=""
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift ;; -m|--max-time) limit="$2"; shift ;; https://*) url="$1" ;; esac; shift; done
name="${url##*/}"
if [ "$name" = latest-version.txt ]; then
  cat "$CASE/clock" >> "$CASE/asked"
  if [ "${NEVER_ANSWERS:-0}" = 1 ]; then [ -n "$limit" ] && exit 28; exec "$REAL_SLEEP" 30; fi
  n=$(wc -l < "$CASE/asked")
  if [ "$n" -ge "$SILENT_FROM" ] && [ "$n" -le "$SILENT_TO" ]; then exit 6; fi
fi
[ -f "$SANDBOX/release/$name" ] || exit 22
if [ -n "$out" ]; then cp "$SANDBOX/release/$name" "$out"; else cat "$SANDBOX/release/$name"; fi
EOF
cat > "$SANDBOX/release/csd-pool-miner-linux-cpu" <<EOF
#!/usr/bin/env bash
case "\${1:-}" in
  --version) echo "csd-gpu-miner 9.9.9"; exit 0 ;;
  check-update|verify-file) exit 1 ;;
  devices) exit 0 ;;
esac
cat "\$CASE/clock" >> "\$CASE/mined"
while :; do "$REAL_SLEEP" 0.2; done
EOF
printf '#!/usr/bin/env bash\nexit 1\n' > "$SANDBOX/shims/pkill"      # never touch a miner outside this test
chmod +x "$SANDBOX"/shims/* "$SANDBOX/release/csd-pool-miner-linux-cpu"
echo 9.9.9 > "$SANDBOX/release/latest-version.txt"
cp "$SRC" "$SANDBOX/release/mine-auto.sh"
( cd "$SANDBOX/release" && sha256sum csd-pool-miner-linux-cpu mine-auto.sh > SHA256SUMS )

# run_case <name> <GitHub is silent from question> <to question> <until this time on the clock> [at most so many real seconds]
run_case() {
  local end=$((SECONDS + ${5:-60}))
  export SANDBOX REAL_SLEEP CASE="$SANDBOX/$1" SILENT_FROM="$2" SILENT_TO="$3"
  mkdir -p "$CASE/home/.config/csd-pool-miner" "$CASE/bin"; cp "$SRC" "$CASE/bin/mine-auto.sh"
  echo 00112233445566778899aabbccddeeff00112233 > "$CASE/home/.config/csd-pool-miner/address.txt"
  echo 1000000 > "$CASE/clock"; : > "$CASE/asked"; : > "$CASE/mined"
  set -m
  env -u CHECK_MIN -u LIVE_SEC -u CSD_RELAY -u CSD_REEXEC_GEN -u CSD_ON_CRASH -u XDG_DATA_HOME -u XDG_CONFIG_HOME \
    HOME="$CASE/home" CSD_NO_RELAY=1 PATH="$SANDBOX/shims:$PATH" bash "$CASE/bin/mine-auto.sh" cpu > "$CASE/said" 2>&1 < /dev/null &
  LAUNCHER=$!; set +m
  while [ "$(cat "$CASE/clock")" -lt $((1000000 + $4)) ] && [ "$SECONDS" -lt "$end" ] && kill -0 "$LAUNCHER" 2>/dev/null; do "$REAL_SLEEP" 0.05; done
  end_launcher
}
at()      { sed -n "${2}p" "$CASE/$1" | awk '{print $1 - 1000000}'; }             # at <asked|mined> <number>
times()   { awk '{printf "%s%d", (NR > 1 ? ", " : ""), $1 - 1000000}' "$CASE/$1"; }
shortest() { awk 'NR > 1 {d = $1 - p; if (m == "" || d < m) m = d} {p = $1} END {print m + 0}' "$CASE/asked"; }

echo; echo "=== mine-auto.sh starts while GitHub does not answer ==="

# A. The first three questions get no answer, the fourth does.
run_case start 1 3 400
second="$(at asked 2)"; mined="$(at mined 1)"
if [ -n "$second" ] && [ "$second" -le 60 ]; then ok "A1 without an answer it asks again within a minute"
else fail "A1 without an answer it asks again within a minute" "asked at second: $(times asked)"; fi
if [ -n "$mined" ] && [ "$mined" -le 240 ]; then ok "A2 it mines as soon as GitHub answers"
else fail "A2 it mines as soon as GitHub answers" "asked at second: $(times asked). Miner started at second: $(times mined)"; fi
if grep -q "GitHub does not answer" "$CASE/said"; then ok "A3 it says why nothing is mining yet"
else fail "A3 it says why nothing is mining yet" "it said: $(tail -n 5 "$CASE/said" | tr '\n' '|')"; fi

# B. The miner runs, and then GitHub is silent for good: nothing changes for the miner, and
#    GitHub gets a question every 15 minutes as before, not every half minute.
run_case later 2 999999 4000
if [ "$(wc -l < "$CASE/mined")" -eq 1 ]; then ok "B1 a miner that runs is left alone when GitHub is silent"
else fail "B1 a miner that runs is left alone when GitHub is silent" "miner started at second: $(times mined)"; fi
if [ "$(wc -l < "$CASE/asked")" -ge 4 ] && [ "$(shortest)" -ge 900 ]; then ok "B2 it then asks every 15 minutes, as before"
else fail "B2 it then asks every 15 minutes, as before" "asked at second: $(times asked)"; fi

# C. GitHub answers, but the file does not fit its checksum: that is no reason to fetch it
#    again every half minute.
echo "0000000000000000000000000000000000000000000000000000000000000000  csd-pool-miner-linux-cpu" > "$SANDBOX/release/SHA256SUMS"
run_case wrong 0 0 2000
if [ ! -s "$CASE/mined" ] && [ "$(wc -l < "$CASE/asked")" -ge 2 ] && [ "$(shortest)" -ge 900 ]; then ok "C1 a file with a wrong checksum is not fetched again before 15 minutes"
else fail "C1 a file with a wrong checksum is not fetched again before 15 minutes" "asked at second: $(times asked). Miner started at second: $(times mined)"; fi

# D. The line is open, but the answer never comes.
export NEVER_ANSWERS=1
run_case deaf 0 0 200 8
if [ "$(wc -l < "$CASE/asked")" -ge 3 ] && grep -q "GitHub does not answer" "$CASE/said"; then ok "D1 mine-auto.sh does not wait for ever for an answer"
else fail "D1 mine-auto.sh does not wait for ever for an answer" "asked at second: $(times asked). It said: $(tail -n 2 "$CASE/said" | tr '\n' '|')"; fi
# The same question, and the download of the miner, in every script. Only that function runs,
# once with only curl on the machine and once with only wget. These stand-ins hang unless they
# are given a limit. (On HiveOS both come before the miner starts, and mine-auto.sh has
# stopped its miners when it downloads.)
TREE="$(dirname "$SRC")"
for tool in curl wget; do
  mkdir -p "$SANDBOX/only-$tool"
  for t in bash cat cp mv rm sed tr head; do ln -s "$(command -v "$t")" "$SANDBOX/only-$tool/$t"; done
done
cat > "$SANDBOX/only-curl/curl" <<'EOF'
#!/bin/bash
case " $* " in *" -m "*|*" --max-time "*|*" --speed-time "*) exit 28 ;; esac
exec "$REAL_SLEEP" 30
EOF
cat > "$SANDBOX/only-wget/wget" <<'EOF'
#!/bin/bash
case " $* " in *" --timeout="*) exit 4 ;; esac
exec "$REAL_SLEEP" 30
EOF
chmod +x "$SANDBOX/only-curl/curl" "$SANDBOX/only-wget/wget"
TIMEOUT="$(command -v timeout)"
for where in mine-auto.sh:latest_tag:download mine-all-gpus.sh:latest_tag:download hiveos/h-run.sh:ua_latest_tag:ua_download \
             deploy/systemd/csd-pool-miner-update.sh:latest_version:download; do
  IFS=: read -r script question download <<< "$where"
  for what in "$question" "$download https://example.invalid/file $SANDBOX/file"; do
    name="${what%% *}"
    { echo 'REPO=someone/something'
      tr -d '\r' < "$TREE/$script" | awk -v name="$name() {" 'index($0, name) == 1 {inside = 1} inside {print} inside && /^}/ {exit}'
      echo "$what >/dev/null 2>&1; echo went on"; } > "$SANDBOX/one.sh"
    for tool in curl wget; do
      answer="$(PATH="$SANDBOX/only-$tool" "$TIMEOUT" 5 bash "$SANDBOX/one.sh" 2>&1)"
      if grep -q -F "$name() {" "$SANDBOX/one.sh" && [ "$answer" = "went on" ]; then ok "D2 $script, $name with $tool: does not wait for ever"
      else fail "D2 $script, $name with $tool: does not wait for ever" "after 5 seconds: ${answer:-still waiting}"; fi
    done
  done
done

echo; echo "  Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ]
