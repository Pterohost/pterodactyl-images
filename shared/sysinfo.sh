#!/bin/bash
# Pterohost container diagnostics.
# Prints JDK, CPU, memory, disk and network info at startup.
# Defensive: every probe has a fallback, never aborts the container.

set -u

C_RESET=$'\033[0m'
C_DIM=$'\033[2m'
C_BOLD=$'\033[1m'
C_CYAN=$'\033[0;36m'
C_MAG=$'\033[0;35m'
C_GREEN=$'\033[0;32m'
C_YELLOW=$'\033[0;33m'

hr() { printf '%b\n' "${C_DIM}--------------------------------------------------------------------${C_RESET}"; }
row() { printf '  %b%-16s%b %s\n' "${C_CYAN}" "$1" "${C_RESET}" "$2"; }

# ---------- CPU ----------
cpu_model="unknown"
if [ -r /proc/cpuinfo ]; then
    cpu_model=$(awk -F': ' '/^model name/ {print $2; exit}' /proc/cpuinfo)
    [ -z "$cpu_model" ] && cpu_model=$(awk -F': ' '/^Model/ {print $2; exit}' /proc/cpuinfo)
fi

cpu_cores=""
if command -v nproc >/dev/null 2>&1; then
    cpu_cores=$(nproc 2>/dev/null)
fi
[ -z "$cpu_cores" ] && cpu_cores=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo "?")

cpu_quota=""
if [ -r /sys/fs/cgroup/cpu.max ]; then
    read -r q p < /sys/fs/cgroup/cpu.max 2>/dev/null
    if [ "$q" != "max" ] && [ -n "$q" ] && [ -n "$p" ] && [ "$p" -gt 0 ] 2>/dev/null; then
        cpu_quota=$(awk -v q="$q" -v p="$p" 'BEGIN{printf "%.2f", q/p}')
    fi
elif [ -r /sys/fs/cgroup/cpu/cpu.cfs_quota_us ] && [ -r /sys/fs/cgroup/cpu/cpu.cfs_period_us ]; then
    q=$(cat /sys/fs/cgroup/cpu/cpu.cfs_quota_us 2>/dev/null)
    p=$(cat /sys/fs/cgroup/cpu/cpu.cfs_period_us 2>/dev/null)
    if [ -n "$q" ] && [ "$q" -gt 0 ] 2>/dev/null && [ -n "$p" ] && [ "$p" -gt 0 ] 2>/dev/null; then
        cpu_quota=$(awk -v q="$q" -v p="$p" 'BEGIN{printf "%.2f", q/p}')
    fi
fi

# ---------- Memory ----------
mem_limit_bytes=""
if [ -r /sys/fs/cgroup/memory.max ]; then
    v=$(cat /sys/fs/cgroup/memory.max 2>/dev/null)
    [ "$v" != "max" ] && mem_limit_bytes="$v"
elif [ -r /sys/fs/cgroup/memory/memory.limit_in_bytes ]; then
    v=$(cat /sys/fs/cgroup/memory/memory.limit_in_bytes 2>/dev/null)
    # 9223372036854771712 is the "unlimited" sentinel
    if [ -n "$v" ] && [ "$v" != "9223372036854771712" ]; then
        mem_limit_bytes="$v"
    fi
fi

mem_total_kb=$(awk '/^MemTotal/ {print $2; exit}' /proc/meminfo 2>/dev/null)
mem_total_bytes=""
[ -n "$mem_total_kb" ] && mem_total_bytes=$((mem_total_kb * 1024))

human_bytes() {
    awk -v b="$1" 'BEGIN{
        if (b == "" || b+0 == 0) { print "n/a"; exit }
        split("B KiB MiB GiB TiB", u, " "); i=1;
        while (b >= 1024 && i < 5) { b /= 1024; i++ }
        printf "%.2f %s", b, u[i]
    }'
}

# Round bytes up to the nearest realistic memory size (in GiB).
# Hides the small overhead that the kernel/BIOS reserves on bare metal
# (e.g. 124.92 GiB host -> 128 GiB).
human_bytes_rounded_gib() {
    awk -v b="$1" 'BEGIN{
        if (b == "" || b+0 == 0) { print "n/a"; exit }
        gib = b / 1073741824
        n = split("1 2 4 8 12 16 24 32 48 64 96 128 160 192 256 320 384 512 768 1024 1536 2048 3072 4096", std, " ")
        for (i = 1; i <= n; i++) {
            if (gib <= std[i] * 1.02) { printf "%d GiB", std[i]; exit }
        }
        printf "%d GiB", int(gib + 0.5)
    }'
}

# ---------- Network ----------
internal_ip=$(ip route get 1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if ($i=="src") {print $(i+1); exit}}')
[ -z "$internal_ip" ] && internal_ip=$(hostname -i 2>/dev/null | awk '{print $1}')
[ -z "$internal_ip" ] && internal_ip="n/a"

# ---------- Hostname ----------
# Resolution order:
#   1) PTEROHOST_NODE env var (set per-node in Wings docker env)
#   2) /etc/pterohost/nodes.tsv  (shipped with the image, can be edited in repo)
#   3) reverse DNS lookup
#   4) plain container hostname
host_name=""
if [ -n "${PTEROHOST_NODE:-}" ]; then
    host_name="$PTEROHOST_NODE"
fi
if [ -z "$host_name" ] && [ -r /etc/pterohost/nodes.tsv ]; then
    host_name=$(awk -v ip="$internal_ip" '$1==ip {print $2; exit}' /etc/pterohost/nodes.tsv 2>/dev/null)
fi
if [ -z "$host_name" ] && command -v getent >/dev/null 2>&1; then
    host_name=$(getent hosts "$internal_ip" 2>/dev/null | awk '{print $2; exit}')
fi
[ -z "$host_name" ] && host_name=$(hostname 2>/dev/null || echo "?")

# ---------- Runtime ----------
# The JDK/GC rows only make sense on the Java line. A Source or SteamCMD image
# printing "JDK: not detected / Recommended GC: G1" is noise at best and
# misleading at worst, so each image states its own runtime instead.
jdk_line=""
jdk_vendor=""
if command -v java >/dev/null 2>&1; then
    # The launcher echoes JDK_JAVA_OPTIONS / JAVA_TOOL_OPTIONS / _JAVA_OPTIONS
    # ("NOTE: Picked up ...") ahead of the version, so with any of them set the
    # JDK row used to show that note instead of the version. The probe runs
    # without them; the options are reported on their own row below.
    jdk_raw=$(env -u JDK_JAVA_OPTIONS -u JAVA_TOOL_OPTIONS -u _JAVA_OPTIONS java -version 2>&1 \
        | grep -v -e '^NOTE: Picked up ' -e '^Picked up ' | head -3)
    jdk_line=$(printf '%s\n' "$jdk_raw" | head -1)
    jdk_vendor=$(printf '%s\n' "$jdk_raw" | sed -n '2p')
fi

# Image tag: PTEROHOST_IMAGE is the current name, PTEROHOST_JDK_TAG the legacy
# one the Java images still set.
image_tag="${PTEROHOST_IMAGE:-${PTEROHOST_JDK_TAG:-unknown}}"

# ---------- Render ----------
printf '%b' "${C_MAG}"
[ -r /motd.txt ] && cat /motd.txt
printf '%b\n' "${C_RESET}"

hr
printf '  %b%s%b\n' "${C_BOLD}" "Container diagnostics" "${C_RESET}"
hr

row "Image"          "${image_tag}"

# Java line: report the JDK that will actually run the server and the GC the
# tag is built around.
if [ -n "${jdk_line}" ]; then
    row "JDK"            "${jdk_line}"
    [ -n "$jdk_vendor" ] && row ""            "${jdk_vendor}"
    [ -n "${PTEROHOST_GC:-}" ] && row "Recommended GC" "${PTEROHOST_GC}"
fi

# The JVM itself prints "NOTE: Picked up JDK_JAVA_OPTIONS: ..." (or "Picked up
# JAVA_TOOL_OPTIONS: ...") when the server starts, and customers read that line
# as an error. Say what it is. Outside the Java block on purpose: Zomboid runs
# its own bundled JRE, so `java` is not on PATH there, but the egg sets
# JAVA_TOOL_OPTIONS and the game's JVM echoes it all the same.
for jvm_var in JDK_JAVA_OPTIONS JAVA_TOOL_OPTIONS; do
    if [ -n "${!jvm_var:-}" ]; then
        row "JVM options"    "${jvm_var}=${!jvm_var}"
        row ""               "set by Pterohost - the 'Picked up ${jvm_var}' line below is expected"
    fi
done

# Game images describe themselves: what runs, and what this image does for it.
[ -n "${PTEROHOST_RUNTIME:-}" ] && row "Runtime"        "${PTEROHOST_RUNTIME}"
[ -n "${PTEROHOST_STEAM_APP:-}" ] && row "Steam app"      "${PTEROHOST_STEAM_APP}"
[ -n "${PTEROHOST_NOTES:-}" ] && row "Tuning"         "${PTEROHOST_NOTES}"

hr
row "CPU model"      "${cpu_model:-unknown}"
row "CPU cores"      "${cpu_cores}${cpu_quota:+ (quota: ${cpu_quota})}"
row "Memory limit"   "$(human_bytes "${mem_limit_bytes:-}")"
row "Host memory"    "$(human_bytes_rounded_gib "${mem_total_bytes:-}")"
row "Internal IP"    "${internal_ip}"
row "Hostname"       "${host_name}"

hr
printf '  %bPowered by Pterohost%b - %bhttps://pterohost.com%b\n' \
    "${C_GREEN}" "${C_RESET}" "${C_YELLOW}" "${C_RESET}"
printf '  %bImages%b: https://github.com/Pterohost/pterodactyl-images\n' "${C_DIM}" "${C_RESET}"
hr
