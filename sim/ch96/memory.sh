#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
base=template/sys/psram
iverilog -g2012 -s tb_memory -Ptb_memory.RETRY="${RETRY:-0}" \
    -Ptb_memory.FULL="${FULL:-0}" -o "$work/memory" sim/ch96/tb_memory.sv rtl/ch96/*.sv \
    "$base"/{psram,psram_cal3,psram_dps}.sv "$base/sim/aps6404l_model.sv"
vvp "$work/memory"
