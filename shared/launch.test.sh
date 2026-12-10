#!/bin/bash
# Contract tests for shared/launch.sh
set -u

. "$(dirname "$0")/launch.sh"

PASS=0
FAIL=0

check() { # <name> <expected> <actual>
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1))
        printf 'ok   %s\n' "$1"
    else
        FAIL=$((FAIL + 1))
        printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"
    fi
}

joined() {
    [ "${#PTEROHOST_ARGS[@]}" -eq 0 ] && return
    printf '%s|' "${PTEROHOST_ARGS[@]}"
}

# --- rule 2: prune -------------------------------------------------------
pterohost_prune_empty_args ./srcds_run +map gm_flatgrass +host_workshop_collection "" +gamemode sandbox
check "empty flag+value pair dropped" \
    "./srcds_run|+map|gm_flatgrass|+gamemode|sandbox|" "$(joined)"

pterohost_prune_empty_args PalServer Pal -port=27015 -queryport= -players=10
check "UE style -flag= dropped" \
    "PalServer|Pal|-port=27015|-players=10|" "$(joined)"

pterohost_prune_empty_args ./VintagestoryServer --port=42420 --maxclients=16 ""
check "--flag=value before an empty argument is kept" \
    "./VintagestoryServer|--port=42420|--maxclients=16|" "$(joined)"

pterohost_prune_empty_args ./srcds_run +map gm_flatgrass +fps_max ""
check "trailing empty pair dropped" \
    "./srcds_run|+map|gm_flatgrass|" "$(joined)"

pterohost_prune_empty_args ./sbox-server +game facepunch.sandbox "" +hostname test
check "standalone empty dropped" \
    "./sbox-server|+game|facepunch.sandbox|+hostname|test|" "$(joined)"

pterohost_prune_empty_args ./srcds_run +map gm_construct
check "nothing to prune leaves args untouched" \
    "./srcds_run|+map|gm_construct|" "$(joined)"

# --- rule 1 + 4: pass-through and legacy fallback -------------------------
pterohost_panel_argv ./srcds_run -game garrysmod
check "panel args set the flag" "1" "${PTEROHOST_FROM_PANEL}"
check "panel args pass through" "./srcds_run|-game|garrysmod|" "$(joined)"

pterohost_panel_argv
check "no args means legacy" "0" "${PTEROHOST_FROM_PANEL}"
check "legacy leaves the array empty" "" "$(joined)"

# --- rule 3: append-if-absent --------------------------------------------
pterohost_panel_argv ./srcds_run -threads 4
pterohost_append_if_absent -threads -threads 7
check "explicit -threads wins" "./srcds_run|-threads|4|" "$(joined)"

pterohost_panel_argv ./srcds_run
pterohost_append_if_absent -threads -threads 7
check "missing -threads appended" "./srcds_run|-threads|7|" "$(joined)"

pterohost_panel_argv PalServer Pal -players=10
pterohost_append_if_absent -players "-players=32"
check "-flag=value form detected as present" "PalServer|Pal|-players=10|" "$(joined)"

pterohost_panel_argv ./srcds_run +rcon_password hunter2
pterohost_append_if_absent +rcon_password +rcon_password secret -usercon
check "multi-token append skipped when key present" \
    "./srcds_run|+rcon_password|hunter2|" "$(joined)"

# --- binary swap ----------------------------------------------------------
pterohost_panel_argv ./srcds_run -game garrysmod
pterohost_swap_binary ./srcds_run ./srcds_run_x64 >/dev/null
check "binary swapped" "./srcds_run_x64|-game|garrysmod|" "$(joined)"

pterohost_panel_argv ./srcds_run -game garrysmod
pterohost_swap_binary ./srcds_run ./srcds_run >/dev/null
check "identical swap is a no-op" "./srcds_run|-game|garrysmod|" "$(joined)"

pterohost_panel_argv ./FactoryServer.sh FactoryGame
pterohost_swap_binary ./srcds_run ./srcds_run_x64 >/dev/null
check "swap skipped when binary does not match" \
    "./FactoryServer.sh|FactoryGame|" "$(joined)"

# --- prune_valueless (quote-destroying entrypoints) -----------------------
pterohost_panel_argv ./srcds_run +host_workshop_collection +fps_max 300 +sv_pure
pterohost_prune_valueless_flags +host_workshop_collection +fps_max +sv_pure >/dev/null
check "dangling flag before another flag dropped" \
    "./srcds_run|+fps_max|300|" "$(joined)"

pterohost_panel_argv ./srcds_run +fps_max -1 +sv_pure 2
pterohost_prune_valueless_flags +fps_max +sv_pure >/dev/null
check "negative number is a value, not a flag" \
    "./srcds_run|+fps_max|-1|+sv_pure|2|" "$(joined)"

pterohost_panel_argv ./srcds_run -tickrate 22 -norestart
pterohost_prune_valueless_flags -tickrate >/dev/null
check "flag with a value survives" \
    "./srcds_run|-tickrate|22|-norestart|" "$(joined)"

# --- has_flag edge cases --------------------------------------------------
pterohost_has_flag -threads ./srcds_run -threads 4 && r=yes || r=no
check "has_flag finds a bare flag" "yes" "${r}"
pterohost_has_flag -threads ./srcds_run -tickrate 22 && r=yes || r=no
check "has_flag does not match a prefix of another flag" "no" "${r}"

# --- rule 5: the printed command must not leak credentials ----------------
printed="$(pterohost_log_cmd ./srcds_run -game garrysmod +rcon_password hunter2 \
    +sv_setsteamaccount GSLTTOKEN -adminpassword=plaintext +map gm_flatgrass 2>&1)"
check "rcon password not printed" "" "$(printf '%s' "${printed}" | grep -o hunter2)"
check "gslt not printed" "" "$(printf '%s' "${printed}" | grep -o GSLTTOKEN)"
check "flag=value secret not printed" "" "$(printf '%s' "${printed}" | grep -o plaintext)"
check "non secret arguments still printed" "gm_flatgrass" \
    "$(printf '%s' "${printed}" | grep -o gm_flatgrass)"
check "secret flag itself still visible" "+rcon_password" \
    "$(printf '%s' "${printed}" | grep -o '+rcon_password')"


# --- retry: early transient failure --------------------------------------
# The helper is opt-in and narrow on purpose; each case below is one of the
# three ways it must refuse to retry.
RETRY_LOG="$(mktemp)"
fake_server() { # <attempts_before_success> <message>
    local n; n=$(cat "${RETRY_LOG}" 2>/dev/null || echo 0)
    n=$((n + 1)); printf '%s' "${n}" > "${RETRY_LOG}"
    printf '%s\n' "$2"
    [ "${n}" -gt "$1" ] && return 0
    return 1
}
attempts() { cat "${RETRY_LOG}"; }

export START_RETRY_PATTERN='Unable to initialize the game'
export START_RETRY_GRACE=180
export START_RETRY_DELAY=0

printf '0' > "${RETRY_LOG}"; START_RETRIES=0 \
    pterohost_run_with_retry fake_server 1 'Unable to initialize the game' >/dev/null 2>&1
check "disabled by default: single attempt" "1" "$(attempts)"

printf '0' > "${RETRY_LOG}"; START_RETRIES=3 \
    pterohost_run_with_retry fake_server 2 'Unable to initialize the game' >/dev/null 2>&1
check "transient error retried until success" "3" "$(attempts)"

printf '0' > "${RETRY_LOG}"; START_RETRIES=3 \
    pterohost_run_with_retry fake_server 9 'Unable to initialize the game' >/dev/null 2>&1
check "retries are capped" "4" "$(attempts)"

printf '0' > "${RETRY_LOG}"; START_RETRIES=3 \
    pterohost_run_with_retry fake_server 9 'config.json is malformed' >/dev/null 2>&1
check "unmatched error is not retried" "1" "$(attempts)"

printf '0' > "${RETRY_LOG}"; START_RETRIES=3 START_RETRY_GRACE=0 \
    pterohost_run_with_retry fake_server 9 'Unable to initialize the game' >/dev/null 2>&1
check "late exit is a real crash, not retried" "1" "$(attempts)"

printf '0' > "${RETRY_LOG}"; START_RETRIES=3 \
    pterohost_run_with_retry fake_server 0 'Unable to initialize the game' >/dev/null 2>&1
check "clean exit is never retried" "1" "$(attempts)"

RETRY_OUT="$(printf '0' > "${RETRY_LOG}"; START_RETRIES=1 \
    pterohost_run_with_retry fake_server 1 'Unable to initialize the game' 2>&1 | grep -c 'Unable to initialize')"
check "console keeps streaming both attempts" "2" "${RETRY_OUT}"

# The race behind the flaky CI run: tail -c writes only at EOF, and bash does
# not wait for the process substitution it runs in. A slow tail - a busy node,
# a loaded CI runner - left the file empty when the pattern was checked, so the
# known error was missed and no retry happened. A tail that takes its time
# reproduces that every run; the process substitution inherits this function.
tail() { sleep 0.5; command tail "$@"; }
printf '0' > "${RETRY_LOG}"; START_RETRIES=3 \
    pterohost_run_with_retry fake_server 2 'Unable to initialize the game' >/dev/null 2>&1
check "slow tail: transient error still retried until success" "3" "$(attempts)"
printf '0' > "${RETRY_LOG}"; START_RETRIES=3 \
    pterohost_run_with_retry fake_server 9 'config.json is malformed' >/dev/null 2>&1
check "slow tail: unmatched error still not retried" "1" "$(attempts)"
unset -f tail

# --- stop signals reach the server -----------------------------------------
# The stand-in server is coreutils sleep: it installs no handler of its own,
# so it only dies of SIGINT if the disposition it inherited is the default -
# exactly the case a game that keeps an inherited SIG_IGN is in.
gone_within() { # <seconds> <pid> - 0 once the process is gone
    local i
    for i in $(seq 1 $(( $1 * 10 ))); do kill -0 "$2" 2>/dev/null || return 0; sleep 0.1; done
    return 1
}
sleeping() { pgrep -f "^sleep $1\$" | head -1; }
reap() { local p; for p in $(pgrep -f "^sleep $1\$"); do kill -KILL "${p}" 2>/dev/null; done; }

sleep 41.1 <&0 &
CTRL=$!; sleep 0.2; kill -INT "${CTRL}"
gone_within 1 "${CTRL}"; check "premise: bash starts a background command with SIGINT ignored" "1" "$?"
kill -KILL "${CTRL}" 2>/dev/null; wait "${CTRL}" 2>/dev/null

pterohost_spawn sleep 41.2
SPAWNED=$!; sleep 0.2
check "spawn: \$! is the server itself" "sleep" "$(ps -o comm= -p "${SPAWNED}")"
kill -INT "${SPAWNED}"
gone_within 2 "${SPAWNED}"; check "spawn: SIGINT reaches the server" "0" "$?"
reap 41.2; wait "${SPAWNED}" 2>/dev/null

# steam-generic's retry path: the helper runs in the background and the stop
# trap signals that background job.
for SIG in INT TERM; do
    printf '0' > "${RETRY_LOG}"
    START_RETRIES=3 pterohost_run_with_retry bash -c \
        'n=$(cat "$1"); echo $((n + 1)) > "$1"; echo "Unable to initialize the game"; exec sleep 41.3' _ "${RETRY_LOG}" \
        >/dev/null 2>&1 <&0 &
    HELPER=$!
    for _ in $(seq 1 30); do [ -n "$(sleeping 41.3)" ] && break; sleep 0.1; done
    kill -"${SIG}" "${HELPER}"
    gone_within 3 "${HELPER}"; check "retry: ${SIG} to the helper ends it" "0" "$?"
    check "retry: ${SIG} reaches the server" "" "$(sleeping 41.3)"
    sleep 0.3
    check "retry: a stop is not retried" "1" "$(attempts)"
    reap 41.3; kill -KILL "${HELPER}" 2>/dev/null; wait "${HELPER}" 2>/dev/null
done

printf '0' > "${RETRY_LOG}"
START_RETRIES=3 START_RETRY_DELAY=1 pterohost_run_with_retry fake_server 9 'Unable to initialize the game' >/dev/null 2>&1 <&0 &
HELPER=$!
sleep 0.5; kill -TERM "${HELPER}"
gone_within 3 "${HELPER}"; check "retry: stop during the backoff ends it" "0" "$?"
check "retry: no new attempt after a stop in the backoff" "1" "$(attempts)"
kill -KILL "${HELPER}" 2>/dev/null; wait "${HELPER}" 2>/dev/null

rm -f "${RETRY_LOG}"
unset START_RETRY_PATTERN START_RETRY_GRACE START_RETRY_DELAY

# --- retry: the RETURN trap cleans up and restores the caller's traps -----
# With no caller traps the restore string used to read "...; ; trap - RETURN":
# bash rejected it at return, skipped the whole cleanup and printed a syntax
# error on every later return (seen on a live Reforger server).
trap_box() { # <caller traps: none|set>  -> "syntax errors|RETURN traps left|TERM|INT"
    (
        trap - TERM INT
        if [ "$1" = set ]; then
            trap 'echo caller-term' TERM
            trap 'echo caller-int' INT
        fi
        before_term="$(trap -p TERM)"; before_int="$(trap -p INT)"
        err="$(START_RETRIES=0 pterohost_run_with_retry true 2>&1 >/dev/null)"
        after_ok() { [ "$(trap -p "$1")" = "$2" ] && echo same || echo changed; }
        # The temp dir is not checked: the async tail writer can recreate a
        # file in it while the trap removes it (an older race, harmless).
        printf '%s|%s|%s|%s' \
            "$(printf '%s' "${err}" | grep -c 'syntax error')" \
            "$(trap -p RETURN | wc -l)" \
            "$(after_ok TERM "${before_term}")" \
            "$(after_ok INT "${before_int}")"
    )
}
check "retry trap: no caller traps - clean return, RETURN trap removed" \
    "0|0|same|same" "$(trap_box none)"
check "retry trap: caller traps restored as they were" \
    "0|0|same|same" "$(trap_box set)"

# --- pterohost_prune_old_logs ---------------------------------------------
LOGBOX="$(mktemp -d)"
prune_box() { # fresh tree: two old logs, one new, an old non-log, an old log one level down
    rm -rf "${LOGBOX:?}"/*
    mkdir -p "${LOGBOX}/logs/sub" "${LOGBOX}/elsewhere"
    for f in logs/L-old1.log logs/L-old2.log logs/notes.txt logs/sub/L-deep.log elsewhere/target.log; do
        : > "${LOGBOX}/${f}"; touch -d '40 days ago' "${LOGBOX}/${f}"
    done
    : > "${LOGBOX}/logs/L-new.log"
    ln -s "${LOGBOX}/elsewhere/target.log" "${LOGBOX}/logs/L-link.log"
    touch -h -d '40 days ago' "${LOGBOX}/logs/L-link.log"
}
left() { (cd "${LOGBOX}" && find . \( -type f -o -type l \) | sort | tr '\n' ' '); }

prune_box
OUT="$(pterohost_prune_old_logs "${LOGBOX}/logs" 30)"
check "prune: only old *.log at the top level go, symlinks stay" \
    "./elsewhere/target.log ./logs/L-link.log ./logs/L-new.log ./logs/notes.txt ./logs/sub/L-deep.log " "$(left)"
case "${OUT}" in *"Removed 2 log file(s)"*) R=1 ;; *) R=0 ;; esac
check "prune: says how many it removed" "1" "${R}"

for KEEP in 0 "" 30d -1; do
    prune_box
    pterohost_prune_old_logs "${LOGBOX}/logs" "${KEEP}" >/dev/null
    check "prune: LOG_KEEP_DAYS='${KEEP}' keeps everything" \
        "./elsewhere/target.log ./logs/L-link.log ./logs/L-new.log ./logs/L-old1.log ./logs/L-old2.log ./logs/notes.txt ./logs/sub/L-deep.log " "$(left)"
done

prune_box
pterohost_prune_old_logs "${LOGBOX}/logs" 60 >/dev/null
check "prune: nothing older than the limit, nothing removed" \
    "./elsewhere/target.log ./logs/L-link.log ./logs/L-new.log ./logs/L-old1.log ./logs/L-old2.log ./logs/notes.txt ./logs/sub/L-deep.log " "$(left)"

prune_box
rm -rf "${LOGBOX}/logs"; ln -s "${LOGBOX}/elsewhere" "${LOGBOX}/logs"
pterohost_prune_old_logs "${LOGBOX}/logs" 30 >/dev/null
check "prune: a symlinked log directory is not followed" "./elsewhere/target.log ./logs " "$(left)"

pterohost_prune_old_logs "${LOGBOX}/missing" 30 >/dev/null
check "prune: a missing directory is fine" "0" "$?"
rm -rf "${LOGBOX}"

printf '\n%d passed, %d failed\n' "${PASS}" "${FAIL}"
[ "${FAIL}" -eq 0 ]
