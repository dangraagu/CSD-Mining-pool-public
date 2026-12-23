@echo off
setlocal EnableExtensions EnableDelayedExpansion
title CSD Pool Miner - auto-update (all GPUs)
color 0a

REM --- What this is -------------------------------------------------------
REM Opt-in CSD miner launcher: mines on THIS machine, to YOUR own payout
REM address, only while you choose to run it. Not silent or hidden, and does
REM not install or run itself on anyone else's computer. Standard pool miner
REM for the public Compute Substrate (CSD) chain. See README.
REM ------------------------------------------------------------------------

REM ============================================================
REM  Self-updating, multi-GPU launcher. Leave this window open.
REM   * Runs one miner instance per GPU (each --device i, all to
REM     your address) for the biggest combined hashrate.
REM   * Checks GitHub for the latest release every CHECK_MIN
REM     minutes. A new version is gated through THREE checks
REM     before it ever runs (P4 hardening):
REM       1. semver compare (the miner's own `check-update`, so
REM          0.1.10 is correctly newer than 0.1.9 - a string
REM          compare got this wrong),
REM       2. download to a TEMP path "%BIN%.new" (NEVER onto the
REM          live running binary - the old code curled straight
REM          onto %BIN% and a partial download corrupted it),
REM       3. SHA-256 verify against the release SHA256SUMS (the
REM          miner's own `verify-file`) BEFORE the atomic swap.
REM     A failed verify deletes the temp and keeps the running
REM     binary; the rig never executes an unverified download.
REM   * Liveness is checked on a SHORT cadence (LIVE_SEC),
REM     decoupled from the slow update poll, with ESCALATING
REM     BACKOFF so a crash-looping rig doesn't hammer.
REM  Build (default OpenCL/amd = NVIDIA+AMD on just the driver):
REM     mine-auto.bat nvidia
REM
REM  Env knobs (all optional):
REM     CHECK_MIN     update-poll period in minutes      (default 15)
REM     LIVE_SEC      liveness-check period in seconds    (default 30)
REM     MAX_RESTARTS  rapid restarts before backing off   (default 5)
REM     CSD_GPU_IDS   comma list of GPU ids to mine, e.g
REM                   "0,2" to skip card 1 (default: all cards)
REM     CSD_ON_CRASH  path to a .bat run once when the
REM                   restart cap is hit (driver reset, etc.)
REM     CSD_RELAY     1 = also run csd-relay-node.exe, if you have put one in
REM                   the miner's folder: no release contains one (default:
REM                   off, and a relay that is still running is stopped)
REM ============================================================

set "REPO=dangraagu/CSD-Mining-pool-public"
REM --- Pick the build variant (arg overrides auto-detect) ---
REM Default is the SAME WMI probe install-csd-miner.bat uses (NOT a hard "amd"
REM default, which downloaded+ran the amd build on NVIDIA rigs launched with no
REM arg -> "no GPU backend usable" / 0 H/s). Pipe-free PowerShell (no '|' to
REM mis-escape inside the for/f backticks): .Name -join ',' + -match, cpu fallback.
set "VARIANT=%~1"
if not defined VARIANT (
  for /f "usebackq delims=" %%i in (`powershell -NoProfile -Command "$n=((Get-CimInstance Win32_VideoController).Name -join ','); if ($n -match 'NVIDIA'){'nvidia'} elseif ($n -match 'AMD' -or $n -match 'Radeon'){'amd'} else {'cpu'}"`) do set "VARIANT=%%i"
)
if not defined VARIANT set "VARIANT=cpu"
set "DIR=%LOCALAPPDATA%\csd-pool-miner"
set "EXE=csd-pool-miner-%VARIANT%.exe"
set "BIN=%DIR%\%EXE%"
set "CFG=%DIR%\address.txt"
if not defined CHECK_MIN set "CHECK_MIN=15"
if not defined LIVE_SEC set "LIVE_SEC=30"
if not defined MAX_RESTARTS set "MAX_RESTARTS=5"
if not exist "%DIR%" mkdir "%DIR%"

REM -- Launcher self-update (v0.1.11): this .bat can refresh ITSELF so a launcher-
REM    side fix reaches the rig, not just the miner binary. SELF_NAME is the
REM    release-asset basename + the SHA256SUMS key; SELF_NEW is the verified
REM    staging copy written mid-run by :update_launcher_self. SELF_SHA persists the
REM    wanted SHA-256 alongside SELF_NEW so the startup trampoline can RE-VERIFY the
REM    staged bytes before promoting them onto the live launcher (no-brick: a
REM    truncated/corrupt SELF_NEW is rejected, NOT promoted). Both SELF_NEW and
REM    SELF_SHA sit BESIDE %~f0 (same volume) so staging is an atomic rename, never
REM    a cross-volume copy that can leave a half-written file.
set "SELF_NAME=mine-auto.bat"
set "SELF_NEW=%~f0.new"
set "SELF_SHA=%~f0.new.sha"
REM Bound the trampoline helper's promote-move retries so a persistently-failing
REM swap (locked file, AV, disk full) can never re-fire forever: after this many
REM attempts the helper parks SELF_NEW as .fail and mines on the OLD launcher.
set "SELF_MAX_PROMOTE=5"

REM -- SP2: csd-relay-node paths ------------------------------------------------
REM OFF BY DEFAULT: everything here is used only with CSD_RELAY=1.
REM No release contains a relay for Windows, and this script does not download one:
REM it only runs a csd-relay-node.exe that the owner has put in %DIR%. It is started
REM with  start /LOW /B  (lowest priority, background/detached) so it NEVER starves
REM the GPU miner.
REM
REM SP2 relay-node launch args (REAL flags confirmed against binary):
REM   --rpc           127.0.0.1:18645        local RPC port (confirmed real flag)
REM   --datadir       %LOCALAPPDATA%\csd-relay  relay chain data dir
REM   --peer-seeds    <comma-sep multiaddrs>  well-known peers (confirmed real flag)
REM   --p2p-listen    /ip4/0.0.0.0/tcp/18644 p2p listen (multiaddr; confirmed real flag)
REM   CSD_RELAY_BLACKLIST_ADDR20 env          addr20 blacklist file (node writes it)
REM   CSD_BLACKLIST_URL env                   signed-blacklist source; ENABLES the node's built-in
REM                                           15-min Ed25519-signed fetcher (pull->verify->write fail-closed)
REM   CSD_CANONICAL_TIP_URL env              canonical oracle
REM   CSD_CANON_REORG_AHEAD env              SP1.1 auth-reorg depth (= 7)
REM
REM NOTE: Windows does not have ionice or taskset equivalents in cmd.exe.
REM /LOW is the practical CPU priority cap available without third-party tools.
REM
REM WALLET: relay requires --wallet (binary hard-rejects absent/zero wallet).
REM The relay never mines (no bridge polls it). If the wallet file is absent,
REM the operator must generate one manually:
REM   csd-relay-node.exe wallet new --out %RELAY_WALLET%
REM wallet-new subcommand confirmed against the release relay binary.
REM
set "RELAY_EXE=csd-relay-node.exe"
set "RELAY_BIN=%DIR%\%RELAY_EXE%"
set "RELAY_DATADIR=%LOCALAPPDATA%\csd-relay"
set "RELAY_WALLET=%RELAY_DATADIR%\wallet.json"
set "RELAY_BLACKLIST=%DIR%\relay-blacklist.txt"
set "RELAY_LOG=%DIR%\relay.log"
REM Required by the `node` subcommand (binary rejects its absence). The relay is a
REM follower and never mines, so an empty fanout list is correct.
set "RELAY_PUSH_PEERS=%RELAY_DATADIR%\push-peers.txt"

REM -- Relay: off by default, and a running one is stopped ----------------------
REM Mining does not need the relay. Left running, it keeps asking an explorer address
REM that now answers with a web page instead of chain data: up to about 3 GB of
REM downloads a day. So it runs only when the owner of the machine asks for it:
REM CSD_RELAY=1 turns it on, and CSD_NO_RELAY=1 always wins. We stop it here, before
REM everything else, so an old one also goes when something further down fails.
set "RELAY_ON="
if "!CSD_RELAY!"=="1" if not "!CSD_NO_RELAY!"=="1" set "RELAY_ON=1"
if not defined RELAY_ON taskkill /IM "%RELAY_EXE%" /F >nul 2>&1 && echo [%time%] relay: stopped a running %RELAY_EXE%. Mining does not need it.
REM -- end SP2 constants --------------------------------------------------------

echo(
echo  === CSD Pool Miner - auto-update (build: %VARIANT%) ===
echo(

REM --- payout address (reuse the saved one, else prompt) ---
set "ADDR="
if exist "%CFG%" set /p ADDR=<"%CFG%"
if not defined ADDR (
  set /p ADDR=Enter your addr20 payout address ^(40 hex^):
)
if not defined ADDR ( echo [X] No address entered. & pause & exit /b 1 )
REM Normalise + validate BEFORE the %CFG% write (mirror of mine-auto.sh:564-569):
REM lowercase, strip a leading 0x/0X, drop a .worker suffix, then require exactly
REM 40 hex chars. Abort on anything invalid so a bad address never reaches the
REM config or the miner. Pipe-free PowerShell (no '|' inside the for/f backticks).
for /f "usebackq delims=" %%a in (`powershell -NoProfile -Command "$a=('!ADDR!').Trim().ToLower(); $a=$a -replace '^0x',''; $a=($a -split '\.')[0]; if ($a -match '^[0-9a-f]{40}$'){$a} else {'__INVALID__'}"`) do set "ADDR=%%a"
if "!ADDR!"=="__INVALID__" ( echo [X] Not a valid addr20 ^(need 40 hex characters^). & pause & exit /b 1 )
> "%CFG%" echo !ADDR!

REM --- which GPU device indices to mine ---
REM Default: one process per detected card (0 .. NGPU-1). If CSD_GPU_IDS is set
REM (e.g. "0,2"), mine exactly those indices instead (skip a bad card).
set "GPU_ARG="
if defined CSD_GPU_IDS (
  set "DEVLIST=%CSD_GPU_IDS%"
  set "GPU_ARG=--gpu-id %CSD_GPU_IDS%"
  echo Using CSD_GPU_IDS filter: mining devices %CSD_GPU_IDS%.
) else (
  set "NGPU="
  for /f "usebackq delims=" %%n in (`powershell -NoProfile -Command "$g=@((Get-CimInstance Win32_VideoController).Name); $c=0; foreach($n in $g){ if($n -match 'NVIDIA' -or $n -match 'AMD' -or $n -match 'Radeon'){$c++} }; $c"`) do set "NGPU=%%n"
  if not defined NGPU set "NGPU=1"
  if !NGPU! LSS 1 set "NGPU=1"
  REM Build a space-separated device list 0 1 2 ... NGPU-1.
  set "DEVLIST="
  set /a LAST=!NGPU!-1
  for /l %%i in (0,1,!LAST!) do set "DEVLIST=!DEVLIST! %%i"
  echo Rig has !NGPU! GPU^(s^).
)
REM First-run banner: which build is running and where its per-GPU logs land.
echo Selected build: %VARIANT%   (binary: %BIN%)
echo Per-GPU logs:   %DIR%\gpu^<N^>-log\stdout.log
echo Mining to !ADDR!.
echo Auto-checking GitHub for updates every %CHECK_MIN% min (liveness every %LIVE_SEC%s). Keep this open.
echo(

set "INSTALLED=none"
set "RESTARTS=0"
set "BACKOFF=0"
set "HOOK_FIRED=0"
set "ELAPSED=0"

REM -- NO-BRICK launcher promote (startup trampoline) ---------------------------
REM If a PRIOR run staged a verified new launcher at %SELF_NEW%, promote it now -
REM BEFORE any miner/relay is spawned, so nothing can be bricked. We must NOT move
REM over our own running file in-process (cmd.exe reads the .bat by byte offset; a
REM mid-run replace DERAILS the running loop - verified empirically). Instead we
REM WRITE A SEPARATE HELPER .cmd (simple, robust quoting - no fragile inline
REM nesting), launch it detached, and exit. The helper:
REM   1. waits for THIS process (passed PID) to fully exit,
REM   2. backs up the current launcher to %~f0.bak,
REM   3. moves the staged file onto %~f0 with a BOUNDED retry loop,
REM   4. relaunches the launcher with the original args, then deletes itself.
REM Because we exit FIRST, our file is replaced only after we are gone - this can
REM never corrupt an in-flight run.
REM
REM NO-BRICK RE-VERIFY (the brick this fixes): a previous cut promoted %SELF_NEW%
REM with ONLY a "size != 0" guard. But %SELF_NEW% was staged via a CROSS-VOLUME
REM copy (it lived under %LOCALAPPDATA% while %~f0 is wherever the user clicked -
REM often a different drive), so an interrupted copy could leave a TRUNCATED but
REM NON-zero file that passed the size guard and got promoted onto the live
REM launcher -- a severed .bat that dies with `. was unexpected at this time` and
REM cannot mine or self-heal. TWO fixes: (1) :update_launcher_self now stages
REM BESIDE %~f0 (same volume = atomic rename, never a partial file), and (2) here
REM we RE-VERIFY %SELF_NEW%'s SHA-256 against the digest persisted at stage time
REM (%SELF_SHA%) BEFORE handing it to the promote helper. Any mismatch / missing
REM digest / hash failure -- DISCARD the staged file (+ its .sha) and fall through
REM to a normal startup on the GOOD live launcher (FAIL-CLOSED - never a brick).
if exist "%SELF_NEW%" (
  for %%S in ("%SELF_NEW%") do set "SELF_NEW_SZ=%%~zS"
  if "!SELF_NEW_SZ!"=="0" (
    REM Zero-byte staged file is anomalous: discard it, keep the running launcher.
    del /f /q "%SELF_NEW%" >nul 2>&1
    del /f /q "%SELF_SHA%" >nul 2>&1
  ) else (
    REM Re-verify the staged bytes against the digest persisted at stage time.
    set "SELF_NEW_WANT="
    if exist "%SELF_SHA%" set /p SELF_NEW_WANT=<"%SELF_SHA%"
    set "SELF_NEW_GOT="
    if defined SELF_NEW_WANT (
      for /f "usebackq delims=" %%h in (`powershell -NoProfile -Command "try { (Get-FileHash -Algorithm SHA256 -LiteralPath '%SELF_NEW%').Hash.ToLower() } catch { '' }"`) do set "SELF_NEW_GOT=%%h"
    )
    if not defined SELF_NEW_WANT (
      echo [%time%] launcher self-update: staged launcher has NO persisted digest - discarding it, keeping the running launcher ^(fail-closed^).
      del /f /q "%SELF_NEW%" >nul 2>&1
      del /f /q "%SELF_SHA%" >nul 2>&1
    ) else if not defined SELF_NEW_GOT (
      echo [%time%] launcher self-update: cannot re-hash the staged launcher ^(Get-FileHash failed^) - discarding it, keeping the running launcher ^(fail-closed^).
      del /f /q "%SELF_NEW%" >nul 2>&1
      del /f /q "%SELF_SHA%" >nul 2>&1
    ) else if /i not "!SELF_NEW_GOT!"=="!SELF_NEW_WANT!" (
      echo [%time%] [X] launcher self-update: staged launcher SHA-256 MISMATCH ^(got !SELF_NEW_GOT! want !SELF_NEW_WANT!^) - TRUNCATED/corrupt, discarding it. Keeping the running launcher ^(fail-closed, no brick^).
      del /f /q "%SELF_NEW%" >nul 2>&1
      del /f /q "%SELF_SHA%" >nul 2>&1
    ) else (
      echo [%time%] launcher self-update: a verified new launcher is staged ^(SHA-256 re-checked^) - applying via safe pre-spawn handoff, then relaunching.
      set "SELF_HELPER=%DIR%\csd-launcher-promote.cmd"
      set "SELF_CRUMB=%DIR%\csd-launcher-promote.log"
      set "SELF_PATH=%~f0"
      REM Build the helper line-by-line with SIMPLE quoting. We deliberately use a
      REM GOTO-based bounded retry (NOT a for/!flag! loop): a generated .cmd would
      REM need escaped delayed-expansion bangs, which are brittle and silently
      REM collapsed (an empirically-confirmed footgun) - exactly the kind of escape
      REM bug that bricks. The label form needs NO delayed expansion: %%TRIES%% is
      REM written literally and re-read fresh on each :promote_retry pass. The helper
      REM waits a few seconds (so our `exit /b 0` below lands first and our handle on
      REM %~f0 is released), backs up, then promotes with up to SELF_MAX_PROMOTE
      REM move attempts. On a persistently-failing move it parks the staged file as
      REM .fail and relaunches the OLD launcher (so the rig keeps mining and the
      REM promote can never re-fire forever). It checks the relaunch and leaves a
      REM breadcrumb on failure instead of blindly exiting with no process.
      REM NOTE: a single-% token (e.g. %*) is expanded HERE by the parent and baked
      REM into the helper as the original args; a double-% token (%%SELF_PATH%%,
      REM %%TRIES%%, %%date%%) stays literal so it is evaluated by the HELPER at run
      REM time. %%~f0 therefore = the helper's own path (self-delete).
      REM The paths are never baked in. As text in a file they lose a "%", and every
      REM letter that the console's code page does not have; then this launcher would
      REM never start again. The helper takes them from the environment, and always
      REM INSIDE quotes: a ")" in a path would end a block, and a "&" would split the
      REM line. That is why the two "start" lines say "cmd /c call".
      > "!SELF_HELPER!" echo @echo off
      >>"!SELF_HELPER!" echo ping -n 4 127.0.0.1 ^>nul
      >>"!SELF_HELPER!" echo copy /Y "%%SELF_PATH%%" "%%SELF_PATH%%.bak" ^>nul 2^>^&1
      >>"!SELF_HELPER!" echo set "TRIES=0"
      >>"!SELF_HELPER!" echo :promote_retry
      >>"!SELF_HELPER!" echo set /a TRIES+=1
      >>"!SELF_HELPER!" echo move /Y "%%SELF_NEW%%" "%%SELF_PATH%%" ^>nul 2^>^&1
      >>"!SELF_HELPER!" echo if not errorlevel 1 goto promote_ok
      >>"!SELF_HELPER!" echo if %%TRIES%% GEQ %SELF_MAX_PROMOTE% goto promote_fail
      >>"!SELF_HELPER!" echo ping -n 3 127.0.0.1 ^>nul
      >>"!SELF_HELPER!" echo goto promote_retry
      >>"!SELF_HELPER!" echo :promote_ok
      >>"!SELF_HELPER!" echo del /f /q "%%SELF_SHA%%" ^>nul 2^>^&1
      >>"!SELF_HELPER!" echo start "" cmd /c call "%%SELF_PATH%%" %*
      >>"!SELF_HELPER!" echo if errorlevel 1 ^(^> "%%SELF_CRUMB%%" echo [promote] relaunch of UPDATED launcher failed at %%date%% %%time%% - rerun mine-auto.bat manually.^)
      >>"!SELF_HELPER!" echo goto promote_done
      >>"!SELF_HELPER!" echo :promote_fail
      >>"!SELF_HELPER!" echo move /Y "%%SELF_NEW%%" "%%SELF_NEW%%.fail" ^>nul 2^>^&1
      >>"!SELF_HELPER!" echo del /f /q "%%SELF_SHA%%" ^>nul 2^>^&1
      >>"!SELF_HELPER!" echo ^> "%%SELF_CRUMB%%" echo [promote] promote-move FAILED after %SELF_MAX_PROMOTE% attempts at %%date%% %%time%% - staged file parked as .fail; mining on the OLD launcher.
      >>"!SELF_HELPER!" echo start "" cmd /c call "%%SELF_PATH%%" %*
      >>"!SELF_HELPER!" echo :promote_done
      >>"!SELF_HELPER!" echo del /f /q "%%~f0" ^>nul 2^>^&1
      REM Launch the helper detached and exit immediately so our file is free. It gets a
      REM window of its own, and not /b: Windows Terminal before version 1.17 closes a
      REM window as soon as its first program ends, and the helper would end with it. Then
      REM this launcher would never come back, not even when it is started again.
      start "" /min cmd /c ""!SELF_HELPER!""
      exit /b 0
    )
  )
)

REM Run an update check immediately so we start on the latest published build.
call :update_check

:loop
REM --- fast path: keep the miners alive with escalating backoff ---
if not "!INSTALLED!"=="none" (
  tasklist /FI "IMAGENAME eq %EXE%" 2>nul | find /I "%EXE%" >nul
  if errorlevel 1 (
    REM No miner process is running.
    if !RESTARTS! GEQ %MAX_RESTARTS% (
      if !BACKOFF!==0 ( set "BACKOFF=5" ) else ( set /a BACKOFF=!BACKOFF!*3 )
      if !BACKOFF! GTR 60 set "BACKOFF=60"
      echo [%time%] miners crash-looping ^(!RESTARTS! restarts^) - backing off !BACKOFF!s before retry.
      if !HOOK_FIRED!==0 ( call :run_crash_hook & set "HOOK_FIRED=1" )
      powershell -NoProfile -Command "Start-Sleep -Seconds !BACKOFF!"
    )
    echo [%time%] miners not running - restarting
    call :report_crash_logs
    call :start_miners
    set /a RESTARTS=!RESTARTS!+1
  ) else (
    REM Healthy this tick: decay the crash-loop state.
    if !RESTARTS! GTR 0 ( set "RESTARTS=0" & set "BACKOFF=0" & set "HOOK_FIRED=0" )
  )
)

REM --- slow path: poll for a new release every CHECK_MIN minutes ---
REM We tick every LIVE_SEC; accumulate elapsed seconds (ELAPSED is initialised
REM to 0 before the loop) and run the update check when we cross CHECK_MIN*60.
set /a ELAPSED=!ELAPSED!+%LIVE_SEC%
set /a UPDATE_EVERY=%CHECK_MIN%*60
if !ELAPSED! GEQ !UPDATE_EVERY! (
  set "ELAPSED=0"
  call :update_check
)

powershell -NoProfile -Command "Start-Sleep -Seconds %LIVE_SEC%"
goto loop

REM ============================================================
REM  Subroutines
REM ============================================================

:update_check
REM FIX #8: resolve the latest version from the releases/latest/download/ CDN
REM asset latest-version.txt, NOT api.github.com. The unauthenticated API caps at
REM 60 req/hr/IP, so ~20 rigs behind ONE public IP (a farm) get HTTP 403, an empty
REM tag, and the whole farm SILENTLY stops updating. The CDN download path has no
REM such per-IP limit. On offline/404 LATEST stays empty and we cleanly no-op
REM (keep mining) - we do NOT fall back to the rate-limited API.
set "LATEST="
REM With curl, like the other files. Invoke-WebRequest hands this file over as bytes, not
REM as text: the version became "48" (the code of "0"), and no update was ever seen.
for /f "usebackq delims=" %%v in (`curl -L -f -s -m 60 "https://github.com/%REPO%/releases/latest/download/latest-version.txt"`) do set "LATEST=%%v"
if not defined LATEST (
  if "!INSTALLED!"=="none" (
    REM Nothing runs yet: the network is not up, or GitHub is silent. Let the loop ask
    REM again at its next tick, and not after CHECK_MIN minutes.
    set /a ELAPSED=%CHECK_MIN%*60
    echo [%time%] no answer from GitHub about the latest version, so nothing is mining yet. Next try in %LIVE_SEC% s.
  ) else (
    echo [%time%] no answer from GitHub about the latest version. Next try in %CHECK_MIN% min.
  )
  goto :eof
)

REM Decide whether LATEST is newer than INSTALLED. Prefer the miner's OWN
REM check-update (one tested semver compare: 0.1.10 > 0.1.9). If the installed
REM binary is missing or predates the subcommand (first hardened update), fall
REM back to a plain string inequality.
set "DOUPDATE=0"
if exist "%BIN%" (
  "%BIN%" check-update --help >nul 2>&1
  if !errorlevel!==0 (
    REM Subcommand present: exit 0 means "update available".
    "%BIN%" check-update --current "!INSTALLED!" --latest "!LATEST!" >nul 2>&1
    if !errorlevel!==0 ( set "DOUPDATE=1" )
  ) else (
    if not "!LATEST!"=="!INSTALLED!" set "DOUPDATE=1"
  )
) else (
  if not "!LATEST!"=="!INSTALLED!" set "DOUPDATE=1"
)
if "!DOUPDATE!"=="0" goto :eof

echo [%time%] update: !INSTALLED! -^> !LATEST!  ^(verify, then swap + restart^)

REM 1. Download the new binary to a TEMP path - NEVER onto the live %BIN%.
set "NEWBIN=%BIN%.new"
if exist "!NEWBIN!" del /f /q "!NEWBIN!" >nul 2>&1
curl -L -f -o "!NEWBIN!" "https://github.com/%REPO%/releases/latest/download/%EXE%"
if not !errorlevel!==0 (
  echo [%time%] download failed; keeping current, will retry.
  if exist "!NEWBIN!" del /f /q "!NEWBIN!" >nul 2>&1
  goto :eof
)

REM 2. Look up the expected SHA-256 from the release SHA256SUMS.
set "WANT="
set "SUMS=%DIR%\SHA256SUMS.tmp"
if exist "!SUMS!" del /f /q "!SUMS!" >nul 2>&1
curl -L -f -s -o "!SUMS!" "https://github.com/%REPO%/releases/latest/download/SHA256SUMS"
if exist "!SUMS!" (
  REM SHA256SUMS lines are "<hex>  <filename>" (sha256sum style; field 1 = 64-hex
  REM digest, field 2 = filename, optionally "*"-prefixed for binary mode). The
  REM published file is generated by Linux `sha256sum` and is LF-ONLY. Do NOT use
  REM `findstr /e` here: /e only recognises CRLF line ends, so on the real LF-only
  REM file it matches NOTHING -> WANT stays empty -> FIX #9 refuses EVERY update ->
  REM the whole Windows fleet freezes. Use PowerShell instead (LF-safe), mirroring
  REM the HiveOS/Linux awk `$2==a || $2=="*"a {print $1}`: select the line whose
  REM EXACT filename field equals %EXE% (so csd-pool-miner-cpu.exe never matches a
  REM csd-pool-miner-linux-cpu line, a .sig, etc.) and emit its 64-hex digest. Any
  REM not-found / empty / malformed (non-64-hex) result -> empty WANT -> fail-closed.
  for /f "usebackq delims=" %%a in (`powershell -NoProfile -Command "$a='%EXE%'; $h=''; foreach($ln in (Get-Content -LiteralPath '!SUMS!')){ $p=@($ln -split '\s+' ^| Where-Object { $_ -ne '' }); if($p.Count -ge 2 -and ($p[1] -eq $a -or $p[1] -eq ('*'+$a)) -and $p[0] -match '^[0-9A-Fa-f]{64}$'){ $h=$p[0]; break } }; $h"`) do set "WANT=%%a"
  del /f /q "!SUMS!" >nul 2>&1
)

REM 3. Verify before swapping. Prefer the TRUSTED running %BIN%'s verify-file -
REM    never let the just-downloaded staged binary verify itself (a malicious
REM    download would pass its own check). FIX C-2: if %BIN% is absent or PREDATES
REM    the verify-file subcommand (a pre-v0.1.8 binary), fall back to PowerShell
REM    Get-FileHash as the OS trusted verifier - mirroring sibling mine-all-gpus.bat
REM    and the Linux launchers' sha256sum fallback - so a pre-verify-file rig can
REM    still verify + auto-advance instead of freezing forever on the old binary.
REM FIX #9: FAIL CLOSED. No SHA256SUMS (or %EXE% not listed), a hash mismatch, or
REM no usable verifier at all REFUSE the update and keep whatever %BIN% exists.
REM Live releases (v0.1.7+) always publish SHA256SUMS, so a missing one is
REM anomalous, not routine. We NEVER swap in an unverified binary.
if not defined WANT (
  echo [%time%] [X] refusing unverified update: no SHA256SUMS published ^(or %EXE% not listed in it^). Keeping the running binary.
  del /f /q "!NEWBIN!" >nul 2>&1
  goto :eof
)
set "VERIFIED=0"
if exist "%BIN%" (
  "%BIN%" verify-file --help >nul 2>&1
  if !errorlevel!==0 (
    "%BIN%" verify-file "!NEWBIN!" "!WANT!" >nul 2>&1
    if !errorlevel!==0 ( set "VERIFIED=1" ) else (
      echo [%time%] [X] SHA-256 verify FAILED for %EXE% - discarding it, keeping the running binary.
      del /f /q "!NEWBIN!" >nul 2>&1
      goto :eof
    )
  )
)
if "!VERIFIED!"=="0" (
  REM No trusted running-binary verifier (first install, or %BIN% predates
  REM verify-file). Use PowerShell Get-FileHash as the OS verifier. FAIL CLOSED if
  REM it is unavailable (empty hash) or the digest does not match.
  set "GOT="
  for /f "usebackq delims=" %%h in (`powershell -NoProfile -Command "try { (Get-FileHash -Algorithm SHA256 -LiteralPath '!NEWBIN!').Hash.ToLower() } catch { '' }"`) do set "GOT=%%h"
  if not defined GOT (
    echo [%time%] [X] refusing unverified update: have a SHA256SUMS digest but no usable verifier ^(no verify-file, Get-FileHash failed^). Keeping current.
    del /f /q "!NEWBIN!" >nul 2>&1
    goto :eof
  )
  if /i not "!GOT!"=="!WANT!" (
    echo [%time%] [X] SHA-256 verify FAILED for %EXE% ^(got !GOT! want !WANT!^) - discarding it.
    del /f /q "!NEWBIN!" >nul 2>&1
    goto :eof
  )
)

REM 4. Verified (or verify intentionally skipped): stop miners + relay, atomically
REM    swap the temp onto the live path, restart (relay re-launched by start_miners).
taskkill /IM "%EXE%" /F >nul 2>&1
REM SP2: also stop the relay so it is re-launched cleanly by :start_miners.
taskkill /IM "%RELAY_EXE%" /F >nul 2>&1
move /Y "!NEWBIN!" "%BIN%" >nul
if not !errorlevel!==0 (
  echo [%time%] [X] could not swap in the new binary; keeping current.
  if exist "!NEWBIN!" del /f /q "!NEWBIN!" >nul 2>&1
  goto :eof
)
set "INSTALLED=!LATEST!"
set "RESTARTS=0"
set "BACKOFF=0"
set "HOOK_FIRED=0"
call :start_miners
echo [%time%] now mining !INSTALLED! (build: %VARIANT%).
REM Best-effort: also refresh THIS launcher (stage a verified copy for the next
REM start). Runs AFTER mining is back up so it can never delay the restart; it is
REM fail-closed + no-brick (stages only - the actual promote happens via the safe
REM startup trampoline on the next run, never mid-loop).
call :update_launcher_self
goto :eof

REM -- Launcher self-update: download THIS launcher, VERIFY it with a TRUSTED
REM    verifier, and STAGE it at %SELF_NEW% for the no-brick startup trampoline to
REM    promote on the next run. We never replace %~f0 here mid-loop (that derails
REM    the running cmd). FAIL-CLOSED at every step: a download failure, a missing/
REM    unlisted SHA256SUMS entry, a hash mismatch, or no usable verifier all leave
REM    NO staged file (and delete any partial), so the running + on-disk launcher
REM    are untouched. Mirrors mine-auto.sh update_launcher_self.
:update_launcher_self
REM 1. Download the candidate launcher to a temp (NEVER onto %~f0 / %SELF_NEW%
REM    directly until verified). Use a scratch name, promote to %SELF_NEW% only
REM    after verify so a half-download is never seen as "staged" by the trampoline.
REM    CRITICAL (the brick fix): stage BESIDE %~f0 - i.e. on the SAME volume as the
REM    live launcher - NOT under %DIR% (=%LOCALAPPDATA%). The installer puts this
REM    .bat wherever the user clicked, often a DIFFERENT drive than %LOCALAPPDATA%;
REM    a %DIR%->%SELF_NEW% move then crosses volumes and degrades to a non-atomic
REM    copy+delete, so an interrupted copy can leave a TRUNCATED-but-non-zero
REM    %SELF_NEW% that the old trampoline promoted onto the live launcher = brick.
REM    A per-run %RANDOM% suffix avoids colliding with a concurrent run's scratch.
REM    Mirrors mine-auto.sh (which stages $SELF_PATH.new.$$ next to itself).
set "SELF_DL=%~f0.dl.%RANDOM%"
if exist "!SELF_DL!" del /f /q "!SELF_DL!" >nul 2>&1
curl -L -f -o "!SELF_DL!" "https://github.com/%REPO%/releases/latest/download/%SELF_NAME%"
if not !errorlevel!==0 (
  echo [%time%] launcher self-update: download failed; keeping current launcher.
  if exist "!SELF_DL!" del /f /q "!SELF_DL!" >nul 2>&1
  goto :eof
)

REM 2. Expected SHA-256 from the SAME release SHA256SUMS, keyed by %SELF_NAME%
REM    (LF-safe PowerShell selector, mirroring the binary path; empty => fail-closed).
set "SELF_WANT="
set "SELF_SUMS=%DIR%\SHA256SUMS.lself"
if exist "!SELF_SUMS!" del /f /q "!SELF_SUMS!" >nul 2>&1
curl -L -f -s -o "!SELF_SUMS!" "https://github.com/%REPO%/releases/latest/download/SHA256SUMS"
if exist "!SELF_SUMS!" (
  for /f "usebackq delims=" %%a in (`powershell -NoProfile -Command "$a='%SELF_NAME%'; $h=''; foreach($ln in (Get-Content -LiteralPath '!SELF_SUMS!')){ $p=@($ln -split '\s+' ^| Where-Object { $_ -ne '' }); if($p.Count -ge 2 -and ($p[1] -eq $a -or $p[1] -eq ('*'+$a)) -and $p[0] -match '^[0-9A-Fa-f]{64}$'){ $h=$p[0]; break } }; $h"`) do set "SELF_WANT=%%a"
  del /f /q "!SELF_SUMS!" >nul 2>&1
)
if not defined SELF_WANT (
  echo [%time%] launcher self-update: no SHA256SUMS entry for %SELF_NAME% - refusing ^(keeping current launcher^).
  del /f /q "!SELF_DL!" >nul 2>&1
  goto :eof
)

REM 3. Verify the temp with a TRUSTED verifier (never let the download verify
REM    itself). Prefer the freshly-swapped %BIN% verify-file; else PowerShell
REM    Get-FileHash (OS verifier). FAIL-CLOSED on mismatch or no verifier.
set "SELF_VERIFIED=0"
if exist "%BIN%" (
  "%BIN%" verify-file --help >nul 2>&1
  if !errorlevel!==0 (
    "%BIN%" verify-file "!SELF_DL!" "!SELF_WANT!" >nul 2>&1
    if !errorlevel!==0 ( set "SELF_VERIFIED=1" ) else (
      echo [%time%] launcher self-update: SHA-256 verify FAILED for %SELF_NAME% - discarding, keeping current launcher.
      del /f /q "!SELF_DL!" >nul 2>&1
      goto :eof
    )
  )
)
if "!SELF_VERIFIED!"=="0" (
  set "SELF_GOT="
  for /f "usebackq delims=" %%h in (`powershell -NoProfile -Command "try { (Get-FileHash -Algorithm SHA256 -LiteralPath '!SELF_DL!').Hash.ToLower() } catch { '' }"`) do set "SELF_GOT=%%h"
  if not defined SELF_GOT (
    echo [%time%] launcher self-update: have a digest but no usable verifier - refusing.
    del /f /q "!SELF_DL!" >nul 2>&1
    goto :eof
  )
  if /i not "!SELF_GOT!"=="!SELF_WANT!" (
    echo [%time%] launcher self-update: SHA-256 verify FAILED for %SELF_NAME% ^(got !SELF_GOT! want !SELF_WANT!^) - discarding.
    del /f /q "!SELF_DL!" >nul 2>&1
    goto :eof
  )
)

REM 4. Skip if the on-disk launcher already matches (no needless staging/churn).
set "SELF_CUR="
for /f "usebackq delims=" %%h in (`powershell -NoProfile -Command "try { (Get-FileHash -Algorithm SHA256 -LiteralPath '%~f0').Hash.ToLower() } catch { '' }"`) do set "SELF_CUR=%%h"
if /i "!SELF_CUR!"=="!SELF_WANT!" (
  del /f /q "!SELF_DL!" >nul 2>&1
  REM An older launcher that was staged before must not come back at the next start.
  del /f /q "%SELF_NEW%" >nul 2>&1
  del /f /q "%SELF_SHA%" >nul 2>&1
  goto :eof
)

REM 5. Promote the VERIFIED temp to the staged slot %SELF_NEW%. Because %SELF_DL%
REM    and %SELF_NEW% now BOTH sit beside %~f0 (same volume), this is a true atomic
REM    rename, NOT a cross-volume copy - %SELF_NEW% is therefore either absent or
REM    byte-complete, never truncated. We FIRST persist the wanted digest to
REM    %SELF_SHA% so the startup trampoline can RE-VERIFY %SELF_NEW% before promoting
REM    it (defence in depth: even if some future bug truncates the staged file, the
REM    trampoline's SHA re-check rejects it and keeps the good live launcher). The
REM    trampoline applies it on the NEXT run, before anything is spawned.
del /f /q "%SELF_SHA%" >nul 2>&1
> "%SELF_SHA%" echo !SELF_WANT!
move /Y "!SELF_DL!" "%SELF_NEW%" >nul
if !errorlevel!==0 (
  echo [%time%] launcher self-update: staged verified %SELF_NAME% ^(+digest^) - it will be re-verified and applied on the next launcher start ^(no-brick^).
) else (
  echo [%time%] launcher self-update: could not stage new launcher; keeping current.
  if exist "!SELF_DL!" del /f /q "!SELF_DL!" >nul 2>&1
  del /f /q "%SELF_SHA%" >nul 2>&1
)
goto :eof

:report_crash_logs
REM Surface WHY the miners are not running: tail the newest gpu*-log\stdout.log so
REM the operator sees the crash reason, then print an actionable re-run hint naming
REM the running build. MESSAGE-ONLY (no auto-swap of the build), mirroring mine-auto.sh.
set "NEWEST="
for /f "usebackq delims=" %%L in (`powershell -NoProfile -Command "$f=Get-ChildItem -Path '%DIR%\gpu*-log\stdout.log' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1; if($f){$f.FullName}"`) do set "NEWEST=%%L"
if defined NEWEST (
  echo [%time%] last miner output ^(!NEWEST!^):
  powershell -NoProfile -Command "if(Test-Path -LiteralPath '!NEWEST!'){ Get-Content -LiteralPath '!NEWEST!' -Tail 8 | ForEach-Object { '    | ' + $_ } }"
)
echo [%time%] the %VARIANT% build keeps exiting - re-run with a different build: nvidia ^| amd ^| cpu
echo [%time%]   e.g.  mine-auto.bat nvidia   ^(or amd, or cpu^)
goto :eof

:start_miners
REM The relay is off by default: then we only say so. With CSD_RELAY=1:
REM SP2: launch csd-relay-node FIRST at lowest priority (/LOW), detached (/B).
REM Resource cap: /LOW = Windows below-normal priority class (closest to nice 19).
REM The relay has no GPU affinity API on Windows; it runs on whatever cores the
REM scheduler assigns, but /LOW ensures it never preempts the miner threads.
REM
REM Guard: if the relay is already running, tasklist will show it; skip re-launch.
REM (Avoids double-launch on crash-restart of mine-auto.bat.)
if not defined RELAY_ON (
  echo [%time%] relay: off. Mining does not need it. ^(CSD_RELAY=1 turns it on.^)
) else if exist "!RELAY_BIN!" (
  tasklist /FI "IMAGENAME eq %RELAY_EXE%" 2>nul | find /I "%RELAY_EXE%" >nul
  if not errorlevel 1 (
    echo [%time%] SP2: relay already running - skipping re-launch.
  ) else (
    echo [%time%] SP2: launching csd-relay-node /LOW /B because CSD_RELAY=1. Mining does not need it, and it can download several GB a day.
    if not exist "!RELAY_DATADIR!" mkdir "!RELAY_DATADIR!"
    if not exist "!RELAY_PUSH_PEERS!" type nul > "!RELAY_PUSH_PEERS!"
    REM Relay wallet, if absent, is generated with:
    REM   csd-relay-node.exe wallet new --out "!RELAY_WALLET!"
    if not exist "!RELAY_WALLET!" (
      echo [%time%] SP2: WARNING - relay wallet not found at !RELAY_WALLET!. Relay may fail to start.
      echo [%time%] SP2: Run: "!RELAY_BIN!" wallet new --out "!RELAY_WALLET!"
    )
    set "CSD_RELAY_BLACKLIST_ADDR20=!RELAY_BLACKLIST!"
    set "CSD_BLACKLIST_URL=https://lisens.yamaduo.no/blacklist"
    set "CSD_CANONICAL_TIP_URL=https://explorer.computesubstrate.org"
    set "CSD_CANON_REORG_AHEAD=7"
    start "CSD relay-node (SP2)" /LOW /B "!RELAY_BIN!" ^
      node ^
      --rpc 127.0.0.1:18645 ^
      --datadir "!RELAY_DATADIR!" ^
      --wallet "!RELAY_WALLET!" ^
      --push-peers-file "!RELAY_PUSH_PEERS!" ^
      --peer-seeds /ip4/141.94.163.242/tcp/18007/p2p/12D3KooWKGhuUhAwGDf3MtqL581h3gttvFg9Z2p1ej9wFTdKfdSM,/ip4/135.125.170.218/tcp/18007/p2p/12D3KooWSDqQj345ir2Ak5TUKHMn3wPTNsdJCbfPVq66aac29nKt,/ip4/57.129.84.73/tcp/18007/p2p/12D3KooWLydGAnXtXH4L37gVZWohAZNvKdFgHwVN4nhUzgrvX8cW,/ip4/158.69.116.36/tcp/17999/p2p/12D3KooWHKcjL8M5snr3GniC8xRtGJGbGhPSdGiqtZNRz6UFj1t3,/ip4/145.239.0.111/tcp/17999/p2p/12D3KooWFsHa5ifqK45Fjd8cYnDkVDN8R8MfjfiETNpEqnbGAEez ^
      --p2p-listen /ip4/0.0.0.0/tcp/18644 ^
      >> "!RELAY_LOG!" 2>&1
    echo [%time%] SP2: csd-relay-node started ^(log: !RELAY_LOG!^)
  )
) else (
  echo [%time%] SP2: !RELAY_BIN! not found - relay not started. No release contains one for Windows.
)
REM Spawn one miner window per device index in DEVLIST.
for %%i in (!DEVLIST!) do start "CSD miner GPU %%i (!INSTALLED!)" "%BIN%" --address !ADDR! --device %%i !GPU_ARG! --log-dir "%DIR%\gpu%%i-log"
goto :eof

:run_crash_hook
if defined CSD_ON_CRASH (
  if exist "!CSD_ON_CRASH!" (
    echo [%time%] running CSD_ON_CRASH hook: !CSD_ON_CRASH!
    call "!CSD_ON_CRASH!"
  ) else (
    echo [%time%] CSD_ON_CRASH set but "!CSD_ON_CRASH!" not found - skipping.
  )
)
goto :eof
