#!/bin/sh
# Generic synthesis of one configuration, with the checks that make "synthesizable" mean something:
#   - Yosys reads the RTL with -DSYNTHESIS and elaborates the top
#   - `check -assert` finds no problems (no multiple drivers, no combinational loops, no undriven wires)
#   - no latch is inferred
#   - the gate netlist is proved equivalent to the elaborated RTL (equiv_induct)
# Writes build/synth/<name>/{gen.v,synth.log,stat.txt}.
# Usage: synth/synth.sh <name>      (configuration from synth/configs.txt)
set -eu
NAME=$1
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LINE=$(grep -E "^$NAME[[:space:]]*\|" "$ROOT/synth/configs.txt") || { echo "unknown configuration $NAME" >&2; exit 2; }
TOP=$(echo "$LINE" | cut -d'|' -f2 | tr -d ' ')
PARAMS=$(echo "$LINE" | cut -d'|' -f3)
OUT=$ROOT/build/synth/$NAME
mkdir -p "$OUT"
SRC=$(ls "$ROOT"/rtl/*.v | tr '\n' ' ')
CHP=""
for p in $PARAMS; do CHP="$CHP chparam -set ${p%%=*} ${p#*=} $TOP;"; done
cat > "$OUT/synth.ys" <<YS
read_verilog -DSYNTHESIS -I$ROOT/rtl $SRC
$CHP
hierarchy -check -top $TOP
proc
flatten
memory_map
opt_clean -purge
design -save gold
synth -nofsm -flatten -top $TOP
check -assert
select -assert-none t:\$dlatch t:\$_DLATCH_* t:\$_DLATCHSR_*
tee -o $OUT/stat.txt stat
write_verilog -noattr $OUT/gen.v
design -stash gate
design -copy-from gold -as gold $TOP
design -copy-from gate -as gate $TOP
equiv_make gold gate eq
hierarchy -top eq
equiv_simple -seq 2
equiv_induct -seq 2
tee -o $OUT/equiv.txt equiv_status
equiv_status -assert
YS
yosys -q -l "$OUT/synth.log" "$OUT/synth.ys" > /dev/null
echo "$NAME: synthesized, 0 check problems, no latches, netlist equivalent to RTL"
grep -E "Number of cells" "$OUT/stat.txt" | head -1
