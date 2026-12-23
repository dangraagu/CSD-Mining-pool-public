#!/usr/bin/env bash
# tests/release_has_every_file.sh — a release with a missing file is not published.
#
# WHY: the GPU builds in release.yml may fail without stopping the build (so that a test
# build always gives the CPU build). On a tag that would publish a release without, for
# example, the NVIDIA build. A rig up to v0.2.4 that asks for it then takes the CPU build and
# stays there, and every rig asks within 15 minutes.
#
# The step runs here as it stands in the workflow, on empty folders with small files in
# them. On GitHub it only runs on a tag, so there it would be tried for the first time in
# the release itself.
#
# Run:   bash tests/release_has_every_file.sh
# Exit:  0 = all pass, 1 = at least one failure
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 1
WORKFLOW="${WORKFLOW:-$REPO_ROOT/.github/workflows/release.yml}"
PASS=0; FAIL=0
ok()   { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
fail() { echo "  [FAIL] $1" >&2; echo "         $2" >&2; FAIL=$((FAIL + 1)); }
SANDBOX="$(mktemp -d)" || exit 1
trap 'rm -rf "${SANDBOX:?}"' EXIT

echo; echo "=== a release with a missing file is not published ==="

# The commands of the step: everything below its "run: |" that is indented as far.
tr -d '\r' < "$WORKFLOW" | awk '
  /^      - name: / { inside = ($0 ~ /Collect assets/) ; body = 0; next }
  inside && /^        run: \|/ { body = 1; next }
  inside && body { sub(/^          /, ""); print }' > "$SANDBOX/step.sh"
if ! grep -q 'SHA256SUMS' "$SANDBOX/step.sh"; then
  fail "test setup" "did not find the step in $WORKFLOW"; exit 1
fi

WINDOWS="csd-pool-miner-cpu.exe csd-pool-miner-nvidia.exe csd-pool-miner-amd.exe"
LINUX="csd-pool-miner-linux-cpu csd-pool-miner-linux-nvidia csd-pool-miner-linux-amd csd-relay-node
       mine-auto.sh mine-auto.bat csd-dashboard.sh csd-dashboard.bat latest-version.txt
       csdpool-9.9.9.tar.gz csdpool.tar.gz"

# collect <case> [a file that is missing | -empty <a file that has nothing in it>]
collect() {
  local f; W="$SANDBOX/$1"; mkdir -p "$W/artifacts/dist-windows" "$W/artifacts/dist-linux"
  for f in $WINDOWS; do echo "this is $f" > "$W/artifacts/dist-windows/$f"; done
  for f in $LINUX; do echo "this is $f" > "$W/artifacts/dist-linux/$f"; done
  case "${2:-}" in
    "") ;;
    -empty) for f in "$W"/artifacts/*/"$3"; do : > "$f"; done ;;
    *) rm -f "$W"/artifacts/*/"$2" ;;
  esac
  ( cd "$W" && GITHUB_REF_NAME=v9.9.9 bash -e "$SANDBOX/step.sh" ) > "$W/said" 2>&1
}

if collect all && ( cd "$W/dist" && sha256sum -c --quiet SHA256SUMS ) && [ "$(wc -l < "$W/dist/SHA256SUMS")" -eq 14 ]; then
  ok "with every file there it goes on, and SHA256SUMS has all 14"
else fail "with every file there it goes on, and SHA256SUMS has all 14" "$(tail -n 5 "$W/said")"; fi

# The versioned package is only an extra copy: nothing asks for it by itself.
bad=""
for f in $WINDOWS ${LINUX/csdpool-9.9.9.tar.gz/}; do
  if collect "without-$f" "$f" || ! grep -q "$f" "$W/said"; then bad="$bad $f"; fi
done
if [ -z "$bad" ]; then ok "without one of the files it stops, and names the file"
else fail "without one of the files it stops, and names the file" "it went on, or did not say which one, without:$bad"; fi

if ! collect empty -empty csd-pool-miner-linux-nvidia; then ok "a file with nothing in it counts as missing"
else fail "a file with nothing in it counts as missing" "it went on"; fi

echo; echo "  Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ]
