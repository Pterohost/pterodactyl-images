#!/bin/bash
# Contract tests for images/gmod-classic/start-gmod: what the classic shell adds
# to the panel's line, and the log pruning on boot.
#
# What has to hold:
#   - SERVER_LOG=1 appends +sv_logecho 0 +sv_logfile 1 +log on +sv_logflush 1,
#     once, after the panel's own arguments; SERVER_LOG unset or 0 appends none.
#   - A panel line that already carries +sv_logfile is left to the owner.
#   - Every boot removes garrysmod/logs/*.log older than LOG_KEEP_DAYS days
#     (default 30); LOG_KEEP_DAYS=0 keeps them; the newest file always stays.
#
# The shipped script runs, not a restatement of it: only its absolute paths
# are pointed into a sandbox and its final exec prints the command instead.
#
# Run: bash images/gmod-classic/start-gmod.test.sh
# Wired into the `test` job in .github/workflows/build.yml.

set -u

HERE="$(cd "$(dirname -- "$0")" && pwd)"
SCRIPT="${HERE}/start-gmod"
SHARED="${HERE}/../../shared"
FAILED=0
SANDBOX="$(mktemp -d)"
trap 'rm -rf "${SANDBOX}"' EXIT

ok()   { printf '  ok   %s\n' "$1"; }
fail() { printf '  FAIL %s\n    got: %s\n' "$1" "$2"; FAILED=1; }
expect() { # <name> <expected> <actual>
    if [ "$2" = "$3" ]; then ok "$1"; else fail "$1" "$3"; fi
}

HOME_DIR="${SANDBOX}/home"
sed -e "s|/home/container|${HOME_DIR}|g" \
    -e "s|/usr/local/lib/pterohost/launch.sh|${SHARED}/launch.sh|g" \
    -e 's|^exec "\${PTEROHOST_ARGS\[@\]}"$|printf "%s\\n" "${PTEROHOST_ARGS[@]}" > "${ARGS_OUT}"|' \
    "${SCRIPT}" > "${SANDBOX}/start-gmod"
if ! grep -q 'ARGS_OUT' "${SANDBOX}/start-gmod"; then
    echo "FAIL could not replace the final exec in ${SCRIPT}"
    exit 1
fi

ARGS_OUT="${SANDBOX}/args"
PANEL=(./srcds_run -game garrysmod -console -port 27015 +ip 0.0.0.0 +map gm_flatgrass +gamemode sandbox)

# <env...> -- runs the script with the panel line; prints the appended tail
run() {
    rm -f "${ARGS_OUT}"
    env -i PATH="${PATH}" SERVER_IP=0.0.0.0 SERVER_PORT=27015 ARGS_OUT="${ARGS_OUT}" "$@" \
        bash "${SANDBOX}/start-gmod" "${PANEL[@]}" > "${SANDBOX}/console" 2>&1
    tail -n +$(( ${#PANEL[@]} + 1 )) "${ARGS_OUT}" 2>/dev/null | tr '\n' ' '
}

fresh_logs() {
    rm -rf "${HOME_DIR}"
    mkdir -p "${HOME_DIR}/garrysmod/logs"
    : > "${HOME_DIR}/garrysmod/logs/L-2026-10-01-001.log"
    touch -d '40 days ago' "${HOME_DIR}/garrysmod/logs/L-2026-10-01-001.log"
    : > "${HOME_DIR}/garrysmod/logs/L-2026-12-10-001.log"
}
logs_left() { (cd "${HOME_DIR}/garrysmod/logs" && ls | tr '\n' ' '); }

fresh_logs
expect "SERVER_LOG=1 turns the log on" \
    "+sv_logecho 0 +sv_logfile 1 +log on +sv_logflush 1 " "$(run SERVER_LOG=1)"
expect "SERVER_LOG unset appends nothing" "" "$(run)"
expect "SERVER_LOG=0 appends nothing" "" "$(run SERVER_LOG=0)"

PANEL+=(+sv_logfile 0)
expect "+sv_logfile on the panel line is the owner's" "" "$(run SERVER_LOG=1)"
PANEL=("${PANEL[@]:0:${#PANEL[@]}-2}")

fresh_logs
run >/dev/null
expect "default: logs older than 30 days removed, the current one kept" "L-2026-12-10-001.log " "$(logs_left)"

fresh_logs
run LOG_KEEP_DAYS=0 >/dev/null
expect "LOG_KEEP_DAYS=0 keeps everything" "L-2026-10-01-001.log L-2026-12-10-001.log " "$(logs_left)"

fresh_logs
run LOG_KEEP_DAYS=60 >/dev/null
expect "LOG_KEEP_DAYS=60 keeps a 40-day-old log" "L-2026-10-01-001.log L-2026-12-10-001.log " "$(logs_left)"

rm -rf "${HOME_DIR}/garrysmod/logs"
expect "no logs directory: still starts" "+sv_logecho 0 +sv_logfile 1 +log on +sv_logflush 1 " "$(run SERVER_LOG=1)"

if [ "${FAILED}" -eq 0 ]; then echo "all passed"; else echo "FAILED"; fi
exit "${FAILED}"
