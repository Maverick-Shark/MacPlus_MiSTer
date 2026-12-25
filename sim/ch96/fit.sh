#!/usr/bin/env bash
# Run after the Quartus build. Neither report changes project assignments.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
quartus_sta -t sim/ch96/check_cdc.tcl
# Calibration moves the capture clock. The build cuts that path, so the
# post-flow check confirms placement but cannot obtain the clock arrival
# times. Re-open the fitted netlist without that cut to measure skew only.
sed '/^set_false_path /d' MacPlus_ch96.sdc > "$work/measure.sdc"
sed '/^read_sdc$/c\
read_sdc template/Template_ch96.sdc\
read_sdc [file join [file dirname [info script]] measure.sdc]' \
    template/sys/psram/psram_place_check.tcl > "$work/skew.tcl"
quartus_sta -t "$work/skew.tcl" compile MacPlus_ch96 MacPlus_ch96 | tee "$work/skew.log"
test "$(grep -c 'read-capture skew .* ns' "$work/skew.log")" = 2
