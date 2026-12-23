#!/usr/bin/env bash
# tests/launcher_keeps_gpu_build.sh — a broken download does not turn a GPU rig into a CPU rig.
#
# WHY: when the GPU build could not be fetched, the Linux launchers and the systemd updater
# took the CPU build instead, and stayed with it. That was meant for a release without a
# GPU build, but one broken line during an update was enough. The rig then went on with a
# small part of its hashrate until somebody started it again. (HiveOS did the same, but its
# script finds the wrong build at the next start and tries to fetch the right one.) Now
# they take the CPU build only when there is no miner on the disk.
#
# The whole scripts run here, with their normal times and a fast clock: "sleep" moves a
# clock in a file, and "date +%s" reads it. No network: "curl" serves a local folder and
# breaks the downloads that the case names. The miners are stand-ins that note when they
# start and stop. (DIES_AT=<second>: the miners that run then end by themselves.)
#
# Run:   bash tests/launcher_keeps_gpu_build.sh
# Exit:  0 = all pass, 1 = at least one failure
set -uo pipefail

SRC="${SRC:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}" || exit 1
PASS=0; FAIL=0
ok()    { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
fail()  { echo "  [FAIL] $1" >&2; echo "         $2" >&2; FAIL=$((FAIL + 1)); }
check() { local name="$1" why="$2"; shift 2; if "$@"; then ok "$name"; else fail "$name" "$why"; fi; }

SANDBOX="$(mktemp -d)" || exit 1
LAUNCHER=""
end_launcher() { [ -z "$LAUNCHER" ] || { kill -TERM -- "-$LAUNCHER" 2>/dev/null; wait "$LAUNCHER" 2>/dev/null; LAUNCHER=""; }; }
trap 'end_launcher; rm -rf "${SANDBOX:?}"' EXIT
REAL_SLEEP="$(command -v sleep)"; REAL_DATE="$(command -v date)"
export SANDBOX REAL_SLEEP REAL_DATE

# --- stand-ins ----------------------------------------------------------------
mkdir -p "$SANDBOX/shims"
cat > "$SANDBOX/shims/sleep" <<'EOF'
#!/usr/bin/env bash
echo $(( $(cat "$CASE/clock") + ${1%%.*} )) > "$CASE/clock.new" && mv "$CASE/clock.new" "$CASE/clock"
exec "$REAL_SLEEP" 0.02
EOF
cat > "$SANDBOX/shims/date" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = "+%s" ] && exec cat "$CASE/clock"
exec "$REAL_DATE" "$@"
EOF
# BROKEN="<file> <from> <to>": the downloads <from> to <to> of that file break off halfway.
# NEW_FROM=<n>: from question <n> about the version, 9.9.9 is out. Before that it is 9.9.8.
# NO_ANSWER=<n>: question <n> about the version gets no answer.
cat > "$SANDBOX/shims/curl" <<'EOF'
#!/usr/bin/env bash
out=""; url=""
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift ;; https://*) url="$1" ;; esac; shift; done
name="${url##*/}"; echo "$name" >> "$CASE/fetched"; n="$(grep -c -x -F "$name" "$CASE/fetched")"
[ "${OFFLINE:-0}" = 1 ] && exit 6
[ "$name" = latest-version.txt ] && [ "$n" = "${NO_ANSWER:-0}" ] && exit 6
if [ "$name" = latest-version.txt ] && [ "$n" -ge "$NEW_FROM" ]; then echo 9.9.9 > "$CASE/current"; fi
file="$SANDBOX/release/$(cat "$CASE/current")/$name"
[ -f "$file" ] || exit 22
read -r broken from to <<< "${BROKEN:-none 0 0}"
if [ "$name" = "$broken" ] && [ "$n" -ge "$from" ] && [ "$n" -le "$to" ]; then head -c 40 "$file" > "$out"; exit 56; fi
if [ -n "$out" ]; then cp "$file" "$out"; else cat "$file"; fi
EOF
printf '#!/usr/bin/env bash\n[ "${1:-}" = -L ] && printf "GPU 0: stand-in\\nGPU 1: stand-in\\n"\nexit 0\n' > "$SANDBOX/shims/nvidia-smi"
printf '#!/usr/bin/env bash\nexit 1\n' > "$SANDBOX/shims/pkill"      # never touch a miner outside this test
printf '#!/usr/bin/env bash\necho "$*" >> "$CASE/systemctl"\n' > "$SANDBOX/shims/systemctl"

for version in 9.9.8 9.9.9; do
  dir="$SANDBOX/release/$version"; mkdir -p "$dir"; echo "$version" > "$dir/latest-version.txt"
  for build in nvidia cpu; do
    cat > "$dir/csd-pool-miner-linux-$build" <<EOF
#!/usr/bin/env bash
case "\${1:-}" in
  --version) echo "csd-gpu-miner $version"; exit 0 ;;
  check-update|verify-file) exit 1 ;;
  devices) exit 0 ;;
esac
card=""; while [ \$# -gt 0 ]; do [ "\$1" = --device ] && card="\$2"; shift; done
echo "\$(cat "\$CASE/clock") start $build $version card\$card \$\$" >> "\$CASE/miners"
trap 'echo "\$(cat "\$CASE/clock") stop $build $version card\$card \$\$" >> "\$CASE/miners"; exit 0' TERM
born="\$(cat "\$CASE/clock")"; dies=\$((1000000 + \${DIES_AT:-0}))
while :; do
  "\$REAL_SLEEP" 0.05; now="\$(cat "\$CASE/clock")"
  if [ "\$born" -lt "\$dies" ] && [ "\$now" -ge "\$dies" ]; then echo "\$now stop $build $version card\$card \$\$" >> "\$CASE/miners"; exit 1; fi
done
EOF
  done
  cp "$SRC/mine-auto.sh" "$dir/"
  ( cd "$dir" && sha256sum csd-pool-miner-linux-* mine-auto.sh > SHA256SUMS )
done
cp -r "$SANDBOX/release/9.9.9" "$SANDBOX/release/without-gpu"; rm "$SANDBOX/release/without-gpu/csd-pool-miner-linux-nvidia"
chmod +x "$SANDBOX"/shims/* "$SANDBOX"/release/*/csd-pool-miner-linux-*

# --- helpers ------------------------------------------------------------------
# new_case <name> <release at the start> [disk: the GPU miner of 9.9.8 is there from last time]
new_case() {
  export CASE="$SANDBOX/case-$1"; mkdir -p "$CASE/home/.config/csd-pool-miner" "$CASE/bin" "$CASE/home/.local/share/csd-pool-miner"
  echo 00112233445566778899aabbccddeeff00112233 > "$CASE/home/.config/csd-pool-miner/address.txt"
  echo 1000000 > "$CASE/clock"; echo "$2" > "$CASE/current"; : > "$CASE/fetched"; : > "$CASE/miners"; : > "$CASE/systemctl"
  [ "${3:-}" = disk ] && cp "$SANDBOX/release/9.9.8/csd-pool-miner-linux-nvidia" "$CASE/home/.local/share/csd-pool-miner/"
  return 0
}
# run_until <second on the clock> <script> [VAR=value ...]: runs "<script> nvidia" until then, or until it ends
run_until() {
  local until="$1" script="$2" end=$((SECONDS + 60)); shift 2
  cp "$SRC/$script" "$CASE/bin/"; set -m
  env -u CHECK_MIN -u LIVE_SEC -u CSD_RELAY -u CSD_REEXEC_GEN -u CSD_ON_CRASH -u CSD_GPU_IDS -u XDG_DATA_HOME -u XDG_CONFIG_HOME \
    HOME="$CASE/home" CSD_NO_RELAY=1 NEW_FROM=99 "$@" PATH="$SANDBOX/shims:$PATH" bash "$CASE/bin/$script" nvidia > "$CASE/said" 2>&1 < /dev/null &
  LAUNCHER=$!; set +m
  while [ "$(cat "$CASE/clock")" -lt $((1000000 + until)) ] && [ "$SECONDS" -lt "$end" ] && kill -0 "$LAUNCHER" 2>/dev/null; do "$REAL_SLEEP" 0.05; done
  end_launcher
}
# mined_at <second>: what ran then, for example "nvidia 9.9.8 card0, nvidia 9.9.8 card1"
mined_at() {
  awk -v t=$((1000000 + $1)) '$1 <= t && $2 == "start" {on[$6] = $3 " " $4 " " $5} $1 <= t && $2 == "stop" {delete on[$6]}
    END {for (p in on) print on[p]}' "$CASE/miners" | sort | awk '{printf "%s%s", (NR > 1 ? ", " : ""), $0}'
}
is()       { [ "$(mined_at "$1")" = "$2" ]; }
never_cpu() { [ -s "$CASE/miners" ] && ! grep -q ' cpu ' "$CASE/miners"; }
history()  { awk '{printf "%s%d %s %s %s %s", (NR > 1 ? " | " : ""), $1 - 1000000, $2, $3, $4, $5}' "$CASE/miners"; echo; tail -n 3 "$CASE/said" 2>/dev/null; }
OLD="nvidia 9.9.8 card0, nvidia 9.9.8 card1"
NEW="nvidia 9.9.9 card0, nvidia 9.9.9 card1"
GPU=csd-pool-miner-linux-nvidia

echo; echo "=== a broken download does not turn a GPU rig into a CPU rig ==="

# A. mine-auto.sh mines 9.9.8 on two cards. After 15 minutes 9.9.9 is out, and its download breaks off once.
new_case auto-update 9.9.8
run_until 2400 mine-auto.sh NEW_FROM=2 BROKEN="$GPU 2 2"
check "A1 mine-auto.sh: when an update breaks off, the GPU miners go on with the version they had" "$(history)" is 1200 "$OLD"
check "A2 mine-auto.sh: the CPU build is not used" "$(history)" never_cpu
check "A3 mine-auto.sh: the update comes at the next check" "$(history)" is 2100 "$NEW"

# B. mine-auto.sh starts with the miner of last time on the disk. GitHub gives the version, and then the line breaks.
#    This is also what happens when it has just replaced itself during an update.
new_case auto-start 9.9.8 disk
run_until 1500 mine-auto.sh NEW_FROM=1 BROKEN="$GPU 1 1"
check "B1 mine-auto.sh: when the download breaks off at a start, it mines with the miner on the disk" "$(history)" is 600 "$OLD"
check "B2 mine-auto.sh: the CPU build is not used" "$(history)" never_cpu
check "B3 mine-auto.sh: the update comes at the next check" "$(history)" is 1200 "$NEW"

# The same, but at the next check GitHub does not answer. The miner from the disk runs, so there is no hurry.
patient() { [ "$(grep -c -x -F latest-version.txt "$CASE/fetched")" -eq 2 ] && ! grep -q "nothing is mining" "$CASE/said"; }
new_case auto-start-silent 9.9.8 disk
run_until 1500 mine-auto.sh NEW_FROM=1 BROKEN="$GPU 1 1" NO_ANSWER=2
check "B4 mine-auto.sh: while that miner runs, it does not say that nothing is mining, nor ask every half minute" \
  "$(grep -c -x -F latest-version.txt "$CASE/fetched") questions in 25 minutes. $(tail -n 3 "$CASE/said")" patient

# The same, but the miners from the disk end after a while, for example because a card hangs.
new_case auto-start-dies 9.9.8 disk
run_until 700 mine-auto.sh NEW_FROM=1 BROKEN="$GPU 1 1" DIES_AT=100
check "B5 mine-auto.sh: miners from the disk that end are started again, like any other" "$(history)" is 300 "$OLD"

# C. The first start on a machine, and the release has no GPU build. The CPU build is better than nothing.
new_case auto-first without-gpu
run_until 600 mine-auto.sh
check "C1 mine-auto.sh: without any miner on the disk it still takes the CPU build" "$(history)" is 300 "cpu 9.9.9 card0, cpu 9.9.9 card1"

# D. The same as A for mine-all-gpus.sh, which starts one miner for each card.
new_case all-update 9.9.8
run_until 2400 mine-all-gpus.sh NEW_FROM=1 BROKEN="$GPU 2 2"
check "D1 mine-all-gpus.sh: when an update breaks off, the GPU miners go on with the version they had" "$(history)" is 1200 "$OLD"
check "D2 mine-all-gpus.sh: the CPU build is not used" "$(history)" never_cpu
check "D3 mine-all-gpus.sh: the update comes at the next check" "$(history)" is 2100 "$NEW"

# E. mine-all-gpus.sh starts without a network, with the miner of last time on the disk.
new_case all-offline 9.9.8 disk
run_until 600 mine-all-gpus.sh OFFLINE=1
check "E1 mine-all-gpus.sh: without a network it mines with the miner on the disk" "$(history)" is 300 "$OLD"

# F. The systemd updater, which runs once every 15 minutes. It has one file for all builds.
updater() {
  env CSD_BIN="$CASE/bin/csd-pool-miner" CSD_UPDATE_STAGEDIR="$CASE/stage" CSD_UPDATE_VARIANT=nvidia NEW_FROM=1 "$@" \
    PATH="$SANDBOX/shims:$PATH" bash "$SRC/deploy/systemd/csd-pool-miner-update.sh" > "$CASE/said" 2>&1
}
disk_is() { cmp -s "$SANDBOX/release/$1" "$CASE/bin/csd-pool-miner"; }
kept()    { disk_is "9.9.8/$GPU" && [ ! -s "$CASE/systemctl" ]; }
swapped() { disk_is "9.9.9/$GPU" && grep -q '^restart csd-pool-miner$' "$CASE/systemctl"; }
new_case service-update 9.9.8; cp "$SANDBOX/release/9.9.8/$GPU" "$CASE/bin/csd-pool-miner"
updater BROKEN="$GPU 1 1"
check "F1 the systemd updater keeps the GPU build when the download breaks off, and restarts nothing" "$(tail -n 3 "$CASE/said")" kept
updater
check "F2 the systemd updater: the update comes at the next check" "$(tail -n 3 "$CASE/said")" swapped
new_case service-first without-gpu; echo 9.9.9 > "$SANDBOX/release/without-gpu/latest-version.txt"
updater NEW_FROM=99
check "F3 the systemd updater: without any miner on the disk it still takes the CPU build" "$(tail -n 3 "$CASE/said")" disk_is "9.9.9/csd-pool-miner-linux-cpu"

# G. HiveOS, which also has one file for all builds. Only the function that both of its update checks call: it
#    answers 0 when it has replaced the miner, and then the miner is restarted.
hive() {
  ( export HOME="$CASE/home" PATH="$SANDBOX/shims:$PATH" NEW_FROM=99 "$@"
    CSD_SOURCE_ONLY=1 CUSTOM_BIN="$CASE/bin/csd-gpu-miner" CUSTOM_CONFIG_FILENAME="$CASE/bin/config" CUSTOM_LOG_BASENAME="$CASE/miner"
    . "$SRC/hiveos/h-run.sh"; EXTRA_FLAGS="--backend cuda"
    ua_download_verify_swap; echo "answer $?" ) > "$CASE/said" 2>&1
}
hive_is() { grep -q "^answer $1\$" "$CASE/said" && cmp -s "$SANDBOX/release/$2" "$CASE/bin/csd-gpu-miner"; }
new_case hive-update 9.9.9; cp "$SANDBOX/release/9.9.8/$GPU" "$CASE/bin/csd-gpu-miner"
hive BROKEN="$GPU 1 1"
check "G1 HiveOS keeps the GPU build when the download breaks off, and does not restart the miner" "$(tail -n 3 "$CASE/said")" hive_is 1 "9.9.8/$GPU"
hive
check "G2 HiveOS: the update comes at the next check" "$(tail -n 3 "$CASE/said")" hive_is 0 "9.9.9/$GPU"

echo; echo "  Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ]
