#!/bin/sh
# Technology-map one configuration to the Nangate 45 nm open cell library (slow corner) and time it with OpenSTA.
# Library: OpenSTA's examples/nangate45_slow.lib.gz, downloaded to build/lib (not committed).
# Usage: synth/map.sh <name> [clock period in ns, default 7.0]
# Writes build/synth/<name>/{mapped.v,mapped_stat.txt,sta.txt}.
set -eu
NAME=$1
PERIOD=${2:-7.0}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LIB=$ROOT/build/lib/nangate45_slow.lib
if [ ! -f "$LIB" ]; then
  mkdir -p "$ROOT/build/lib"
  curl -fsSL https://raw.githubusercontent.com/The-OpenROAD-Project/OpenSTA/master/examples/nangate45_slow.lib.gz | gzip -dc > "$LIB"
fi
LINE=$(grep -E "^$NAME[[:space:]]*\|" "$ROOT/synth/configs.txt") || { echo "unknown configuration $NAME" >&2; exit 2; }
TOP=$(echo "$LINE" | cut -d'|' -f2 | tr -d ' ')
PARAMS=$(echo "$LINE" | cut -d'|' -f3)
OUT=$ROOT/build/synth/$NAME
mkdir -p "$OUT"
SRC=$(ls "$ROOT"/rtl/*.v | tr '\n' ' ')
CHP=""
for p in $PARAMS; do CHP="$CHP chparam -set ${p%%=*} ${p#*=} $TOP;"; done
printf "set_driving_cell BUF_X1\nset_load 0.01\n" > "$OUT/abc.constr"
cat > "$OUT/map.ys" <<YS
read_verilog -DSYNTHESIS -I$ROOT/rtl $SRC
$CHP
read_liberty -lib -ignore_miss_dir $LIB
hierarchy -check -top $TOP
synth -nofsm -flatten -top $TOP
dfflibmap -liberty $LIB
abc -liberty $LIB -constr $OUT/abc.constr -D $(echo "$PERIOD" | awk '{printf "%d", $1*1000}')
hilomap -hicell LOGIC1_X1 Z -locell LOGIC0_X1 Z
opt_clean
check -assert
tee -o $OUT/mapped_stat.txt stat -liberty $LIB
write_verilog -noattr -noexpr -nohex $OUT/mapped.v
YS
yosys -q -l "$OUT/map.log" "$OUT/map.ys" > /dev/null
STA=${STA:-sta}
if ! command -v "$STA" > /dev/null 2>&1; then
  echo "$NAME mapped to Nangate45 (slow): $(grep -E 'Number of cells' "$OUT/mapped_stat.txt" | head -1 | xargs); OpenSTA ('$STA') not found, no timing run"
  exit 0
fi
cat > "$OUT/sta.tcl" <<TCL
read_liberty $LIB
read_verilog $OUT/mapped.v
link_design $TOP
create_clock -name clk -period $PERIOD [get_ports clk]
set_input_delay 0 -clock clk [lsearch -inline -all -not -exact [all_inputs] [get_ports clk]]
set_output_delay 0 -clock clk [all_outputs]
report_checks -path_delay max -group_path_count 1 -format full
report_worst_slack -max
report_worst_slack -min
report_tns
TCL
$STA -no_init -exit "$OUT/sta.tcl" > "$OUT/sta.txt" 2>&1
echo "$NAME mapped to Nangate45 (slow), period $PERIOD ns:"
grep -E "Chip area|Number of cells" "$OUT/mapped_stat.txt" | head -2
grep -E "^worst slack|^tns" "$OUT/sta.txt"
