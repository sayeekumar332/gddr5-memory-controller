# Timing constraints for the GDDR5 controller blocks (one clock, port `clk`). Read with `source` from
# synth/sta.tcl after the design is linked; every value can be overridden through an environment
# variable so that one file serves all configurations:
#   PERIOD      clock period in ns                         (default 7.0)
#   IN_DELAY    input delay, ns, on every input but clk    (default 0)
#   OUT_DELAY   output delay, ns, on every output          (default 0)
#   UNCERTAINTY setup and hold clock uncertainty, ns       (default 0)
# The defaults are an ideal clock with no I/O budget, which is what `synth/README.md` reports. They are
# not a real interface budget: the device timing (WCK, DQ setup and hold) is the PHY's job and there is
# no PHY here. rst_n is synchronous (sampled by the clock), so there is no false path on it.

proc env_or {name default} {
    if {[info exists ::env($name)] && $::env($name) ne ""} { return $::env($name) }
    return $default
}

set period      [env_or PERIOD 7.0]
set in_delay    [env_or IN_DELAY 0]
set out_delay   [env_or OUT_DELAY 0]
set uncertainty [env_or UNCERTAINTY 0]

create_clock -name clk -period $period [get_ports clk]
set data_inputs [lsearch -inline -all -not -exact [all_inputs] [get_ports clk]]
set_input_delay  $in_delay  -clock clk $data_inputs
set_output_delay $out_delay -clock clk [all_outputs]
if {$uncertainty != 0} {
    set_clock_uncertainty $uncertainty [get_clocks clk]
}
