#!/bin/bash
# Contract tests for the classic GMod entrypoint wrapper: the branch chosen in
# the panel has to reach the upstream entrypoint, which only knows SRCDS_BETAID.
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

# Stands in for the upstream /entrypoint.sh: reports what it was handed.
cat > "${WORK}/upstream.sh" <<'UP'
printf 'beta=[%s]\n' "${SRCDS_BETAID-unset}"
UP

fails=0
check() { # check <name> <expected> [VAR=value...]
    local name="$1" want="$2" got; shift 2
    got="$(env -u SRCDS_BRANCH -u SRCDS_BETAID "$@" \
        PTEROHOST_UPSTREAM_ENTRYPOINT="${WORK}/upstream.sh" \
        bash "${HERE}/classic-entrypoint" 2>/dev/null | grep '^beta=')"
    if [ "${got}" = "beta=[${want}]" ]; then
        echo "ok   - ${name}"
    else
        echo "FAIL - ${name}: want beta=[${want}], got ${got:-nothing}"; fails=$((fails + 1))
    fi
}

check "no variable keeps the installed branch"    unset
check "auto keeps the installed branch"           unset         SRCDS_BRANCH=auto
check "empty keeps the installed branch"          unset         SRCDS_BRANCH=
check "public is asked for explicitly"            public        SRCDS_BRANCH=public
check "x86-64 reaches steamcmd"                   x86-64        SRCDS_BRANCH=x86-64
check "dev reaches steamcmd"                      dev           SRCDS_BRANCH=dev
check "prerelease reaches steamcmd"               prerelease    SRCDS_BRANCH=prerelease
check "network_test reaches steamcmd"             network_test  SRCDS_BRANCH=network_test
check "case and spaces are forgiven"              x86-64        "SRCDS_BRANCH= X86-64 "
check "stable is an alias of public"              public        SRCDS_BRANCH=stable
check "an unknown branch is not passed on"        unset         SRCDS_BRANCH=nope
check "shell characters are not passed on"        unset         'SRCDS_BRANCH=public +quit'
check "an explicit SRCDS_BETAID wins"             mybeta        SRCDS_BETAID=mybeta SRCDS_BRANCH=public

[ "${fails}" -eq 0 ] || { echo "${fails} failed"; exit 1; }
echo "all passed"
