#!/bin/bash
# Contract tests for images/sevendaystodie/start-7dtd: the console bridge.
#
# 7 Days To Die does not read stdin. The panel console and the egg's "shutdown"
# stop command reach the game only through this bridge to its telnet port, so a
# bridge that is not there looks like nothing at all on start - and then Stop
# hangs in "Stopping" until someone presses Kill and loses the unsaved world.
# That is what gorcon's rcon did on every server with an empty TelnetPassword:
# it exited at once on a missing ./rcon.yaml.
#
# The stand-in game below is a small telnet server that records what it gets
# and exits on "shutdown", the way the real one does.
#
# Run: bash images/sevendaystodie/start-7dtd.test.sh
# Wired into the `test` job in .github/workflows/build.yml.

set -u

SCRIPT="$(dirname -- "$0")/start-7dtd"
FAILED=0
SANDBOX="$(mktemp -d)"
PORT="${PROBE_PORT:-45981}"
STUB_PID=""

cleanup() {
    [ -n "${STUB_PID}" ] && kill "${STUB_PID}" 2>/dev/null
    rm -rf "${SANDBOX}"
    return 0
}
trap cleanup EXIT

ok()   { printf '  ok   %s\n' "$1"; }
fail() { printf '  FAIL %s\n' "$1"; FAILED=1; }
check() { # <name> <expected> <actual>
    if [ "$2" = "$3" ]; then ok "$1"; else fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi
}

cat > "${SANDBOX}/stub.py" <<'PY'
# STUB_PASSWORD=<pw> stub.py <port> <record> <drop_after> - the password comes
# from the environment so that the only argv the test greps is the bridge's.
# Records every line received, CRLF made visible. Exits 0 on "shutdown".
import os, socket, sys
port, record, drop_after = int(sys.argv[1]), sys.argv[2], int(sys.argv[3])
password = os.environ.get("STUB_PASSWORD", "")
srv = socket.socket(); srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(("127.0.0.1", port)); srv.listen(4)
def serve(conn, f):
    if password:
        conn.sendall(b"Please enter password:\r\n")
        got = f.readline()
        if not got:  # a port probe (nc -z), not a client
            return None
        if got.rstrip(b"\r\n").decode() != password:
            conn.sendall(b"Password incorrect, please enter password:\r\n")
            return None
        conn.sendall(b"Logon successful.\r\n")
    conn.sendall(b"*** Connected with 7DTD server.\r\n")
    n = 0
    for raw in f:
        with open(record, "a") as out:
            out.write(raw.decode().replace("\r\n", "<CRLF>") + "\n")
        n += 1
        if raw.rstrip(b"\r\n") == b"shutdown":
            conn.sendall(b"INF Disconnecting all players\r\n")
            return "exit"
        if drop_after and n >= drop_after:
            return None
    return None
while True:
    conn, _ = srv.accept()
    f = conn.makefile("rb")
    try:
        result = serve(conn, f)
    except OSError:
        result = None
    # makefile() holds its own reference: both must go for the peer to see EOF.
    f.close(); conn.close()
    if result == "exit":
        sys.exit(0)
PY

start_stub() { # <password> <drop_after>
    : > "${SANDBOX}/record"
    STUB_PASSWORD="$1" python3 "${SANDBOX}/stub.py" "${PORT}" "${SANDBOX}/record" "$2" &
    STUB_PID=$!
    local _
    for _ in $(seq 1 50); do nc -z 127.0.0.1 "${PORT}" 2>/dev/null && return 0; sleep 0.1; done
    return 1
}

# Lift the shipped bridge out by marker and run it, so the test covers the code
# that ships rather than a restatement of it.
sed -n '/^# --- console bridge ---/,/^# --- end console bridge ---/p' "${SCRIPT}" > "${SANDBOX}/bridge.sh"
grep -q '^console_bridge()' "${SANDBOX}/bridge.sh" || { echo "bridge markers not found in ${SCRIPT}"; exit 1; }

# run_bridge <stdin-script> - feed lines on a timeline into the bridge, capture
# its console output.
run_bridge() {
    bash -c '
        log() { printf "[pterohost] %s\n" "$*"; }
        TELNET_PASSWORD="${TELNET_PASSWORD:-}"
        . "$1"
        console_bridge
    ' _ "${SANDBOX}/bridge.sh" < <(bash -c "$1") > "${SANDBOX}/console" 2>&1
}

echo "no password: lines arrive as telnet lines, shutdown ends the game"
start_stub "" 0
TELNET_PORT="${PORT}" TELNET_PASSWORD="" run_bridge 'sleep 0.3; echo "say hello world"; sleep 0.2; printf "shutdown\r\n"; sleep 0.5'
wait "${STUB_PID}"; check "stub exited on shutdown" 0 "$?"; STUB_PID=""
check "lines delivered verbatim, CRLF-terminated" "say hello world<CRLF>
shutdown<CRLF>" "$(cat "${SANDBOX}/record")"
grep -q 'Connected with 7DTD server' "${SANDBOX}/console"; check "game output reaches the console" 0 "$?"
grep -q 'Console bridge attached' "${SANDBOX}/console"; check "attach is logged" 0 "$?"
grep -qi 'enter password' "${SANDBOX}/console"; check "nothing prompts for a password" 1 "$?"

echo "password: logs in first, password stays out of argv and the console"
start_stub "s3cr3t-pw" 0
TELNET_PORT="${PORT}" TELNET_PASSWORD="s3cr3t-pw" run_bridge 'sleep 0.3; ps -eo args > '"${SANDBOX}"'/ps; echo "shutdown"; sleep 0.5'
wait "${STUB_PID}"; check "stub exited on shutdown" 0 "$?"; STUB_PID=""
check "command arrived after login" "shutdown<CRLF>" "$(cat "${SANDBOX}/record")"
grep -q 'Logon successful' "${SANDBOX}/console"; check "login accepted" 0 "$?"
grep -q 's3cr3t-pw' "${SANDBOX}/ps"; check "password not in any process argv" 1 "$?"
grep -q 's3cr3t-pw' "${SANDBOX}/console"; check "password not printed" 1 "$?"

echo "game not listening yet: says so, then delivers once it is"
: > "${SANDBOX}/record"
( sleep 0.8; exec python3 "${SANDBOX}/stub.py" "${PORT}" "${SANDBOX}/record" 0 ) &
STUB_PID=$!
TELNET_PORT="${PORT}" TELNET_PASSWORD="" run_bridge 'echo "too early"; sleep 1.5; echo shutdown; sleep 0.5'
wait "${STUB_PID}"; check "stub exited on shutdown" 0 "$?"; STUB_PID=""
grep -q 'ERROR: console bridge could not connect' "${SANDBOX}/console"; check "failed attach is logged" 0 "$?"
grep -q '"too early" did NOT reach the server' "${SANDBOX}/console"; check "lost line is logged" 0 "$?"
check "late shutdown still delivered" "shutdown<CRLF>" "$(cat "${SANDBOX}/record")"

echo "game drops the connection: next command reconnects"
start_stub "" 1
TELNET_PORT="${PORT}" TELNET_PASSWORD="" run_bridge 'sleep 0.3; echo "first"; sleep 0.5; echo shutdown; sleep 0.5'
wait "${STUB_PID}"; check "stub exited on shutdown" 0 "$?"; STUB_PID=""
check "both lines delivered" "first<CRLF>
shutdown<CRLF>" "$(cat "${SANDBOX}/record")"
grep -q 'connection was closed, reconnecting' "${SANDBOX}/console"; check "reconnect is logged" 0 "$?"

# --- telnet password: never an open control port ---------------------------
# The nodes share one loopback between every container (host network), so an
# empty password hands this server's console to its neighbours.

LAUNCH_SH="$(dirname -- "$0")/../../shared/launch.sh"
sed -n '/^# --- telnet password ---/,/^# --- end telnet password ---/p' "${SCRIPT}" > "${SANDBOX}/password.sh"
grep -q '^telnet_password_resolve()' "${SANDBOX}/password.sh" || { echo "password markers not found in ${SCRIPT}"; exit 1; }

# run_resolve <args...> - resolve with the shipped code, as start-7dtd does
# after assembling the command. Writes what the test needs into the sandbox.
run_resolve() {
    bash -c '
        set -u
        . "$1"; . "$2"; shift 2
        log() { printf "[pterohost] %s\n" "$*"; }
        PTEROHOST_ARGS=("$@")
        telnet_password_resolve || exit 1
        printf "%s" "${TELNET_PASSWORD}" > "'"${SANDBOX}"'/resolved"
        printf "%s\n" "${PTEROHOST_ARGS[@]}" > "'"${SANDBOX}"'/args"
        pterohost_log_cmd "${PTEROHOST_ARGS[@]}"
    ' _ "${LAUNCH_SH}" "${SANDBOX}/password.sh" "$@" > "${SANDBOX}/console" 2>&1
}

echo "telnet password: none set - one is generated for the run"
PASSWORD="" run_resolve ./7DaysToDieServer.x86_64 -TelnetEnabled=true -TelnetPort=27001
check "resolves" 0 "$?"
GEN="$(cat "${SANDBOX}/resolved")"
[ "${#GEN}" -ge 32 ]; check "generated password is at least 32 characters" 0 "$?"
case "${GEN}" in *[!A-Za-z0-9]*) r=1 ;; *) r=0 ;; esac; check "generated password is alphanumeric" 0 "${r}"
check "handed to the game exactly once" "-TelnetPassword=${GEN}" "$(grep -- '^-TelnetPassword' "${SANDBOX}/args")"
grep -q 'INFO: no telnet password set - generated one for this run.' "${SANDBOX}/console"; check "generation is logged" 0 "$?"
grep -q -- '-TelnetPassword=<hidden>' "${SANDBOX}/console"; check "launch command hides it" 0 "$?"
grep -qF -- "${GEN}" "${SANDBOX}/console"; check "generated password not printed" 1 "$?"
PASSWORD="" run_resolve ./7DaysToDieServer.x86_64
[ "$(cat "${SANDBOX}/resolved")" != "${GEN}" ]; check "a new one on every run" 0 "$?"

echo "telnet password: the owner's own is used"
PASSWORD="owner-pw" run_resolve ./7DaysToDieServer.x86_64 -TelnetPort=27001
check "PASSWORD variable wins over generating" "owner-pw" "$(cat "${SANDBOX}/resolved")"
check "and goes to the game" "-TelnetPassword=owner-pw" "$(grep -- '^-TelnetPassword' "${SANDBOX}/args")"
grep -q 'generated one' "${SANDBOX}/console"; check "nothing generated" 1 "$?"
PASSWORD="owner-pw" run_resolve ./7DaysToDieServer.x86_64 -TelnetPassword=line-pw
check "a -TelnetPassword in the startup line wins" "line-pw" "$(cat "${SANDBOX}/resolved")"
check "and is not doubled" "1" "$(grep -c -- '^-TelnetPassword' "${SANDBOX}/args")"
PASSWORD="" run_resolve ./7DaysToDieServer.x86_64 -TelnetPassword=
GEN="$(cat "${SANDBOX}/resolved")"
check "an empty -TelnetPassword= is replaced, not kept" "-TelnetPassword=${GEN}" "$(grep -- '^-TelnetPassword' "${SANDBOX}/args")"

echo "telnet password: generated, then the bridge logs in with it"
: > "${SANDBOX}/record"
PASSWORD="" bash -c '
    log() { printf "[pterohost] %s\n" "$*"; }
    . "$1"; . "$2"; . "$3"
    PTEROHOST_ARGS=(./7DaysToDieServer.x86_64)
    telnet_password_resolve || exit 1
    STUB_PASSWORD="${TELNET_PASSWORD}" python3 "$4/stub.py" "$5" "$4/record" 0 &
    stub=$!
    for _ in $(seq 1 50); do nc -z 127.0.0.1 "$5" 2>/dev/null && break; sleep 0.1; done
    TELNET_PORT="$5" console_bridge < <(sleep 0.3; ps -eo args > "$4/ps"; echo shutdown; sleep 0.5)
    wait "${stub}"; echo "stub-exit=$?"
    printf "%s" "${TELNET_PASSWORD}" > "$4/resolved"
' _ "${LAUNCH_SH}" "${SANDBOX}/password.sh" "${SANDBOX}/bridge.sh" "${SANDBOX}" "${PORT}" > "${SANDBOX}/console" 2>&1
GEN="$(cat "${SANDBOX}/resolved")"
grep -q 'stub-exit=0' "${SANDBOX}/console"; check "game got shutdown and exited" 0 "$?"
grep -q 'Logon successful' "${SANDBOX}/console"; check "bridge logged in with the generated password" 0 "$?"
check "command arrived after login" "shutdown<CRLF>" "$(cat "${SANDBOX}/record")"
grep -qF -- "${GEN}" "${SANDBOX}/ps"; check "generated password not in any process argv" 1 "$?"
grep -qF -- "${GEN}" "${SANDBOX}/console"; check "generated password not printed" 1 "$?"

echo "no rcon, no config file"
grep -qE '^[^#]*\brcon\b' "${SCRIPT}"; check "start-7dtd does not call rcon" 1 "$?"

[ "${FAILED}" = 0 ] && echo "all passed" || echo "FAILED"
exit "${FAILED}"
