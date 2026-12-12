#!/bin/bash
# Runs ON the Raspberry Pi 3 Model A+ (Milestone 6, step 0). Records the board and OS
# state for a benchmark session, as the board protocol in PLAN.md requires, and probes
# which perf events this kernel actually counts.
#
#   pi_m6_env.sh <dir-with-files-to-hash>
#
# Prints a plain-text record to stdout. Every command is shown with its exit status, so
# a failed probe is visible in the record instead of silently missing. Cooling and the
# power supply cannot be read from the board; they are written by the host-side caller
# as stated by the user. Nothing here changes the system: the only privileged action is
# a sudo -n check, and drop_caches is NOT exercised here.
set -u
DIR=${1:?usage: pi_m6_env.sh <dir-with-files-to-hash>}

run() { # title, command...
  local title=$1; shift
  echo "### $title"
  echo "\$ $*"
  "$@" 2>&1
  echo "[exit $?]"
  echo
}

echo "# arm-llm.s Milestone 6 board snapshot"
echo "date_utc: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo
run "board model"        tr -d '\0' < /proc/device-tree/model
echo
run "kernel"             uname -a
run "OS release"         cat /etc/os-release
run "firmware"           vcgencmd version
run "memory"             free -m
run "GPU split (arm)"    vcgencmd get_mem arm
run "GPU split (gpu)"    vcgencmd get_mem gpu
run "governor (cpu0)"    cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor
run "frequency limits"   cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_min_freq /sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq
run "ARM clock"          vcgencmd measure_clock arm
run "temperature"        vcgencmd measure_temp
run "throttle state"     vcgencmd get_throttled
run "time sync"          timedatectl show -p NTPSynchronized -p NTP
run "load"               cat /proc/loadavg
run "page-cache drop needs sudo -n" sudo -n true
run "perf version"       perf --version
run "perf_event_paranoid" cat /proc/sys/kernel/perf_event_paranoid
run "PMU name"           ls /sys/bus/event_source/devices
run "PMU events exposed" ls /sys/bus/event_source/devices/armv8_cortex_a53/events
run "GNU time"           /usr/bin/time --version
run "file hashes"        bash -c "cd '$DIR' && sha256sum stories15M.bin tokenizer.bin"

# perf stat probes: groups of at most 6 events (the A53 has six counters), user space
# only (paranoid 2), on a fixed CPU-bound and memory-bound command. A group is usable
# only if every event is counted 100 % of the time (no "<not counted>", no
# "<not supported>", no multiplexing percentage).
PROBE="dd if=/dev/zero of=/dev/null bs=1M count=300 status=none"
G1="cycles:u,instructions:u,armv8_cortex_a53/l1d_cache_refill/u,armv8_cortex_a53/l1d_cache/u,armv8_cortex_a53/l2d_cache/u,armv8_cortex_a53/l2d_cache_refill/u"
G2="cycles:u,armv8_cortex_a53/bus_access/u,armv8_cortex_a53/mem_access/u,armv8_cortex_a53/l1d_tlb_refill/u,armv8_cortex_a53/br_mis_pred/u,armv8_cortex_a53/l1i_cache_refill/u"
run "perf probe G1" perf stat -x, -e "{$G1}" -- $PROBE
run "perf probe G2" perf stat -x, -e "{$G2}" -- $PROBE
echo "# end of snapshot"
