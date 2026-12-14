#!/bin/sh
# Gate-level simulation: run the pyuvm `closure` test (scoreboard and coverage) on the netlists of one
# configuration, once on the generic gate netlist and once on the Nangate45-mapped netlist.
# Needs synth/synth.sh and synth/map.sh to have run for the configuration. Only configurations
# whose top is gddr5_ctrl_top (the pyuvm environment drives that top).
# Usage: synth/gatesim.sh <name>
set -eu
NAME=$1
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LINE=$(grep -E "^$NAME[[:space:]]*\|" "$ROOT/synth/configs.txt") || { echo "unknown configuration $NAME" >&2; exit 2; }
TOP=$(echo "$LINE" | cut -d'|' -f2 | tr -d ' ')
PARAMS=$(echo "$LINE" | cut -d'|' -f3)
[ "$TOP" = gddr5_ctrl_top ] || { echo "$NAME: top is $TOP, no gate-level run"; exit 0; }
OUT=$ROOT/build/synth/$NAME
LIB=$ROOT/build/lib/nangate45_slow.lib
mkdir -p "$OUT/gl_gen" "$OUT/gl_map"
cp "$OUT/gen.v" "$OUT/gl_gen/gddr5_ctrl_top.v"
cp "$OUT/mapped.v" "$OUT/gl_map/gddr5_ctrl_top.v"
yosys -q -p "read_liberty -ignore_miss_func -ignore_miss_dir $LIB; write_verilog -noattr $OUT/gl_map/cells_sim.v"
for d in gl_gen gl_map; do
  NETLIST_PARAMS="$PARAMS" make -C "$ROOT/tests_pyuvm" TEST=closure TAG=_${NAME}_$d RTL_DIR="$OUT/$d" > "$OUT/$d.log" 2>&1 \
    || { echo "$NAME $d: FAIL (see $OUT/$d.log)"; exit 1; }
  echo "$NAME $d: $(grep -o 'scoreboard: .*' "$OUT/$d.log" | head -1); $(grep -o 'functional coverage: .*' "$OUT/$d.log" | head -1)"
done
