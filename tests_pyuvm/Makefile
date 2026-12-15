# pyuvm environment for gddr5_ctrl_top, run under cocotb with Icarus Verilog.
#
#   make TEST=smoke                 one test (smoke random linear bank_sweep conflict burst
#                                   sparse closure)
#   make TEST=closure TAG=_x PARAMS="-Pgddr5_ctrl_top.MAP_XOR=1"   same test, other parameters
#   make clean
#
# PYTHONPATH also holds ../tests_cocotb: the scoreboard reuses the bank, timing and pin
# reference models written there (they are independent of the RTL).

SIM                 ?= icarus
WALL_TIMEOUT_S      ?= 1200
SIM_CMD_PREFIX      ?= timeout $(WALL_TIMEOUT_S)
TOPLEVEL_LANG       = verilog
TEST                ?= smoke
TAG                 ?=
RTL_DIR             ?= $(abspath $(CURDIR)/../rtl)

# DUT=data runs the same environment on gddr5_ctrl_data (data path); parameters are then
# -Pgddr5_ctrl_data.<NAME>=<value>.
DUT                 ?= top
ifeq ($(DUT),data)
TOPLEVEL            = gddr5_ctrl_data
else
TOPLEVEL            = gddr5_ctrl_top
endif
COCOTB_TEST_MODULES = test_top_uvm
VERILOG_SOURCES     = $(filter-out %.vh,$(wildcard $(RTL_DIR)/*.v))
COMPILE_ARGS       += -g2005 -I$(RTL_DIR) $(PARAMS)
SIM_BUILD           = sim_build_$(DUT)_$(TEST)$(TAG)
COCOTB_RESULTS_FILE = results_$(DUT)_$(TEST)$(TAG).xml
export TEST
export PYTHONPATH  := $(CURDIR):$(abspath $(CURDIR)/../tests_cocotb):$(PYTHONPATH)

include $(shell cocotb-config --makefiles)/Makefile.sim

clean::
	rm -rf sim_build_* results_*.xml results.xml __pycache__ coverage_*.xml
