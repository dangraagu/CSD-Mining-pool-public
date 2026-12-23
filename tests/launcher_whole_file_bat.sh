#!/usr/bin/env bash
# tests/launcher_whole_file_bat.sh — the Windows scripts from their first line to a
# running miner, byte for byte as they are published, in the REAL cmd.exe with the REAL
# PowerShell: the installer, the launcher it hands over to, a new release while it
# mines, a new version of the launcher itself, a start without a network, a new wallet, and
# the dashboard.
#
# WHY: most other Windows tests cut pieces out of the files and run those. They were
# green while mine-auto.bat died below its banner in every release up to v0.2.4. Each
# fault hid the next one, so only the whole file tells.
#
# Stand-ins (built here, one small C# program): curl, winget and the miner; and in front
# of the real PowerShell a door that answers Invoke-WebRequest from a local folder. It
# hands out what GitHub hands out for a release asset: the header says
# application/octet-stream, so .Content is a Byte[] and NOT a string (seen on 2026-12-22
# with latest-version.txt: WebResponseObject, Byte[] 48 46 50 46 52 10). No network, and
# no windows on the screen.
#
# The names of the folders are hard on purpose, and one script is "mine-auto (1).bat":
# that is what a browser makes of a file that is downloaded a second time. Outside quotes
# a ")" ends the block that it is in, and a "&" splits the line. A "%" is lost when cmd.exe
# reads the name a second time. And code page 850 does not have the Polish "l" with a
# stroke, so the name does not survive in a text file, as "Jorgen" with a Norwegian "o"
# does not on an American PC.
#
# Run:   bash tests/launcher_whole_file_bat.sh          both code pages, one after the other
#        CP=850 bash tests/launcher_whole_file_bat.sh   one of them
#        SLOW=10 ...  more patience, for a busy machine      KEEP=1 ...  keep the work folder
# Exit:  0 = all pass (or skipped: not Windows), 1 = at least one failure
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 1
SRC="${SRC:-$REPO_ROOT}"        # the folder with the .bat files under test
SLOW="${SLOW:-3}"               # costs nothing when all is well: every wait ends when its event comes

CMD_EXE=""
for c in "${COMSPEC:-}" "/c/Windows/System32/cmd.exe" "$(command -v cmd.exe 2>/dev/null)"; do
  if [ -n "${c:-}" ] && [ -x "$c" ]; then CMD_EXE="$c"; break; fi
done
if [ -z "$CMD_EXE" ] || ! command -v cygpath >/dev/null 2>&1; then
  echo "  [SKIP] cmd.exe and/or cygpath not found — this test requires Windows." >&2
  exit 0
fi

# One after the other: "chcp" counts for every program in the same console. The one run
# uses the cpu build and the other the amd build.
if [ -z "${CP:-}" ]; then
  echo; echo "=== the Windows scripts, whole files (REAL cmd.exe, REAL PowerShell) ==="
  bad=0
  for page in 850 65001; do CP=$page bash "${BASH_SOURCE[0]}" || bad=1; done
  exit "$bad"
fi
VARIANT=cpu; [ "$CP" = 850 ] || VARIANT=amd
MINER="csd-pool-miner-$VARIANT.exe"
echo; echo "--- code page $CP"

# The scripts stop programs by name. Never run them beside a real miner. (On an overloaded
# PC "tasklist" can hang for good, and then the whole test would, so it gets a limit.)
programs() { timeout 60 tasklist "$@" 2>/dev/null; }
running="$(programs)" || { echo "  [SKIP] Windows does not say which programs are running." >&2; exit 0; }
for n in "$MINER" csd-relay-node.exe; do
  case "$running" in *"$n"*)
    echo "  [SKIP] $n is running on this machine, and the scripts would stop it." >&2
    exit 0 ;;
  esac
done

PASS=0; FAIL=0
ok()    { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
fail()  { echo "  [FAIL] $1"; echo "         $2" | head -c 1500; echo; FAIL=$((FAIL + 1)); }
check() { local name="$1" show="$2"; shift 2; if "$@"; then ok "$name"; else fail "$name" "$(eval "$show" 2>&1)"; fi; }

SANDBOX="$(mktemp -d)" || exit 1
REL="$SANDBOX/release"; SHIMS="$SANDBOX/shims"; L=$'\xc5\x82'      # the letter that code page 850 does not have
RIG="$SANDBOX/my 100% rig $L (1) & co"; LOCAL="$SANDBOX/user $L (1)/local"
LOG="$SANDBOX/events"; SELF="$RIG/mine-auto.bat"
mkdir -p "$REL" "$SHIMS" "$RIG" "$LOCAL"; : > "$LOG"

# The stand-ins write one line per event: "miner <process> <version> <arguments>" when a
# miner starts, "ask" when a script asks for the latest version, "cmd <process> ..." when
# one opens a new window. Counted here without starting programs: this test polls a lot.
N=0
count()     { local line; N=0; while IFS= read -r line; do [[ $line =~ $1 ]] && N=$((N + 1)); done < "$LOG"; }
more_than() { count "$2"; [ "$N" -gt "$1" ]; }                         # more_than <number> <pattern>
field()     { local line; F=""; while read -r -a line; do [ "${line[0]:-}" = "$1" ] && F="${line[$2]%$'\r'}"; done < "$LOG"; }
alive()     { [[ "$(programs //FI "PID eq $1" //FI "IMAGENAME eq $2" //NH)" == *" $1 "* ]]; }   # alive <process> <program>
said()      { [[ "$(<"$SANDBOX/$1.txt")" =~ $2 ]]; }
tail_of()   { tr -d '\r' < "$SANDBOX/$1.txt" | grep -v '^ *$' | tail -n 7; }

LAUNCHER=""; WINDOWS=0
# "start cmd" finds the stand-in on Windows 10, and the real cmd.exe on Windows Server 2025 (GitHub).
# That one is not in the list of events, and STOP does not end it. So look for the scripts of this
# test by the name of the work folder in their command line. No answer counts as "something is left".
scripts_left() {
  LEFT=""; [ -n "${SANDBOX##*/}" ] || return 1          # without a name every cmd.exe would fit
  LEFT="$(CSD_T_NAME="${SANDBOX##*/}" timeout 30 powershell -NoProfile -Command '$ErrorActionPreference = "Stop"; Get-CimInstance Win32_Process | Where-Object { $_.Name -eq "cmd.exe" -and "$($_.CommandLine)".Contains($env:CSD_T_NAME) } | ForEach-Object { $_.ProcessId }; "end"' 2>/dev/null | tr '\r\n' '  ')"
  case "$LEFT" in *end*) LEFT="${LEFT%end*}" ;; *) LEFT="unknown" ;; esac
  LEFT="${LEFT## }"; [ -n "${LEFT// /}" ]
}
launcher_is_there() {   # the one that we started, or a window that it has handed over to
  kill -0 "$LAUNCHER" 2>/dev/null && return 0
  count '^cmd '
  if [ "$N" -gt "$WINDOWS" ]; then field cmd 1; alive "$F" cmd.exe && return 0; fi
  scripts_left && [ "$LEFT" != unknown ]
}
wait_for() {   # wait_for <seconds> <command>: gives up early when the launcher has been gone for a while
  local end=$((SECONDS + $1 * SLOW)) seen=$SECONDS; shift
  while [ "$SECONDS" -lt "$end" ]; do
    "$@" && return 0
    if launcher_is_there; then seen=$SECONDS; elif [ $((SECONDS - seen)) -ge $((5 * SLOW)) ]; then break; fi
    sleep 0.5
  done
  "$@"
}
rounds() { count '^ask'; wait_for 60 more_than $((N + $1 - 1)) '^ask'; }   # let the loop go round some more times
miners_end() {   # the stand-ins end by themselves when they see the file STOP
  local n=0
  : > "$REL/STOP"
  while [[ "$(programs //FI "IMAGENAME eq $MINER" //NH)" == *"$MINER"* ]] && [ "$n" -lt $((20 * SLOW)) ]; do sleep 1; n=$((n + 1)); done
  sleep 1; rm -f "$REL/STOP"
}
stop_all() {     # the launcher too, with what it started, and every window that it has opened
  local pid n=0
  : > "$REL/STOP"
  if kill -0 "$LAUNCHER" 2>/dev/null; then timeout 60 taskkill //F //T //PID "$(cat "/proc/$LAUNCHER/winpid" 2>/dev/null)" >/dev/null 2>&1; fi
  sleep 1
  while scripts_left; do
    if [ "$n" -ge $((10 * SLOW)) ]; then fail "test setup" "a script of an earlier step cannot be stopped: $LEFT"; break; fi
    for pid in $LEFT; do
      more_than 0 "^cmd $pid " || echo "  (still there after the stop, now ended: process $pid)"
      timeout 60 taskkill //F //T //PID "$pid" >/dev/null 2>&1
    done
    n=$((n + 1)); sleep 0.5
  done
  miners_end
}
cleanup() {
  stop_all
  if [ -n "${KEEP:-}" ]; then echo "  (work folder: $SANDBOX)"; return 0; fi
  sleep 1; rm -rf "${SANDBOX:?}"
}
trap cleanup EXIT

# ── the stand-ins: one program, its file name decides what it does ─────────
cat > "$SANDBOX/standin.cs" <<'EOF'
using System; using System.Diagnostics; using System.IO; using System.Security.Cryptography; using System.Text; using System.Threading;
static class P {
  static string Env(string n) { return Environment.GetEnvironmentVariable(n) ?? ""; }
  static void Log(string s) {
    for (int i = 0; i < 300; i++) try { File.AppendAllText(Env("CSD_T_LOG"), s + "\n"); return; } catch (IOException) { Thread.Sleep(10); }
  }
  static string Raw() {                                        // the command line without the program itself
    string c = Environment.CommandLine.TrimStart();
    int i = c.StartsWith("\"") ? c.IndexOf('"', 1) + 1 : c.IndexOf(' ');
    return i <= 0 || i >= c.Length ? "" : c.Substring(i).TrimStart();
  }
  static bool V(string s, out Version v) { v = null; return s.Split('.').Length == 3 && Version.TryParse(s.TrimStart('v'), out v); }
  static int Main(string[] a) {
    Process self = Process.GetCurrentProcess();
    string file = self.MainModule.FileName, me = Path.GetFileNameWithoutExtension(file).ToLowerInvariant(), rel = Env("CSD_T_REL");
    bool offline = File.Exists(rel + "\\OFFLINE");
    if (me == "winget") return 0;                              // "the VC++ runtime is there": installs nothing
    if (me == "curl") {
      string to = null, url = "";
      for (int i = 0; i < a.Length; i++) { if (a[i] == "-o") to = a[++i]; else if (a[i].StartsWith("https://")) url = a[i]; }
      string name = url.Substring(url.LastIndexOf('/') + 1), src = rel + "\\" + name;
      if (name == "latest-version.txt") Log("ask");
      if (offline) return 6;
      if (!File.Exists(src)) return 22;
      if (to != null) File.Copy(src, to, true);
      else using (Stream o = Console.OpenStandardOutput()) { byte[] b = File.ReadAllBytes(src); o.Write(b, 0, b.Length); }
      return 0;
    }
    if (me == "powershell") {
      string raw = Raw(), key = "-Command \"";
      int at = raw.IndexOf(key);
      if (at >= 0 && raw.Contains("Invoke-WebRequest")) {      // the answer of GitHub: bytes, not text
        if (raw.Contains("latest-version.txt")) Log("ask");
        raw = raw.Insert(at + key.Length, "function Invoke-WebRequest { param($Uri,$Headers,[switch]$UseBasicParsing,$TimeoutSec,$OutFile) " +
          "if (Test-Path -LiteralPath (Join-Path $env:CSD_T_REL 'OFFLINE')) { throw 'offline' }; $f = Join-Path $env:CSD_T_REL ($Uri -split '/')[-1]; " +
          "if ($OutFile) { Copy-Item -LiteralPath $f -Destination $OutFile } else { New-Object psobject -Property @{ Content = [IO.File]::ReadAllBytes($f) } } }; ");
      }
      // The stand-in miner is built as a program without a console, so that it opens no window.
      // PowerShell reads what such a program says only when it goes into a pipe.
      raw = raw.Replace(" --version)", " --version | Out-String)");
      ProcessStartInfo si = new ProcessStartInfo(Environment.SystemDirectory + "\\WindowsPowerShell\\v1.0\\powershell.exe", raw);
      si.UseShellExecute = false; si.RedirectStandardInput = true;           // or it would eat what the "user" types
      using (Process p = Process.Start(si)) { p.StandardInput.Close(); p.WaitForExit(); return p.ExitCode; }
    }
    if (me == "cmd") {                                         // a new window: here without one, and its text is kept
      ProcessStartInfo si = new ProcessStartInfo(Environment.SystemDirectory + "\\cmd.exe", Raw());
      si.UseShellExecute = false; si.CreateNoWindow = true; si.RedirectStandardOutput = true; si.RedirectStandardError = true;
      using (Process p = Process.Start(si)) {
        Log("cmd " + p.Id + " " + Raw());
        object gate = new object();
        DataReceivedEventHandler h = delegate(object s, DataReceivedEventArgs e) { if (e.Data != null) lock (gate) File.AppendAllText(Env("CSD_T_LOG") + "-window.txt", e.Data + "\r\n"); };
        p.OutputDataReceived += h; p.ErrorDataReceived += h; p.BeginOutputReadLine(); p.BeginErrorReadLine();
        while (!p.WaitForExit(200)) if (File.Exists(rel + "\\STOP")) { p.Kill(); return 1; }
        return p.ExitCode;
      }
    }
    // The miner. Its version is written behind the last # in the file. The subcommands
    // answer as in src/selfupdate.rs. Otherwise it "mines": it notes its start, and waits
    // for the file STOP.
    byte[] all = File.ReadAllBytes(file); string end = Encoding.ASCII.GetString(all, all.Length - 16, 16), version = end.Substring(end.LastIndexOf('#') + 1);
    string cmd = a.Length > 0 ? a[0] : "";
    if (cmd == "--version") { Console.WriteLine("csd-gpu-miner " + version); return 0; }
    if (cmd == "check-update") {
      if (a.Length < 5) return 0;
      Version cur, latest; bool c = V(a[2], out cur), l = V(a[4], out latest);
      return l && (!c || latest > cur) ? 0 : 1;
    }
    if (cmd == "verify-file") {
      if (a.Length < 3) return 0;
      using (FileStream s = File.OpenRead(a[1])) using (SHA256 h = SHA256.Create())
        return BitConverter.ToString(h.ComputeHash(s)).Replace("-", "").Equals(a[2], StringComparison.OrdinalIgnoreCase) ? 0 : 1;
    }
    if (cmd == "newwallet") { File.WriteAllText("csd-wallet.txt", "a stand-in, not a key"); return 0; }
    Log("miner " + self.Id + " " + version + " " + String.Join(" ", a));
    while (!File.Exists(rel + "\\STOP")) Thread.Sleep(200);
    return 0;
  }
}
EOF
powershell -NoProfile -Command "
  \$src = [IO.File]::ReadAllText('$(cygpath -w "$SANDBOX/standin.cs")')
  Add-Type -OutputType ConsoleApplication -OutputAssembly '$(cygpath -w "$SHIMS/powershell.exe")' -TypeDefinition \$src
  Add-Type -OutputType WindowsApplication -OutputAssembly '$(cygpath -w "$SHIMS/cmd.exe")' -TypeDefinition \$src" > "$SANDBOX/build.txt" 2>&1
if [ ! -s "$SHIMS/powershell.exe" ] || [ ! -s "$SHIMS/cmd.exe" ]; then
  fail "test setup" "could not build the stand-in programs: $(head -c 600 "$SANDBOX/build.txt")"
  exit 1
fi
cp "$SHIMS/powershell.exe" "$SHIMS/curl.exe"; cp "$SHIMS/powershell.exe" "$SHIMS/winget.exe"

publish() {   # publish <version> <file that is the launcher of this release>
  { cat "$SHIMS/cmd.exe"; printf '#%s' "$1"; } > "$REL/$MINER"
  cp "$2" "$REL/mine-auto.bat"
  ( cd "$REL" && sha256sum "$MINER" mine-auto.bat | sed 's/ \*/  /' > SHA256SUMS )
  printf '%s\n' "$1" > "$REL/latest-version.txt"
}
SYS="$(cygpath -u "$SYSTEMROOT")"
start() {     # start <name of this run> <script> <file with what the user types> [arguments]
  # A start file, because Git Bash cannot hand cmd.exe a command line with quotes in it. The
  # path comes from the environment, so every letter of it arrives, as with a double-click.
  printf '@echo off\r\nchcp %s >nul <nul\r\n"%%CSD_T_SCRIPT%%" %s\r\n' "$CP" "${4:-$VARIANT}" > "$SANDBOX/$1.cmd"
  count '^cmd '; WINDOWS=$N
  ( cd "$RIG" || exit 1
    unset CSD_GPU_IDS CSD_RELAY CSD_NO_RELAY CSD_ON_CRASH MAX_RESTARTS BASE_URL RAW_BASE CSD_INSTALL_NO_EXEC
    export PATH="$SHIMS:$SYS/System32:$SYS:$SYS/System32/Wbem:$SYS/System32/WindowsPowerShell/v1.0:$PATH"
    [ -z "${HOOK:-}" ] || { export MAX_RESTARTS=0 CSD_ON_CRASH; CSD_ON_CRASH="$(cygpath -w "$HOOK")"; }
    export LIVE_SEC=1 CHECK_MIN="${EVERY:-0}" LOCALAPPDATA CSD_T_REL CSD_T_LOG CSD_T_SCRIPT; CSD_T_SCRIPT="$(cygpath -w "$2")"
    LOCALAPPDATA="$(cygpath -w "$LOCAL")"; CSD_T_REL="$(cygpath -w "$REL")"; CSD_T_LOG="$(cygpath -w "$LOG")"
    exec "$CMD_EXE" //d //c "$(cygpath -w "$SANDBOX/$1.cmd")" ) < "$3" > "$SANDBOX/$1.txt" 2>&1 &
  LAUNCHER=$!
}
CMD_ERRORS='unexpected at this time|batch label|is not recognized|syntax of the command|cannot (be found|find the)|finner ikke'   # the last one: a Norwegian Windows
runs_clean()  { launcher_is_there && ! grep -a -q -i -E "$CMD_ERRORS" "$SANDBOX/$1.txt"; }
cmd_errors()  { grep -a -i -E "$CMD_ERRORS" "$SANDBOX/$1.txt" | head -5; tail_of "$1"; }

ADDR=00112233445566778899aabbccddeeff00112233
printf '0x%s.rig1\r\n' "$ADDR" > "$SANDBOX/typed"; : > "$SANDBOX/nothing"
cp "$SRC"/*.bat "$REL/"                                    # what the installer fetches from the repo
publish 0.2.5 "$SRC/mine-auto.bat"
V26="^miner [0-9]+ 0\.2\.6 --address $ADDR --device "; V27="${V26/6/7}"; V28="${V26/6/8}"

# ── 1. a new user: the installer, which hands over to the launcher ─────────
cp "$SRC/install-csd-miner.bat" "$RIG/install-csd-miner (1).bat"
start first "$RIG/install-csd-miner (1).bat" "$SANDBOX/typed"
wait_for 90 more_than 0 '^miner '
check "1a the installer puts the launcher next to itself, unchanged"  'tail_of first; ls -la "$RIG"' cmp -s "$SELF" "$SRC/mine-auto.bat"
check "1b the launcher gets past its banner and counts the cards"     'tail_of first' said first 'Rig has [0-9]+ GPU\(s\)\.'
CARDS=1; if said first 'Rig has ([0-9]+) GPU'; then CARDS="${BASH_REMATCH[1]}"; fi
check "1c it sees the version that the release says"                  'tail_of first' said first 'update: none -> 0\.2\.5'
check "1d the miner runs, with the address that was typed"            'tail_of first; cat "$LOG"' more_than 0 "^miner [0-9]+ 0\.2\.5 --address $ADDR --device 0 "

# ── 2. a new release while it mines: a new miner and a new launcher ────────
field miner 1; OLD="$F"; stopped() { [ -n "$OLD" ] && ! alive "$OLD" "$MINER"; }
{ cat "$SRC/mine-auto.bat"; printf 'REM a newer launcher\r\n'; } > "$SANDBOX/newer.bat"
publish 0.2.6 "$SANDBOX/newer.bat"
wait_for 60 more_than 0 "$V26"
check "2a it fetches the new miner and starts it"                     'tail_of first; cat "$LOG"' more_than 0 "$V26"
check "2b the old miner is stopped"                                   'echo "still running, or never started: [$OLD]"' wait_for 10 stopped
staged() { [ -s "$SELF.new" ] && [ -s "$SELF.new.sha" ]; }
check "2c the new launcher is fetched, checked and put ready"         'tail_of first; ls "$RIG"' wait_for 40 staged
rounds 3; count "$V26"
check "2d the miner is left alone after that: one start per card"     'echo "$N starts, $CARDS cards"; cat "$LOG"' test "$N" -eq "$CARDS"
check "2e the launcher is still running, and cmd.exe had no errors"   'cmd_errors first' runs_clean first

# ── 3. closed and started again: it becomes the new launcher, and mines ────
stop_all; count '^miner '; before=$N
start second "$SELF" "$SANDBOX/nothing"
wait_for 90 more_than "$before" '^miner '
check "3a the file on disk is now the new launcher"                   'tail_of second; ls -la "$RIG"' cmp -s "$SELF" "$SANDBOX/newer.bat"
check "3b the new launcher started the miner"                         'tail_of second; cat "$LOG" "$LOG-window.txt"' more_than "$before" '^miner '
rounds 2                                                                     # it looks for a newer launcher after that
check "3c nothing is left beside it"                                  'ls "$RIG"' test -z "$(find "$RIG" -name '*.new*' -o -name '*.dl.*' -o -name '*.fail')"
# Windows Terminal before version 1.17 closes a window together with its first program. That was
# tried with a stand-in for it (ConPTY). Here only the line itself is checked.
own_window() { grep -a -q 'start "" /min cmd /c ""!SELF_HELPER!""' "$SRC/mine-auto.bat"; }
check "3d the hand-over has a window of its own"                      'grep -a "start .*SELF_HELPER" "$SRC/mine-auto.bat"' own_window

# ── 4. the launcher by itself, no saved address, and at first no network; then the miner dies ──
stop_all; rm -f "$LOCAL/csd-pool-miner/address.txt"; : > "$REL/OFFLINE"
ONE="$RIG/mine-auto (1).bat"; cp "$SRC/mine-auto.bat" "$ONE"; count "$V26"; before=$N
HOOK="$SANDBOX/on crash.cmd"; printf '@echo crash hook>>"%%CSD_T_LOG%%"\r\n' > "$HOOK"
start offline "$ONE" "$SANDBOX/typed"; HOOK=""
rounds 3
check "4a without a network it says so, and waits"                    'tail_of offline' said offline 'no answer from GitHub'
rm -f "$REL/OFFLINE"
wait_for 60 more_than "$before" "$V26"
check "4b when the network is back it fetches the miner and starts it" 'tail_of offline; cat "$LOG"' more_than "$before" "$V26"
ready() { [ -s "$ONE.new" ] && [ -s "$ONE.new.sha" ]; }; gone() { [ ! -e "$ONE.new" ] && [ ! -e "$ONE.new.sha" ]; }
check "4c the launcher of that release is put ready"                  'tail_of offline; ls "$RIG"' wait_for 40 ready
count "$V26"; before=$N; miners_end
again() { more_than "$before" "$V26" && more_than 0 '^crash hook'; }
check "4d a miner that dies is started again, after the crash hook"   'tail_of offline; cat "$LOG"' wait_for 60 again
publish 0.2.7 "$SRC/mine-auto.bat"                                     # its launcher is the one that runs here
wait_for 60 more_than 0 "$V27"
check "4e the launcher that was put ready before that is gone"        'tail_of offline; ls "$RIG"' wait_for 40 gone
check "4f it is still running, and cmd.exe had no errors"             'cmd_errors offline' runs_clean offline
stop_all; : > "$REL/OFFLINE"; count '^ask'; before=$N                   # now with 15 minutes between two questions
EVERY=15 start waits "$ONE" "$SANDBOX/nothing"
wait_for 60 more_than $((before + 3)) '^ask'
check "4g as long as nothing mines, it asks again at once"            'count "^ask"; echo "asked $((N - before)) times"; tail_of waits' more_than $((before + 3)) '^ask'
rm -f "$REL/OFFLINE"

# ── 5. the other launcher: mine-all-gpus.bat ──────────────────────────────
stop_all; cp "$SRC/mine-all-gpus.bat" "$RIG/mine-all-gpus.bat"; count "$V27"; before=$N
start all "$RIG/mine-all-gpus.bat" "$SANDBOX/nothing"
wait_for 60 more_than "$before" "$V27"
check "5a mine-all-gpus.bat starts the miner"                         'tail_of all; cat "$LOG"' more_than "$before" "$V27"
publish 0.2.8 "$SRC/mine-auto.bat"
wait_for 60 more_than 0 "$V28"; rounds 3; count "$V28"
check "5b it takes a new release, once"                               'echo "$N starts, $CARDS cards"; grep -a "0\.2\.8" "$LOG"; tail_of all' test "$N" -eq "$CARDS"
check "5c it is still running, and cmd.exe had no errors"             'cmd_errors all' runs_clean all
BIN="$(cygpath -w "$LOCAL/csd-pool-miner/$MINER")"; attrib.exe +R "$BIN"  # so that the next file cannot take its place
count "$V28"; before=$N; publish 0.2.9 "$SRC/mine-auto.bat"
wait_for 60 more_than "$before" "$V28"
check "5d when the new miner cannot be put in place, the old one mines on" 'tail_of all; cat "$LOG"' more_than "$before" "$V28"
attrib.exe -R "$BIN"

# ── 6. a new wallet: create-wallet.bat (it always uses the cpu build) ─────
if [ "$VARIANT" = cpu ]; then
  stop_all; cp "$SRC/create-wallet.bat" "$RIG/create-wallet.bat"; made() { [ -s "$RIG/csd-wallet.txt" ]; }
  start wallet "$RIG/create-wallet.bat" "$SANDBOX/nothing"
  wait_for 30 made
  check "6a create-wallet.bat makes a wallet, next to itself"         'cmd_errors wallet; ls "$RIG"' made
fi

# ── 7. the dashboard: no miner to ask, and its own update ─────────────────
stop_all; cp "$SRC/csd-dashboard.bat" "$RIG/csd-dashboard.bat"; ended() { ! kill -0 "$LAUNCHER" 2>/dev/null; }
start alone "$RIG/csd-dashboard.bat" "$SANDBOX/nothing" "--once --no-color --port 1"
wait_for 30 ended
check "7a csd-dashboard.bat starts, and says that no miner answers"   'cmd_errors alone' said alone 'stats endpoint unreachable'
{ printf '@echo off\r\nREM a newer dashboard\r\n'; tail -n +2 "$SRC/csd-dashboard.bat"; } > "$REL/csd-dashboard.bat"
( cd "$REL" && sha256sum csd-dashboard.bat | sed 's/ \*/  /' >> SHA256SUMS )
start update "$RIG/csd-dashboard.bat" "$SANDBOX/nothing" --update
wait_for 30 ended
updated() { cmp -s "$RIG/csd-dashboard.bat" "$REL/csd-dashboard.bat" && cmp -s "$RIG/csd-dashboard.bat.bak" "$SRC/csd-dashboard.bat" && ! grep -a -q -i -E "$CMD_ERRORS" "$SANDBOX/update.txt"; }
check "7b its --update fetches the new one, and stops there"           'cmd_errors update; ls "$RIG"' updated
printf '@echo off\r\nREM not the file that the list describes\r\n' > "$REL/csd-dashboard.bat"; cp "$RIG/csd-dashboard.bat" "$SANDBOX/kept.bat"
start wrong "$RIG/csd-dashboard.bat" "$SANDBOX/nothing" --update
wait_for 30 ended
kept() { said wrong 'checksum mismatch' && cmp -s "$RIG/csd-dashboard.bat" "$SANDBOX/kept.bat" && [ ! -e "$RIG/csd-dashboard.bat.new" ]; }
check "7c a file that does not fit its checksum is refused"            'tail_of wrong; ls "$RIG"' kept

echo
echo "  Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ]
