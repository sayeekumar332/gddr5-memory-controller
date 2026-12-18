# cocotb tests (Icarus Verilog, Verilog-2005)
#   make                       run the gddr5_cmd_enc tests
#   make DUT=bank_fsm          run the gddr5_bank_fsm tests
#   make DUT=ctrl_core        run the end-to-end controller-core tests
#   make DUT=refresh          run the gddr5_refresh tests
#   make DUT=core_ext         external command port of gddr5_ctrl_core
#   make DUT=ctrl_ref_ab      all-bank refresh inside gddr5_ctrl_core (system test)
#   make DUT=hynix_ref        the same on the H5GQ2H24AFR wrapper
#   make DUT=top_init         power-up sequence inside gddr5_ctrl_top
#   make DUT=core_drain       the drain input of gddr5_ctrl_core
#   make DUT=top_power        power-down and self-refresh inside gddr5_ctrl_top
#   make DUT=hynix_power      the same on the H5GQ2H24AFR wrapper
#   make DUT=top_train        WCK2CK training inside gddr5_ctrl_top (system test)
#   make DUT=hynix_train      the same on the H5GQ2H24AFR wrapper
#   make DUT=wck_train        run the gddr5_wck_train (WCK2CK training) tests
#   make DUT=addr_train       run the gddr5_addr_train (address training) tests
#   make DUT=power            run the gddr5_power (power-down, self-refresh) tests
#   make DUT=hynix_mr         mode-register table of the H5GQ2H24AFR wrapper
#   make DUT=hynix_init       the same on the H5GQ2H24AFR wrapper
#   make DUT=init             run the gddr5_init (power-up sequencer) tests
#   make DUT=refresh_ab       run the gddr5_refresh_ab (all-bank refresh) tests
#   make DUT=hynix            run the SK hynix H5GQ2H24AFR configuration end to end
#   make DUT=data             data path (write queue, DQ timing, read return) with a device model
#   make DUT=ctrl_top         run the end-to-end top-level tests
#   make DUT=addr_map         run the gddr5_addr_map tests
#   make DUT=req_fifo         run the gddr5_req_fifo tests
#   make DUT=sched            run the gddr5_sched tests
#   make DUT=timing           run the gddr5_timing tests
#   make DUT=bank_fsm TAG=_small PARAMS="-Pgddr5_bank_fsm.TRCDRD=4 ..."
#                              same tests with other timing parameters
#   make clean                 remove build output

SIM                 ?= icarus

# Wall-clock guard for every simulator run (seconds). The tests carry simulation-time timeouts
# (see the comment above the first test in each test_*.py); this stops anything that never
# returns to the simulator, such as a Python loop that does not await.
WALL_TIMEOUT_S      ?= 1200
SIM_CMD_PREFIX      ?= timeout $(WALL_TIMEOUT_S)
TOPLEVEL_LANG       = verilog
DUT                 ?= cmd_enc
TAG                 ?=

RTL_DIR             := $(abspath $(CURDIR)/../rtl)

ifeq ($(DUT),cmd_enc)
TOPLEVEL            = gddr5_cmd_enc
COCOTB_TEST_MODULES = test_cmd_enc
else ifeq ($(DUT),bank_fsm)
TOPLEVEL            = gddr5_bank_fsm
COCOTB_TEST_MODULES = test_bank_fsm
else ifeq ($(DUT),timing)
TOPLEVEL            = gddr5_timing
COCOTB_TEST_MODULES = test_timing
else ifeq ($(DUT),sched)
TOPLEVEL            = gddr5_sched
COCOTB_TEST_MODULES = test_sched
else ifeq ($(DUT),refresh)
TOPLEVEL            = gddr5_refresh
COCOTB_TEST_MODULES = test_refresh
else ifeq ($(DUT),init)
TOPLEVEL            = gddr5_init
COCOTB_TEST_MODULES = test_init
else ifeq ($(DUT),refresh_ab)
TOPLEVEL            = gddr5_refresh_ab
COCOTB_TEST_MODULES = test_refresh_ab
else ifeq ($(DUT),core_ext)
TOPLEVEL            = gddr5_ctrl_core
COCOTB_TEST_MODULES = test_core_ext
else ifeq ($(DUT),ctrl_ref_ab)
TOPLEVEL            = gddr5_ctrl_core
COCOTB_TEST_MODULES = test_ctrl_refresh_ab
else ifeq ($(DUT),hynix_ref)
TOPLEVEL            = gddr5_h5gq2h24afr
COCOTB_TEST_MODULES = test_ctrl_refresh_ab
else ifeq ($(DUT),ctrl_top)
TOPLEVEL            = gddr5_ctrl_top
COCOTB_TEST_MODULES = test_ctrl_top
else ifeq ($(DUT),data)
TOPLEVEL            = gddr5_ctrl_data
COCOTB_TEST_MODULES = test_data
else ifeq ($(DUT),datapath)
TOPLEVEL            = gddr5_datapath
COCOTB_TEST_MODULES = test_datapath_unit
else ifeq ($(DUT),addr_map)
TOPLEVEL            = gddr5_addr_map
COCOTB_TEST_MODULES = test_addr_map
else ifeq ($(DUT),req_fifo)
TOPLEVEL            = gddr5_req_fifo
COCOTB_TEST_MODULES = test_req_fifo
else ifeq ($(DUT),hynix)
TOPLEVEL            = gddr5_h5gq2h24afr
COCOTB_TEST_MODULES = test_ctrl_top
else ifeq ($(DUT),top_init)
TOPLEVEL            = gddr5_ctrl_top
COCOTB_TEST_MODULES = test_top_init
else ifeq ($(DUT),hynix_init)
TOPLEVEL            = gddr5_h5gq2h24afr
COCOTB_TEST_MODULES = test_top_init
else ifeq ($(DUT),hynix_mr)
TOPLEVEL            = gddr5_h5gq2h24afr
COCOTB_TEST_MODULES = test_hynix_mr
else ifeq ($(DUT),top_train)
TOPLEVEL            = gddr5_ctrl_top
COCOTB_TEST_MODULES = test_top_train
else ifeq ($(DUT),hynix_train)
TOPLEVEL            = gddr5_h5gq2h24afr
COCOTB_TEST_MODULES = test_top_train
else ifeq ($(DUT),wck_train)
TOPLEVEL            = gddr5_wck_train
COCOTB_TEST_MODULES = test_wck_train
else ifeq ($(DUT),addr_train)
TOPLEVEL            = gddr5_addr_train
COCOTB_TEST_MODULES = test_addr_train
else ifeq ($(DUT),power)
TOPLEVEL            = gddr5_power
COCOTB_TEST_MODULES = test_power
else ifeq ($(DUT),core_drain)
TOPLEVEL            = gddr5_ctrl_core
COCOTB_TEST_MODULES = test_core_drain
else ifeq ($(DUT),top_power)
TOPLEVEL            = gddr5_ctrl_top
COCOTB_TEST_MODULES = test_top_power
else ifeq ($(DUT),hynix_power)
TOPLEVEL            = gddr5_h5gq2h24afr
COCOTB_TEST_MODULES = test_top_power
else ifeq ($(DUT),ctrl_core)
TOPLEVEL            = gddr5_ctrl_core
COCOTB_TEST_MODULES = test_ctrl_core
else
$(error unknown DUT '$(DUT)')
endif

ifneq ($(filter data datapath ctrl_core ctrl_top hynix ctrl_ref_ab hynix_ref core_ext top_init hynix_init hynix_mr core_drain top_power hynix_power top_train hynix_train wck_train,$(DUT)),)
VERILOG_SOURCES     = $(filter-out %.vh,$(wildcard $(RTL_DIR)/*.v))
else
VERILOG_SOURCES     = $(RTL_DIR)/$(TOPLEVEL).v $(if $(filter timing,$(DUT)),$(RTL_DIR)/gddr5_act_window.v)
endif
COMPILE_ARGS       += -g2005 -I$(RTL_DIR) $(PARAMS)
SIM_BUILD           = sim_build_$(DUT)$(TAG)
COCOTB_RESULTS_FILE = results_$(DUT)$(TAG).xml

include $(shell cocotb-config --makefiles)/Makefile.sim

clean::
	rm -rf sim_build_* results_*.xml results.xml __pycache__
