#!/bin/bash
# Contract tests for images/rust/start-rust: the SteamCMD verdict and the
# panel-console bridge.
#
# Both defects these pin down were invisible from the console:
#
#   - "SteamCMD update OK." was printed whenever RustDedicated existed, which is
#     every boot after the first, so a failed update ("Failed updating depot
#     258552 ... (Read Failed) (Corrupt game files)") booted the old build and
#     said it was current (tickets 4038, 4683, 4785).
#   - The console bridge ended at the first end-of-file on stdin, after which
#     panel commands and the egg's stop command `quit` went nowhere and every
#     Stop/Restart hung in "stopping" (tickets 4683, 4785).
#   - RustDedicated shared the container tty with the bridge and switched it to
#     non-canonical mode with VMIN=0: every idle read was an "EOF", and after
#     the first panel command nothing else was executed (ticket 5028).
#   - Every console command opened its own RCON connection, and RustDedicated
#     refuses a sixth one from the same address: in a burst of commands the
#     sixth and later were lost (ticket 5028).
#   - SteamCMD keeps the last branch it was given. Back on public the script
#     passed no -beta at all, so a server that had tried staging or new-engine
#     stayed on it for good while the panel said public (ticket 6059).
#   - A TERM during `wait -n -p` left the variable unset, set -u killed the
#     script and the container went down while the server was still saving.
#
# The functions are lifted out of the shipped script by marker, so the tests
# cover the code that ships. The one edit made to the lifted text is
# /home/container -> the sandbox.
#
# Run: bash images/rust/start-rust.test.sh
# Wired into the `test` job in .github/workflows/build.yml.

set -u

SCRIPT="$(cd "$(dirname -- "$0")" && pwd)/start-rust"
FAILED=0
SANDBOX="$(mktemp -d)"
PIDS=()

cleanup() {
    local p
    for p in "${PIDS[@]}"; do kill "${p}" 2>/dev/null; done
    rm -rf "${SANDBOX}"
    return 0
}
trap cleanup EXIT

ok()   { printf '  ok   %s\n' "$1"; }
fail() { printf '  FAIL %s\n' "$1"; FAILED=1; }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1 (expected '$2', got '$3')"; fi; }
assert_has() { if grep -qE -- "$2" "$3" 2>/dev/null; then ok "$1"; else fail "$1 (no /$2/ in $3)"; sed 's/^/      | /' "$3" 2>/dev/null; fi; }
assert_not() { if grep -qE -- "$2" "$3" 2>/dev/null; then fail "$1 (/$2/ found in $3)"; sed 's/^/      | /' "$3"; else ok "$1"; fi; }

wait_for() { # <seconds> <command...>
    local end=$((SECONDS + $1)); shift
    while [ "${SECONDS}" -le "${end}" ]; do "$@" && return 0; sleep 0.1; done
    return 1
}

LIFTED="${SANDBOX}/lifted.sh"
: > "${LIFTED}"
for fn in rust_manifest_field rust_branch_differs rust_branch_args rust_framework rust_steam_failure rust_steam_update console_bridge_line console_tty_canon console_bridge start_bridge rust_launch rust_supervise; do
    if ! sed -n "/^${fn}() {/,/^}$/p" "${SCRIPT}" | grep -q .; then
        printf 'FATAL: could not lift %s out of %s\n' "${fn}" "${SCRIPT}"
        exit 1
    fi
    sed -n "/^${fn}() {/,/^}$/p" "${SCRIPT}" >> "${LIFTED}"
done
HOME_DIR="${SANDBOX}/home"
sed -i "s#/home/container#${HOME_DIR}#g" "${LIFTED}"

# ------------------------------------------------------------- SteamCMD ---
#
# A stand-in steamcmd.sh. Each call consumes the next scenario word from
# ${SANDBOX}/plan and acts it out: console lines, content_log lines and the app
# manifest, the three places the real client reports to.
cat > "${SANDBOX}/steamcmd.sh" <<'STUB'
#!/bin/bash
home="${STUB_HOME}"
printf '%s\n' "$*" >> "${STUB_HOME}/../calls"
step="$(head -n 1 "${STUB_HOME}/../plan")"; sed -i '1d' "${STUB_HOME}/../plan"
mkdir -p "${home}/steamapps" "${home}/Steam/logs"
manifest() { printf '"AppState"\n{\n\t"appid"\t\t"258550"\n\t"StateFlags"\t\t"%s"\n\t"buildid"\t\t"%s"\n}\n' "$1" "$2" > "${home}/steamapps/appmanifest_258550.acf"; }
case "${step}" in
    ok)
        manifest 4 26139947
        echo "Success! App '258550' fully installed."; exit 0 ;;
    uptodate)
        echo "Success! App '258550' already up to date."; exit 0 ;;
    corrupt)
        manifest 1158 25823813
        echo '[2026-10-23 09:22:57] AppID 258550 update canceled : Failed updating depot 258552 while reading chunk "4096" (Read Failed) (Corrupt game files) "/home/container/RustDedicated_Data/Managed/System.Data.dll"' >> "${home}/Steam/logs/content_log.txt"
        echo "Error! App '258550' state is 0x48E after update job."; exit 8 ;;
    missing)
        manifest 1062 25902425
        echo '[2026-10-22 11:00:00] AppID 258550 update canceled : Failed updating depot 258552 (Missing game files)' >> "${home}/Steam/logs/content_log.txt"
        echo "Error! App '258550' state is 0x426 after update job."; exit 8 ;;
    neterr)
        echo "ERROR! Failed to install app '258550' (No Connection)"; exit 8 ;;
    silent)
        exit 0 ;;
esac
STUB
chmod +x "${SANDBOX}/steamcmd.sh"

steam_case() { # <name> <plan words...> - runs rust_steam_update in a fresh volume
    local name="$1"; shift
    rm -rf "${HOME_DIR}" "${SANDBOX}/calls"
    mkdir -p "${HOME_DIR}/steamapps" "${HOME_DIR}/.tmp"
    printf '#!/bin/sh\n' > "${HOME_DIR}/RustDedicated"; chmod +x "${HOME_DIR}/RustDedicated"
    printf '"AppState"\n{\n\t"StateFlags"\t\t"4"\n\t"buildid"\t\t"25823813"\n}\n' > "${HOME_DIR}/steamapps/appmanifest_258550.acf"
    printf '%s\n' "$@" > "${SANDBOX}/plan"
    (
        export STUB_HOME="${HOME_DIR}" TMPDIR="${HOME_DIR}/.tmp" STEAMCMD_RETRY_SLEEP=0
        APPID=258550
        log() { printf '[rust] %s\n' "$*"; }
        . "${LIFTED}"
        RUST_VALIDATED=0
        rust_steam_update "${SANDBOX}/steamcmd.sh" "${VALIDATE_IN:-0}"
        printf 'rc=%s validated=%s\n' "$?" "${RUST_VALIDATED}"
    ) > "${SANDBOX}/${name}.out" 2>&1
}

printf 'SteamCMD verdict\n'

steam_case success ok
assert_has "a real update says OK and names both builds" 'SteamCMD update OK - build 25823813 -> 26139947' "${SANDBOX}/success.out"
assert_has "a real update returns success" 'rc=0 validated=0' "${SANDBOX}/success.out"

steam_case uptodate uptodate
assert_has "an up-to-date server says so" 'already on the latest build 25823813' "${SANDBOX}/uptodate.out"

# The 4683 shape: the update fails, RustDedicated is still on disk. The old code
# printed "SteamCMD update OK." here.
steam_case corrupt_then_ok corrupt ok
assert_has "a corrupt-files failure is reported with Steam's own reason" 'attempt 1 FAILED \(exit 8\): AppID 258550 update canceled : Failed updating depot 258552.*Corrupt game files' "${SANDBOX}/corrupt_then_ok.out"
assert_has "it is retried with validate" 'retrying once with validate' "${SANDBOX}/corrupt_then_ok.out"
assert_eq  "the retry passes validate to SteamCMD" "validate" "$(sed -n 2p "${SANDBOX}/calls" | grep -o 'validate' | head -n 1)"
assert_eq  "the first run did not validate" "" "$(sed -n 1p "${SANDBOX}/calls" | grep -o 'validate')"
assert_has "after the validate retry the update succeeds and the framework is re-applied" 'rc=0 validated=1' "${SANDBOX}/corrupt_then_ok.out"

steam_case corrupt_always corrupt corrupt corrupt corrupt corrupt
assert_not "a failed update never claims OK" 'update OK' "${SANDBOX}/corrupt_always.out"
assert_has "a failed update says it is booting the old build" 'SteamCMD update FAILED .* starting the build already on disk \(buildid 25823813\)' "${SANDBOX}/corrupt_always.out"
assert_eq  "the validate retry happens once, on top of the normal attempts" "4" "$(wc -l < "${SANDBOX}/calls" | tr -d ' ')"
assert_has "a failed update returns failure" 'rc=1' "${SANDBOX}/corrupt_always.out"

steam_case missing_then_ok missing ok
assert_has "missing game files get the same validate retry" 'retrying once with validate' "${SANDBOX}/missing_then_ok.out"

steam_case neterr neterr neterr neterr
assert_has "a network failure is reported as such" 'FAILED \(exit 8\): ERROR! Failed to install app' "${SANDBOX}/neterr.out"
assert_not "a network failure is not retried with validate" 'retrying once with validate' "${SANDBOX}/neterr.out"
assert_eq  "a network failure uses the normal three attempts" "3" "$(wc -l < "${SANDBOX}/calls" | tr -d ' ')"

steam_case silent silent silent silent
assert_has "a run that never reports success is a failure" 'did not report success' "${SANDBOX}/silent.out"
assert_not "a run that never reports success never claims OK" 'update OK' "${SANDBOX}/silent.out"

# Staging clean-up proper: the directory must be gone before the second run.
rm -rf "${HOME_DIR}"; mkdir -p "${HOME_DIR}/steamapps/downloading/258550" "${HOME_DIR}/.tmp"
printf 'x' > "${HOME_DIR}/steamapps/downloading/258550/chunk"
printf '#!/bin/sh\n' > "${HOME_DIR}/RustDedicated"; chmod +x "${HOME_DIR}/RustDedicated"
printf '%s\n' corrupt ok > "${SANDBOX}/plan"; rm -f "${SANDBOX}/calls"
(
    export STUB_HOME="${HOME_DIR}" TMPDIR="${HOME_DIR}/.tmp" STEAMCMD_RETRY_SLEEP=0
    APPID=258550; log() { :; }; . "${LIFTED}"; rust_steam_update "${SANDBOX}/steamcmd.sh" 0
) >/dev/null 2>&1
assert_eq "steamapps/downloading/<appid> is removed for the validate retry" "gone" "$([ -d "${HOME_DIR}/steamapps/downloading/258550" ] && echo present || echo gone)"

# --------------------------------------------------------------- branch ---

printf 'Steam branch\n'

branch_case() { # <STEAM_BRANCH> <BetaKey in the manifest, - for none, ! for no manifest>
    rm -rf "${HOME_DIR}"; mkdir -p "${HOME_DIR}/steamapps"
    if [ "$2" != "!" ]; then
        {
            printf '"AppState"\n{\n\t"StateFlags"\t\t"4"\n\t"UserConfig"\n\t{\n'
            [ "$2" = "-" ] || printf '\t\t"BetaKey"\t\t"%s"\n' "$2"
            printf '\t}\n}\n'
        } > "${HOME_DIR}/steamapps/appmanifest_258550.acf"
    fi
    (
        APPID=258550; BRANCH="$1"
        log() { printf '[rust] %s\n' "$*"; }
        . "${LIFTED}"
        rust_branch_args | paste -sd' '
    )
}

assert_eq  "leaving new-engine asks for public by name" "-beta public" "$(branch_case public new-engine)"
assert_eq  "leaving staging does too" "-beta public" "$(branch_case public staging)"
assert_eq  "a server that never left public gets no flag" "" "$(branch_case public -)"
assert_eq  "one that already went back gets no flag" "" "$(branch_case public public)"
assert_eq  "nor does a fresh install" "" "$(branch_case public '!')"
assert_eq  "a chosen branch is passed as is" "-beta new-engine" "$(branch_case new-engine -)"
assert_eq  "from one branch to another" "-beta staging" "$(branch_case staging new-engine)"

# A branch picked in the panel takes effect even with AUTO_UPDATE=0, and the
# framework goes back on top of the new files even with FRAMEWORK_UPDATE=0.
switch_case() { # <branch> <BetaKey> -> validated=<RUST_VALIDATED> forced=<FORCE_VALIDATE>
    branch_case "$1" "$2" > /dev/null
    (
        APPID=258550; BRANCH="$1"; FORCE_VALIDATE=0; RUST_VALIDATED=0; PENDING_FILE="${SANDBOX}/pending"
        log() { printf '[rust] %s\n' "$*"; }
        . "${LIFTED}"
        eval "$(sed -n '/^if rust_branch_differs; then$/,/^fi$/p' "${SCRIPT}")" > "${SANDBOX}/switch.out"
        printf 'forced=%s validated=%s\n' "${FORCE_VALIDATE}" "${RUST_VALIDATED}"
    )
}
assert_eq  "back to public forces the update" "forced=1 validated=1" "$(switch_case public new-engine)"
assert_has "and the console names both branches" 'new-engine -> public' "${SANDBOX}/switch.out"
assert_eq  "so does leaving public" "forced=1 validated=1" "$(switch_case new-engine -)"
assert_eq  "the same branch forces nothing" "forced=0 validated=0" "$(switch_case public -)"
assert_eq  "nor does the same beta" "forced=0 validated=0" "$(switch_case staging staging)"
assert_eq  "nor an install without a manifest" "forced=0 validated=0" "$(switch_case staging '!')"

framework_case() { # <branch> <framework>
    (
        BRANCH="$1"; FRAMEWORK="$2"
        log() { printf '[rust] %s\n' "$*"; }
        . "${LIFTED}"
        rust_framework 2> "${SANDBOX}/framework.err"
    )
}

assert_eq  "new-engine never gets the regular Oxide" "vanilla" "$(framework_case new-engine oxide)"
assert_has "the console says why" 'oxide.*new-engine' "${SANDBOX}/framework.err"
assert_eq  "nor the regular Carbon" "vanilla" "$(framework_case new-engine carbon)"
assert_eq  "vanilla on new-engine is left alone" "vanilla" "$(framework_case new-engine vanilla)"
assert_eq  "and says nothing" "" "$(cat "${SANDBOX}/framework.err")"
assert_eq  "public keeps its Oxide" "oxide" "$(framework_case public oxide)"
assert_eq  "staging keeps its Carbon" "carbon" "$(framework_case staging carbon)"

# ------------------------------------------------------- whole boots ---
#
# The shipped script from the top to "4. Performance", run boot after boot in
# one volume with SteamCMD, curl and unzip stubbed. The stub does what the real
# client does on a branch switch: it writes the new BetaKey first, so an update
# that dies half way leaves a manifest that already names the new branch over a
# mix of files.

printf 'Boot after boot\n'

BOOT="${SANDBOX}/boot.sh"
sed -e '/^# 4\. Performance/,$d' -e "s#/usr/local/lib/pterohost#$(cd "$(dirname -- "$0")/../../shared" && pwd)#g" \
    -e "s#/home/container#${HOME_DIR}#g" "${SCRIPT}" > "${BOOT}"
mkdir -p "${SANDBOX}/steam" "${SANDBOX}/bootbin"
cat > "${SANDBOX}/steam/steamcmd.sh" <<'STUB'
#!/bin/bash
case "$*" in *app_update*) ;; *) exit 0 ;; esac
printf '%s\n' "$*" >> "${STUB_HOME}/../calls"
step="$(head -n 1 "${STUB_HOME}/../plan")"; sed -i '1d' "${STUB_HOME}/../plan"
acf="${STUB_HOME}/steamapps/appmanifest_258550.acf"
key="$(sed -n -E 's/.*"BetaKey"[[:space:]]+"([^"]*)".*/\1/p' "${acf}" 2>/dev/null | head -n 1)"
while [ $# -gt 0 ]; do [ "$1" = "-beta" ] && key="$2"; shift; done
flags=4; [ "${step}" = "ok" ] || flags=1062
{ printf '"AppState"\n{\n\t"StateFlags"\t\t"%s"\n\t"buildid"\t\t"1"\n' "${flags}"
  [ -z "${key}" ] || printf '\t"UserConfig"\n\t{\n\t\t"BetaKey"\t\t"%s"\n\t}\n' "${key}"; printf '}\n'; } > "${acf}"
if [ "${step}" = "ok" ]; then
    mkdir -p "${STUB_HOME}/RustDedicated_Data/Managed"
    printf 'steam:%s' "${key:-public}" > "${STUB_HOME}/RustDedicated_Data/Managed/Assembly-CSharp.dll"
    echo "Success! App '258550' fully installed."; exit 0
fi
echo "Error! App '258550' state is 0x426 after update job."; exit 8
STUB
cat > "${SANDBOX}/bootbin/curl" <<'STUB'
#!/bin/bash
[ -e "${STUB_HOME}/../nonet" ] && exit 22
while [ $# -gt 0 ]; do [ "$1" = "-o" ] && : > "$2"; shift; done
STUB
cat > "${SANDBOX}/bootbin/unzip" <<'STUB'
#!/bin/bash
mkdir -p "${STUB_HOME}/oxide" "${STUB_HOME}/RustDedicated_Data/Managed"
printf '+oxide' >> "${STUB_HOME}/RustDedicated_Data/Managed/Assembly-CSharp.dll"
: > "${STUB_HOME}/RustDedicated_Data/Managed/Oxide.Core.dll"
STUB
chmod +x "${SANDBOX}/steam/steamcmd.sh" "${SANDBOX}/bootbin/curl" "${SANDBOX}/bootbin/unzip"

new_volume() { # <framework> - a server on public that has already booted once
    rm -rf "${HOME_DIR}" "${SANDBOX}/calls" "${SANDBOX}/nonet"
    mkdir -p "${HOME_DIR}/steamapps" "${HOME_DIR}/RustDedicated_Data/Managed"
    printf '#!/bin/sh\n' > "${HOME_DIR}/RustDedicated"; chmod +x "${HOME_DIR}/RustDedicated"
    boot public "$1" 1 1 ok
}
boot() { # <branch> <framework> <AUTO_UPDATE> <FRAMEWORK_UPDATE> [SteamCMD plan...]
    local branch="$1" framework="$2" auto="$3" fw="$4"; shift 4
    rm -f "${SANDBOX}/calls"; printf '%s\n' "$@" > "${SANDBOX}/plan"
    env -i PATH="${SANDBOX}/bootbin:${PATH}" HOME="${HOME_DIR}" STUB_HOME="${HOME_DIR}" STEAMCMD_DIR="${SANDBOX}/steam" \
        STEAMCMD_RETRY_SLEEP=0 STEAMCMD_ATTEMPTS=1 STEAM_BRANCH="${branch}" MODDING_FRAMEWORK="${framework}" \
        AUTO_UPDATE="${auto}" FRAMEWORK_UPDATE="${fw}" VALIDATE="${VALIDATE_IN:-0}" bash "${BOOT}" > "${SANDBOX}/boot.out" 2>&1
}
calls() { sed -e "s#${HOME_DIR}#HOME#g" "${SANDBOX}/calls" 2>/dev/null | paste -sd'|'; }
dll() { cat "${HOME_DIR}/RustDedicated_Data/Managed/Assembly-CSharp.dll" 2>/dev/null || echo missing; }
CALL="+@ShutdownOnFailedCommand 1 +@NoPromptForPassword 1 +force_install_dir HOME +login anonymous +app_update 258550"

# Nothing pending and the branch unchanged: the call SteamCMD has always had.
new_volume oxide
assert_eq "the first boot of a public server passes no flags" "${CALL} +quit" "$(calls)"
boot public oxide 1 1 ok
assert_eq "nor does an ordinary one" "${CALL} +quit" "$(calls)"
VALIDATE_IN=1 boot public oxide 1 1 ok
assert_eq "VALIDATE=1 adds validate and nothing else" "${CALL} validate +quit" "$(calls)"
boot public oxide 0 0
assert_eq "AUTO_UPDATE=0 calls nothing" "" "$(calls)"
boot staging oxide 1 1 ok; boot staging oxide 1 1 ok
assert_eq "a server already on staging passes its branch only" "${CALL} -beta staging +quit" "$(calls)"
boot staging oxide 1 1 fail; boot staging oxide 0 0
assert_eq "an ordinary failed update is not owed to the next boot" "" "$(calls)"

# The update dies during the switch.
new_volume oxide
boot staging oxide 0 0 fail
assert_eq "a branch switch is fetched even with AUTO_UPDATE=0" "${CALL} -beta staging validate +quit" "$(calls)"
boot staging oxide 0 0 ok
assert_eq "a switch that failed is repeated on the next boot" "${CALL} -beta staging validate +quit" "$(calls)"
assert_eq "with the framework back on top, FRAMEWORK_UPDATE=0 or not" "steam:staging+oxide" "$(dll)"
boot staging oxide 0 0
assert_eq "and once it has succeeded nothing more is owed" "" "$(calls)"

new_volume vanilla
boot new-engine vanilla 0 0 ok; boot public vanilla 0 0 fail; boot public vanilla 0 0 ok
assert_eq "the same for the way back to public" "steam:public" "$(dll)"

# Leaving Oxide deletes the patched assembly before SteamCMD restores it.
new_volume oxide
boot public vanilla 0 0 fail
assert_eq "leaving Oxide with Steam down leaves no assembly" "missing" "$(dll)"
boot public vanilla 0 0 ok
assert_eq "the next boot brings it back" "steam:public" "$(dll)"
boot public vanilla 0 0
assert_eq "once" "" "$(calls)"

# The game files arrived, the framework did not.
new_volume oxide
: > "${SANDBOX}/nonet"; boot staging oxide 0 0 ok
assert_eq "no Oxide when its download fails" "steam:staging" "$(dll)"
rm -f "${SANDBOX}/nonet"; boot staging oxide 0 0 ok
assert_eq "it is put on by the next boot" "steam:staging+oxide" "$(dll)"

# --------------------------------------------------------- console bridge ---
#
# RCON is stubbed: rcon_up is always true and rcon_send appends the command to
# a file, so "the server received it" is a line in that file.

printf 'Console bridge\n'

bridge_env() {
    log() { printf '[rust] %s\n' "$*"; }
    rcon_up() { return 0; }
    rcon_send() { printf '%s\n' "$1" >> "${SANDBOX}/rcon"; }
    . "${LIFTED}"
}

# 1. stdin closed outright. The old loop returned at once.
rm -f "${SANDBOX}/rcon"
( bridge_env; BRIDGE_EOF_SLEEP=0.1 console_bridge < /dev/null ) > "${SANDBOX}/closed.out" 2>&1 &
BP=$!; PIDS+=("${BP}")
sleep 1
assert_eq  "the bridge survives a closed stdin" "alive" "$(kill -0 "${BP}" 2>/dev/null && echo alive || echo dead)"
assert_eq  "a closed stdin is reported once, not once per poll" "1" "$(grep -c 'input stream closed' "${SANDBOX}/closed.out")"
kill "${BP}" 2>/dev/null; wait "${BP}" 2>/dev/null

# 2. Detach and re-attach: every writer of the stream goes away (EOF), then a
# new one arrives. A FIFO behaves exactly like that. Commands sent after the
# re-attach - `quit` above all - must still arrive.
rm -f "${SANDBOX}/rcon"; mkfifo "${SANDBOX}/stdin"
( bridge_env; BRIDGE_EOF_SLEEP=0.1 console_bridge < "${SANDBOX}/stdin" ) > "${SANDBOX}/fifo.out" 2>&1 &
BP=$!; PIDS+=("${BP}")
printf 'status\n' > "${SANDBOX}/stdin"
wait_for 5 grep -qx status "${SANDBOX}/rcon"
sleep 0.5
printf 'say hi\r\nquit' > "${SANDBOX}/stdin"
wait_for 5 grep -qx quit "${SANDBOX}/rcon"
assert_eq "commands before and after a detach both reach RCON" "status|say hi|quit" "$(paste -sd'|' "${SANDBOX}/rcon")"
assert_eq "the bridge is still running after the re-attach" "alive" "$(kill -0 "${BP}" 2>/dev/null && echo alive || echo dead)"
kill "${BP}" 2>/dev/null; wait "${BP}" 2>/dev/null

# 3. The supervisor: the server's exit code is passed through, a dead bridge is
# restarted while the server runs, and `quit` sent to the restarted bridge stops
# the server. The stub server exits 0 when RCON delivers `quit`.
cat > "${SANDBOX}/server.sh" <<'SRV'
#!/bin/bash
while ! grep -qx quit "$1" 2>/dev/null; do sleep 0.1; done
exit "${2:-0}"
SRV
chmod +x "${SANDBOX}/server.sh"

rm -f "${SANDBOX}/rcon" "${SANDBOX}/stdin"; mkfifo "${SANDBOX}/stdin"
exec 7<>"${SANDBOX}/stdin"
(
    bridge_env
    "${SANDBOX}/server.sh" "${SANDBOX}/rcon" 7 &
    SERVER_PID=$!
    printf '%s\n' "${SERVER_PID}" > "${SANDBOX}/server.pid"
    exec 3<"${SANDBOX}/stdin"
    start_bridge
    printf '%s\n' "${BRIDGE_PID}" > "${SANDBOX}/bridge.pid"
    rust_supervise
    printf 'EXIT_CODE=%s\n' "${EXIT_CODE}"
) > "${SANDBOX}/super.out" 2>&1 &
SP=$!; PIDS+=("${SP}")
wait_for 5 test -s "${SANDBOX}/bridge.pid"
kill -KILL "$(cat "${SANDBOX}/bridge.pid")" 2>/dev/null
wait_for 5 grep -q 'bridge stopped' "${SANDBOX}/super.out"
sleep 1.5
printf 'quit\n' >&7
wait_for 10 grep -q EXIT_CODE "${SANDBOX}/super.out"
assert_has "a killed bridge is restarted while the server runs" 'bridge stopped \(status 137\) - restarting it' "${SANDBOX}/super.out"
assert_has "quit through the restarted bridge stops the server" '^quit$' "${SANDBOX}/rcon"
assert_has "the server's own exit code comes out of the supervisor" '^EXIT_CODE=7$' "${SANDBOX}/super.out"
exec 7>&-

# 4. The container tty. RustDedicated's console used to open /dev/tty and set
# -icanon min 0 time 0, after which every idle read(2) returned 0 and the first
# panel command was the last one executed (ticket 5028). Under a real pty:
# rust_launch must leave the server without a controlling terminal and keep
# SERVER_PID pointing at it; the bridge must put the tty back into canonical
# mode and join a command that arrived in two pieces instead of running both
# halves. Needs python3 for the pty; skipped without it.
if command -v python3 >/dev/null 2>&1; then
    rm -f "${SANDBOX}/rcon" "${SANDBOX}/ttyprobe" "${SANDBOX}/stubpid" "${SANDBOX}/serverpid"
    cat > "${SANDBOX}/ttychild.sh" <<'CHILD'
cd "$1" || exit 1
log() { printf '[rust] %s\n' "$*" >> tty.log; }
rcon_up() { return 0; }
rcon_send() { printf '%s\n' "$1" >> rcon; }
. ./lifted.sh
stty -icanon min 0 time 0 -echo
rust_launch sh -c 'if (exec 9<>/dev/tty) 2>/dev/null; then echo tty; else echo none; fi > ttyprobe; echo $$ > stubpid'
wait "${SERVER_PID}"
printf '%s\n' "${SERVER_PID}" > serverpid
sleep 1
BRIDGE_EOF_SLEEP=0.1 console_bridge
CHILD
    cat > "${SANDBOX}/ttydrive.py" <<'DRIVE'
import os, pty, select, sys, termios, time
sandbox = sys.argv[1]
pid, master = pty.fork()
if pid == 0:
    os.execvp("bash", ["bash", os.path.join(sandbox, "ttychild.sh"), sandbox])
def pump(seconds):
    end = time.time() + seconds
    while time.time() < end:
        r, _, _ = select.select([master], [], [], 0.05)
        if r:
            try:
                os.read(master, 4096)
            except OSError:
                return
pump(0.5)
os.write(master, b"sta")          # lands while the tty is still -icanon min 0
pump(1.5)
os.write(master, b"tus\n")
pump(0.5)
os.write(master, b"oxide.version\n")
pump(0.5)
os.write(master, b"say hi\n")
pump(1.0)
canon = bool(termios.tcgetattr(master)[3] & termios.ICANON)
with open(os.path.join(sandbox, "canon"), "w") as f:
    f.write("icanon" if canon else "-icanon")
os.kill(pid, 9)
os.waitpid(pid, 0)
DRIVE
    timeout 20 python3 -I "${SANDBOX}/ttydrive.py" "${SANDBOX}" >/dev/null 2>&1
    assert_eq "rust_launch leaves the server without a controlling terminal" "none" "$(cat "${SANDBOX}/ttyprobe" 2>/dev/null)"
    assert_eq "SERVER_PID is the server itself, not a setsid wrapper" "$(cat "${SANDBOX}/stubpid" 2>/dev/null)" "$(cat "${SANDBOX}/serverpid" 2>/dev/null)"
    assert_eq "the bridge puts the tty back into canonical mode" "icanon" "$(cat "${SANDBOX}/canon" 2>/dev/null)"
    assert_eq "every command reaches RCON whole, a split one joined" "status|oxide.version|say hi" "$(paste -sd'|' "${SANDBOX}/rcon" 2>/dev/null)"
else
    printf '  skip tty bridge test: no python3\n'
fi

# 5. docker stop: tini delivers TERM, the trap forwards it to the server and the
# supervisor must keep waiting while the server saves. `wait -n -p` interrupted
# by a trapped signal leaves the variable unset, and set -u used to kill the
# script on the spot ("waited: unbound variable"), the container with it.
cat > "${SANDBOX}/saver.sh" <<'SRV'
#!/bin/bash
trap 'sleep 1; echo saved > "$1"; exit 0' TERM
while :; do sleep 0.1; done
SRV
chmod +x "${SANDBOX}/saver.sh"
rm -f "${SANDBOX}/saved"
(
    set -u
    bridge_env
    "${SANDBOX}/saver.sh" "${SANDBOX}/saved" &
    SERVER_PID=$!
    BRIDGE_PID=""
    trap 'kill -TERM "${SERVER_PID}" 2>/dev/null' TERM INT
    printf 'ready\n'
    rust_supervise
    printf 'EXIT_CODE=%s\n' "${EXIT_CODE}"
) > "${SANDBOX}/stop.out" 2>&1 &
SP=$!; PIDS+=("${SP}")
wait_for 5 grep -q ready "${SANDBOX}/stop.out"
sleep 0.3
kill -TERM "${SP}"
wait_for 10 grep -q EXIT_CODE "${SANDBOX}/stop.out"
assert_not "a TERM during wait does not trip set -u" 'unbound variable' "${SANDBOX}/stop.out"
assert_eq  "the supervisor waits for the server to finish saving" "saved" "$(cat "${SANDBOX}/saved" 2>/dev/null)"
assert_has "the server's exit code after a TERM is passed through" '^EXIT_CODE=0$' "${SANDBOX}/stop.out"

# 6. The RCON session. websocat is stubbed by a small server model: it logs each
# connection, answers every command with an Identifier 1 reply, a broadcast log
# line (Identifier 0) and Oxide's trailing empty Identifier 1 message. A burst
# of commands must travel over one connection, every reply must be printed in
# order and nothing else. A connection that dies is reopened for the next
# command; a refused one makes rcon_send fail so the caller can fall back.
RLIFT="${SANDBOX}/rcon.sh"
: > "${RLIFT}"
for fn in rcon_close rcon_session rcon_send console_bridge_line; do
    sed -n "/^${fn}() {/,/^}$/p" "${SCRIPT}" >> "${RLIFT}"
done
mkdir -p "${SANDBOX}/bin"
cat > "${SANDBOX}/bin/websocat" <<'WS'
#!/bin/bash
printf 'conn\n' >> "${WS_LOG}"
[ -e "${WS_REFUSE}" ] && { echo "websocat: WebSocketError: WebSocket protocol error" >&2; exit 1; }
while IFS= read -r req; do
    msg="$(jq -r .Message <<< "${req}")"
    printf '{"Message":"log line","Identifier":0,"Type":"Generic"}\n'
    jq -cn --arg m "reply:${msg}" '{Message: $m, Identifier: 1, Type: "Generic"}'
    printf '{"Message":"","Identifier":1,"Type":"Generic"}\n'
done
WS
chmod +x "${SANDBOX}/bin/websocat"
rm -f "${SANDBOX}/wslog" "${SANDBOX}/refuse"
(
    export PATH="${SANDBOX}/bin:${PATH}" WS_LOG="${SANDBOX}/wslog" WS_REFUSE="${SANDBOX}/refuse"
    log() { printf '[rust] %s\n' "$*"; }
    rcon_up() { return 0; }
    RCON_URL="ws://stub/"; RCON_PID=""; RCON_IN=""; RCON_CONNECT_SETTLE=0.2
    SERVER_PID=999999999
    . "${RLIFT}"
    trap '' PIPE
    for c in g1 g2 g3 g4 g5 g6 g7 g8; do console_bridge_line "oxide.grant group default p.${c}"; done
    sleep 1
    printf 'burst-done\n' >> "${WS_LOG}"
    kill "${RCON_PID}"; sleep 0.3
    console_bridge_line "after-drop"
    sleep 1
    printf 'refuse\n' >> "${WS_LOG}"
    rcon_close
    : > "${WS_REFUSE}"
    if rcon_send "refused"; then echo "SEND=ok"; else echo "SEND=fail"; fi
    console_bridge_line "lost-cmd"
) > "${SANDBOX}/session.out" 2>&1
assert_eq  "every reply of the burst is printed, in order" "$(printf 'reply:oxide.grant group default p.g%s|' 1 2 3 4 5 6 7 8)" "$(grep '^reply:oxide' "${SANDBOX}/session.out" | tr '\n' '|')"
assert_not "broadcast log lines are not echoed" '^log line$' "${SANDBOX}/session.out"
assert_has "a dropped connection is reopened for the next command" '^reply:after-drop$' "${SANDBOX}/session.out"
assert_eq  "one connection for the burst, one after the drop, two tries per refused command" "conn burst-done conn refuse conn conn conn conn" "$(paste -sd' ' "${SANDBOX}/wslog")"
assert_has "a refused connection makes rcon_send fail" '^SEND=fail$' "${SANDBOX}/session.out"
assert_has "the caller then reports the command as dropped" 'command dropped: lost-cmd' "${SANDBOX}/session.out"

# 7. What .NET leaves in TMPDIR. The new-engine build puts debugger pipes and a
# diagnostics socket there; Wings does not delete those, so a reinstall with
# file removal stopped half way and left the server empty (B-623).
IPC="${SANDBOX}/ipc"
mkdir -p "${IPC}/kept-dir"
mkfifo "${IPC}/clr-debug-pipe-1-2-in" "${IPC}/clr-debug-pipe-1-2-out"
python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "${IPC}/dotnet-diagnostic-1-2-socket"
python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "${IPC}/CoreFxPipe_ferrite-dev-1-2"
echo keep > "${IPC}/steamcmd.log"
( TMPDIR="${IPC}"; . <(sed -n '/^rust_clear_ipc() {/,/^}$/p' "${SCRIPT}"); rust_clear_ipc ) 2>/dev/null
assert_eq  "pipes and sockets of an earlier boot are removed, the rest stays" "kept-dir steamcmd.log" "$(ls "${IPC}" | sort | paste -sd' ')"
( TMPDIR="${SANDBOX}/absent"; set -e; . <(sed -n '/^rust_clear_ipc() {/,/^}$/p' "${SCRIPT}"); rust_clear_ipc ) 2>/dev/null
assert_eq  "a missing TMPDIR does not stop the boot" "0" "$?"
assert_has "the server is started without .NET diagnostics" '^export DOTNET_EnableDiagnostics=0$' "${SCRIPT}"
assert_eq  "the cleanup runs at boot and again once the server has exited" "boot exit" "$(awk '/^rust_clear_ipc$/ { print (sup ? "exit" : "boot") } /^rust_supervise$/ { sup = 1 }' "${SCRIPT}" | paste -sd' ')"

if [ "${FAILED}" -ne 0 ]; then
    printf 'FAILED\n'
    exit 1
fi
printf 'PASS\n'
