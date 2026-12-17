# OpenSTA run for one mapped netlist. Called by synth/map.sh; also usable by hand:
#   LIB=build/lib/nangate45_slow.lib NETLIST=build/synth/core_default/mapped.v TOP=gddr5_ctrl_core \
#   PERIOD=7.0 sta -no_init -exit synth/sta.tcl
# Environment: LIB, NETLIST, TOP (required); PERIOD, IN_DELAY, OUT_DELAY, UNCERTAINTY (see gddr5.sdc);
# SWEEP (optional, a list of periods in ns): also prints the setup slack of the same netlist at each.
# Output lines that other scripts read: "worst slack max", "worst slack min", "tns max" (OpenSTA's own
# lines) and "summary:" (this script's one-line result).

proc need {name} {
    if {![info exists ::env($name)] || $::env($name) eq ""} {
        puts "sta.tcl: environment variable $name is not set"
        exit 2
    }
    return $::env($name)
}

# Worst setup slack and worst hold slack right now, as a two-element list in ns.
# sta::worst_slack_cmd returns seconds (OpenSTA's internal unit), hence the 1e9.
proc slacks {} {
    return [list [expr {[sta::worst_slack_cmd max] * 1e9}] [expr {[sta::worst_slack_cmd min] * 1e9}]]
}

# The shortest period the netlist could run at with these constraints, if nothing else changed:
# the clock period minus the worst setup slack. Valid because the I/O delays are fixed numbers and
# the clock is ideal. The netlist itself was mapped for another period, so this is not what a run
# mapped for the shorter period would reach.
proc min_period {period wns} {
    return [expr {$period - $wns}]
}

set lib     [need LIB]
set netlist [need NETLIST]
set top     [need TOP]

read_liberty $lib
read_verilog $netlist
link_design $top
source [file join [file dirname [info script]] gddr5.sdc]

report_checks -path_delay max -group_path_count 1 -format full
report_worst_slack -max
report_worst_slack -min
report_tns

lassign [slacks] wns whs
puts [format "summary: period %.3f ns, setup slack %.3f ns, hold slack %.3f ns, minimum period for this netlist %.3f ns" \
    $period $wns $whs [min_period $period $wns]]

if {[info exists ::env(SWEEP)] && $::env(SWEEP) ne ""} {
    puts "sweep (same netlist, constraint period changed only):"
    foreach p $::env(SWEEP) {
        create_clock -name clk -period $p [get_ports clk]
        lassign [slacks] w h
        puts [format "  period %7.3f ns  setup slack %7.3f ns  hold slack %6.3f ns" $p $w $h]
    }
}
