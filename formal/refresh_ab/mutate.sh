#!/bin/sh
# Mutation check for the refresh_ab proofs. Each mutation is applied to a copy
# of the RTL in a scratch directory (the repository files are never edited) and
# the proof tasks are run; a mutant is "killed" when any task reports FAIL.
# Usage: formal/refresh_ab/mutate.sh        (needs sby, yosys, yosys-smtbmc, z3)
set -u
here=$(cd "$(dirname "$0")" && pwd)
rtl="$here/../../rtl/gddr5_refresh_ab.v"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
tasks="prove_a prove_b coop"

# name|sed expression
cat > "$work/muts.txt" <<'LIST'
overdue_gt|s/if (r_debt >= MAX_DEBT) err_overdue/if (r_debt > MAX_DEBT) err_overdue/
rfc_load_minus2|s/(TRFC > 1) ? (TRFC - 1)/(TRFC > 1) ? (TRFC - 2)/
rp_load_no_minus1|s/(TRP  > 1) ? (TRP  - 1)/(TRP  > 1) ? (TRP)/
valid_needs_debt_gt1|s/(r_debt != 5'd0) \&\& all_idle/(r_debt > 5'd1) \&\& all_idle/
valid_ignores_rp|s/ \&\& (c_rp == 16'd0);/;/
valid_ignores_rfc|s/(c_rfc == 16'd0) \&\& (c_rp == 16'd0)/(c_rp == 16'd0)/
valid_ignores_idle|s/(r_debt != 5'd0) \&\& all_idle/(r_debt != 5'd0)/
urgent_gt|s/(r_debt >= URGENT_DEBT);/(r_debt > URGENT_DEBT);/
need_pre_inverted|s/ref_urgent \&\& !all_idle/ref_urgent \&\& all_idle/
sync_keeps_debt|s/r_debt <= 5.d0;/r_debt <= r_debt;/
timer_ignores_sync|s/(tick || ref_sync) ?/(tick) ?/
take_ignores_valid|s/ref_ack \&\& ref_valid;/ref_ack;/
decrement_by_2|s/r_debt - 5'd1;/r_debt - 5'd2;/
busy_off_by_one|s/(c_rfc != 16'd0);$/(c_rfc > 16'd1);/
timer_reload_long|s/? (TREFI - 1) : (c_timer/? (TREFI) : (c_timer/
pre_gate_needs_idle|s/if (pre_ack)  *c_rp/if (pre_ack \&\& all_idle) c_rp/
err_ack_wrong_cond|s/if (ref_ack \&\& !ref_valid) err_ack/if (ref_ack \&\& !all_idle) err_ack/
LIST

killed=0; total=0; survivors=""
while IFS='|' read -r name expr; do
    [ -z "$name" ] && continue
    d="$work/$name"; mkdir -p "$d"
    sed -e "$expr" "$rtl" > "$d/gddr5_refresh_ab.v"
    if cmp -s "$rtl" "$d/gddr5_refresh_ab.v"; then
        echo "NOCHANGE  $name (pattern did not match)"; continue
    fi
    sed -e 's|\.\./\.\./rtl/gddr5_refresh_ab.v|gddr5_refresh_ab.v|' "$here/refresh_ab.sby" > "$d/refresh_ab.sby"
    cp "$here/gddr5_refresh_ab_formal.v" "$d/"
    total=$((total+1)); result=survived
    for t in $tasks; do
        (cd "$d" && sby -f refresh_ab.sby "$t" > "$t.log" 2>&1)
        if grep -q -E "returned FAIL|DONE \(FAIL" "$d/$t.log"; then result="killed by $t"; break; fi
    done
    case "$result" in killed*) killed=$((killed+1));; *) survivors="$survivors $name";; esac
    printf '%-22s %s\n' "$name" "$result"
done < "$work/muts.txt"
echo "mutants: $total, killed: $killed, survived:${survivors:- none}"
