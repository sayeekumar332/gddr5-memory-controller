#!/bin/bash
# Run lifecycle pyuvm tests: run_life.sh <config name from life_configs.txt> <test> [extra make args]
cd "$(dirname "$0")" || exit 1
cfg=$1; test=$2; shift 2
params=$(grep "^$cfg|" life_configs.txt | cut -d'|' -f2-)
[ -n "$params" ] || { echo "unknown config $cfg"; exit 2; }
make TEST="$test" TAG="_$cfg" PARAMS="$params" "$@"
