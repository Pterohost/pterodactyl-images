#!/bin/bash
# Contract tests for the server-log block at the end of the Source and GoldSrc
# bootstraps (images/source/start-source, images/cs16/start-cs16): the log is
# switched on unless the owner chose otherwise, and old logs are pruned.
#
# The block between `pterohost_panel_argv "$@"` and `pterohost_log_cmd` is
# lifted out of the shipped script and run in a sandbox with shared/launch.sh,
# so the test covers the code that ships; nothing before it (SteamCMD, mod
# installs) runs.
#
# Run: bash shared/serverlog.test.sh
set -u

ROOT="$(cd "$(dirname -- "$0")/.." && pwd)"
FAILED=0
SANDBOX="$(mktemp -d)"
trap 'rm -rf "${SANDBOX}"' EXIT

ok()   { printf '  ok   %s\n' "$1"; }
fail() { printf '  FAIL %s\n' "$1"; FAILED=1; }
expect() { # <name> <expected> <actual>
    if [ "$2" = "$3" ]; then ok "$1"; else fail "$1"; printf '    expected: %s\n    actual:   %s\n' "$2" "$3"; fi
}

tail_block() { # <script>
    sed -n '/^pterohost_panel_argv "\$@"$/,/^pterohost_log_cmd /p' "$1" | sed '$d'
}

run_tail() { # <script> [panel args...] -> the final argv, space-joined
    local script="$1"
    shift
    (
        cd "${SANDBOX}" || exit 1
        # shellcheck source=/dev/null
        . "${ROOT}/shared/launch.sh"
        eval "$(tail_block "${script}")"
        printf '%s ' "${PTEROHOST_ARGS[@]}"
    ) 2>/dev/null
}

has() { case " $1 " in *" $2 "*) echo yes ;; *) echo no ;; esac; }

old_and_new_logs() { # <dir>
    rm -rf "${SANDBOX:?}"/*
    mkdir -p "${SANDBOX}/$1"
    touch -d '40 days ago' "${SANDBOX}/$1/L0101000.log"
    touch "${SANDBOX}/$1/L1210000.log"
}
left() { find "${SANDBOX}/$1" -name '*.log' | wc -l | tr -d ' '; }

for case in source cs16; do
    if [ "${case}" = source ]; then
        script="${ROOT}/images/source/start-source"
        export SRCDS_BINARY=./srcds_run GAME=bms SRCDS_RUNTIME=native MAX_PLAYERS=16 MAP=bm_c0a0a SERVER_PORT=27015
        logdir=bms/logs
        want="+sv_logecho 0 +sv_logfile 1 +log on +sv_logflush 1"
        panel=(./srcds_run -game bms -console -port 27015 +map bm_c0a0a)
    else
        script="${ROOT}/images/cs16/start-cs16"
        export HLDS_GAME=cstrike SERVER_PORT=27015 MAX_PLAYERS=16
        logdir=cstrike/logs
        want="+sv_logecho 0 +log on"
        panel=(./hlds_run -console -game cstrike -port 27015 +map de_dust2)
    fi
    [ -n "$(tail_block "${script}")" ] || { fail "${case}: markers not found in ${script}"; continue; }

    old_and_new_logs "${logdir}"
    unset LOG_KEEP_DAYS
    argv="$(run_tail "${script}")"
    expect "${case}: legacy start logs (${want})" yes "$(has "${argv}" "${want}")"
    expect "${case}: 40-day-old log pruned, today's kept" 1 "$(left "${logdir}")"

    argv="$(run_tail "${script}" "${panel[@]}")"
    expect "${case}: panel start logs too" yes "$(has "${argv}" "${want}")"

    argv="$(run_tail "${script}" "${panel[@]}" +log off)"
    expect "${case}: the owner's +log off wins" no "$(has "${argv}" "+log on")"

    old_and_new_logs "${logdir}"
    LOG_KEEP_DAYS=0 run_tail "${script}" >/dev/null
    expect "${case}: LOG_KEEP_DAYS=0 keeps everything" 2 "$(left "${logdir}")"
done

if [ "${FAILED}" -ne 0 ]; then
    printf '\nFAILED\n'
    exit 1
fi
printf '\nall good\n'
