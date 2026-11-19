#!/bin/bash
# Contract tests for cs2_metamod_searchpath in images/cs2/start-cs2: putting
# "Game csgo/addons/metamod" back into game/csgo/gameinfo.gi after a CS2 update
# replaced the file with Valve's copy.
#
# What has to hold:
#   - Metamod installed, line missing, METAMOD_AUTOPATCH unset or 1: exactly one
#     line is added, directly above the first "Game csgo", with the file's own
#     line ending (Valve's copy has been both LF and CRLF), and nothing else in
#     the file changes. The next boot changes nothing.
#   - No addons/metamod, the line already there (commented out included), or
#     METAMOD_AUTOPATCH=0: the file is byte-for-byte untouched. The last one is
#     the promise to servers whose plugins crash-loop once Metamod loads.
#   - Game csgo_core / csgo_imported / Game_LowViolence csgo_lv are never taken
#     for "Game csgo".
#
# The function is lifted out of the shipped script so the tests cover the code
# that ships rather than a restatement of it.
#
# Run: bash images/cs2/start-cs2.test.sh
# Wired into the `test` job in .github/workflows/build.yml.

set -u

SCRIPT="$(dirname -- "$0")/start-cs2"
FAILED=0
SANDBOX="$(mktemp -d)"
trap 'rm -rf "${SANDBOX}"' EXIT

ok()   { printf '  ok   %s\n' "$1"; }
fail() { printf '  FAIL %s\n' "$1"; FAILED=1; }

LOGFILE="${SANDBOX}/log"
log() { printf '%s\n' "$*" >> "${LOGFILE}"; }

LIFTED="$(sed -n '/^cs2_metamod_searchpath() {/,/^}$/p' "${SCRIPT}")"
if [ -z "${LIFTED}" ]; then
    echo "FAIL could not lift cs2_metamod_searchpath from ${SCRIPT}"
    exit 1
fi
eval "${LIFTED}"

# SearchPaths as Valve ships it, plus the two csgo_* neighbours newer builds
# carry, so a sloppy "Game csgo" match has something to trip on.
valve_gi() {
    printf '%s\n' \
        '"GameInfo"' \
        '{' \
        '	game 		"Counter-Strike 2"' \
        '	FileSystem' \
        '	{' \
        '		SearchPaths' \
        '		{' \
        '			Game_LowViolence	csgo_lv // Perfect World content override' \
        '' \
        '			Game	csgo' \
        '			Game	csgo_imported' \
        '			Game	csgo_core' \
        '			Game	core' \
        '' \
        '			Mod		csgo' \
        '		}' \
        '	}' \
        '}'
}

# <name> <lf|crlf> <with metamod: 0|1> -> sets CSGO; writes gameinfo.gi
new_case() {
    CSGO="${SANDBOX}/$1/game/csgo"
    mkdir -p "${CSGO}"
    if [ "$2" = crlf ]; then
        valve_gi | sed 's/$/\r/' > "${CSGO}/gameinfo.gi"
    else
        valve_gi > "${CSGO}/gameinfo.gi"
    fi
    [ "$3" = 1 ] && mkdir -p "${CSGO}/addons/metamod"
    cp "${CSGO}/gameinfo.gi" "${CSGO}/gameinfo.gi.orig"
    : > "${LOGFILE}"
}

mm_count() { grep -c 'csgo/addons/metamod' "${CSGO}/gameinfo.gi"; }

untouched() { cmp -s "${CSGO}/gameinfo.gi" "${CSGO}/gameinfo.gi.orig"; }

# The only difference from the original is one added line, and it is the one
# above the first "Game<TAB>csgo".
assert_patched() { # <scenario> <expected eol: '' or $'\r'>
    local added before
    if [ "$(mm_count)" != 1 ]; then
        fail "$1: expected exactly one metamod line, got $(mm_count)"
        return
    fi
    added="$(diff "${CSGO}/gameinfo.gi.orig" "${CSGO}/gameinfo.gi" | grep -c '^[<>]')"
    if [ "${added}" != 1 ]; then
        fail "$1: expected a one-line diff, got ${added} changed lines"
        return
    fi
    before="$(grep -A1 -F 'csgo/addons/metamod' "${CSGO}/gameinfo.gi" | tail -1)"
    if [ "${before}" != $'\t\t\tGame\tcsgo'"$2" ]; then
        fail "$1: the line after the metamod entry is '${before}', not Game<TAB>csgo"
        return
    fi
    if ! grep -qx $'\t\t\tGame\tcsgo/addons/metamod'"$2" "${CSGO}/gameinfo.gi"; then
        fail "$1: the added line does not have the neighbours' indent and line ending"
        return
    fi
    ok "$1"
}

echo "cs2_metamod_searchpath"

new_case lf lf 1
unset METAMOD_AUTOPATCH
cs2_metamod_searchpath "${CSGO}"
assert_patched "LF file, Metamod installed, flag unset: line restored" ""
grep -q 'restored the Metamod search path' "${LOGFILE}" \
    && ok "LF file: the restore is logged" || fail "LF file: no log line for the restore"

cp "${CSGO}/gameinfo.gi" "${CSGO}/gameinfo.gi.orig"
cs2_metamod_searchpath "${CSGO}"
untouched && ok "second boot: nothing changes" || fail "second boot changed the file"

new_case crlf crlf 1
METAMOD_AUTOPATCH=1 cs2_metamod_searchpath "${CSGO}"
assert_patched "CRLF file, METAMOD_AUTOPATCH=1: line restored with CRLF" $'\r'
if [ "$(grep -c $'\r$' "${CSGO}/gameinfo.gi")" = "$(wc -l < "${CSGO}/gameinfo.gi")" ]; then
    ok "CRLF file: every line still ends in CRLF"
else
    fail "CRLF file: line endings are now mixed"
fi

for off in 0 false no off; do
    new_case "off-${off}" lf 1
    METAMOD_AUTOPATCH="${off}" cs2_metamod_searchpath "${CSGO}"
    if untouched && grep -q 'METAMOD_AUTOPATCH=0' "${LOGFILE}"; then
        ok "METAMOD_AUTOPATCH=${off}: file untouched, the skip is logged"
    else
        fail "METAMOD_AUTOPATCH=${off}: file changed or the skip went unlogged"
    fi
done

new_case nomm lf 0
cs2_metamod_searchpath "${CSGO}"
if untouched && [ ! -s "${LOGFILE}" ]; then
    ok "no addons/metamod: file untouched, nothing logged"
else
    fail "no addons/metamod: file changed or something was logged"
fi

new_case present crlf 1
sed -i $'s/^\t\t\tGame\tcsgo\r$/\t\t\tGame\tcsgo\\/addons\\/metamod\r\\n&/' "${CSGO}/gameinfo.gi"
cp "${CSGO}/gameinfo.gi" "${CSGO}/gameinfo.gi.orig"
cs2_metamod_searchpath "${CSGO}"
untouched && ok "line already there: file untouched" || fail "line already there: file changed"

new_case commented lf 1
sed -i $'s|^\t\t\tGame\tcsgo$|\t\t\t// Game\tcsgo/addons/metamod\\n&|' "${CSGO}/gameinfo.gi"
cp "${CSGO}/gameinfo.gi" "${CSGO}/gameinfo.gi.orig"
cs2_metamod_searchpath "${CSGO}"
untouched && ok "line commented out by the owner: left commented out" \
    || fail "commented-out line: file changed"

new_case nogame lf 1
sed -i $'/^\t\t\tGame\tcsgo$/d' "${CSGO}/gameinfo.gi"
cp "${CSGO}/gameinfo.gi" "${CSGO}/gameinfo.gi.orig"
cs2_metamod_searchpath "${CSGO}"
if untouched && grep -q 'could not be restored' "${LOGFILE}"; then
    ok "no Game csgo line: file untouched, warning logged"
else
    fail "no Game csgo line: file changed or no warning"
fi

new_case nogi lf 1
rm -f "${CSGO}/gameinfo.gi"
cs2_metamod_searchpath "${CSGO}"
[ ! -e "${CSGO}/gameinfo.gi" ] && ok "no gameinfo.gi (not installed yet): nothing created" \
    || fail "no gameinfo.gi: a file was created"

new_case trailing lf 1
sed -i $'s/^\t\t\tGame\tcsgo$/&  /' "${CSGO}/gameinfo.gi"
cp "${CSGO}/gameinfo.gi" "${CSGO}/gameinfo.gi.orig"
cs2_metamod_searchpath "${CSGO}"
[ "$(mm_count)" = 1 ] && ok "trailing blanks after 'Game csgo': still matched" \
    || fail "trailing blanks after 'Game csgo': not matched"

if [ "${FAILED}" -ne 0 ]; then
    echo "FAILED"
    exit 1
fi
echo "all passed"
