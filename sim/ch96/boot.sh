#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=${1:-$(mktemp -d)}
mkdir -p "$work"
work=$(cd "$work" && pwd)
if [ "$#" = 0 ]; then trap 'rm -rf -- "$work"' EXIT; fi
if [[ -f releases/boot0.rom ]]; then cp releases/boot0.rom "$work/boot0.rom"; fi
test -s "$work/boot0.rom" || { echo "Missing releases/boot0.rom" >&2; exit 1; }
cp rtl/fx68k/*.mem "$work/"
printf '`define BUILD_DATE "000000"\n' > "$work/build_id.v"
# PS2DIV=0. Bring the disabled PS/2 block's declarations into scope.
sed '/wire        io_strobe=/i\
reg kbd_we, kbd_rd, mouse_we, mouse_rd;\
reg [7:0] kbd_data, mouse_data;\
wire [8:0] kbd_data_host, mouse_data_host;' template/sys/hps_io.sv > "$work/hps_io.sv"
# Exercise the stock FX68K only. Leave the alternate TG68K uninstantiated.
sed -n '/^module tg68k /,/^);/p' rtl/tg68k/tg68k.v > "$work/tg.v"
echo endmodule >> "$work/tg.v"
ghdl synth --std=08 -fsynopsys --out=verilog rtl/via6522.vhd -e via6522 > "$work/via.v"
# Verilator requires a constant array for the keyboard lookup table.
sed 's/^wire \[9:0\] code/localparam [9:0] code/' rtl/ps2_kbd.sv > "$work/keys.sv"
mapfile -t rtl < <(tr -d '\r"' < files.qip | awk '$3 ~ /^(SYSTEMVERILOG_FILE|VERILOG_FILE)$/ && $4 !~ /sdram.v|ps2_kbd/ {print $4}')
verilator --cc --exe --build -j 1 --output-split 999999 --output-split-cfuncs 999999 \
    -O2 --top-module boot --Mdir "$work/obj" -Wno-fatal -Wno-BLKANDNBLK \
    -Wno-PROCASSWIRE -Wno-PINMISSING -Wno-WIDTH -Wno-TIMESCALEMOD \
    -I"$work" -I"$PWD" -Irtl -DMISTER_CHAMELEON96 \
    sim/ch96/boot.sv rtl/ch96/mac_memory.sv rtl/fx68k/{fx68k,fx68kAlu,uaddrPla}.sv \
    "$work"/{tg.v,via.v,hps_io.sv,keys.sv} "${rtl[@]}" template/sys/{math,video_freak}.sv \
    "$PWD/sim/ch96/boot.cpp"
disk="$PWD/media/Disk605.dsk"
args=()
if [[ ${WARM_BOOT:-0} == 1 ]]; then args=(+warm); fi
(cd "$work"; obj/Vboot "$disk" "${args[@]}")
