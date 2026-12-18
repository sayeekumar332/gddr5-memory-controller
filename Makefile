# Top-level developer targets.
#   make lint      Verilator lint (Verilog-2005) of every RTL file
#   make sim       Verilog directed testbenches (Icarus, -g2005)
#   make cocotb    cocotb tests (Icarus)
#   make all       lint + sim + cocotb
#   make clean

IVERILOG ?= iverilog
VVP      ?= vvp
VERILATOR ?= verilator

RTL_FILES := $(filter-out %.vh,$(wildcard rtl/*.v))
BUILD     := build

CORE_SMALL := -Pgddr5_ctrl_core.TRCDRD=4 -Pgddr5_ctrl_core.TRCDWR=3 -Pgddr5_ctrl_core.TRAS=8 -Pgddr5_ctrl_core.TRC=14 -Pgddr5_ctrl_core.TRP=4 -Pgddr5_ctrl_core.TRTP=2 -Pgddr5_ctrl_core.TW2PRE=6 -Pgddr5_ctrl_core.TRFCPB=10 -Pgddr5_ctrl_core.TRRDS=2 -Pgddr5_ctrl_core.TRRDL=3 -Pgddr5_ctrl_core.TFAW=10 -Pgddr5_ctrl_core.T32AW=100 -Pgddr5_ctrl_core.TCCDS=2 -Pgddr5_ctrl_core.TCCDL=4 -Pgddr5_ctrl_core.TW2RS=6 -Pgddr5_ctrl_core.TW2RL=8 -Pgddr5_ctrl_core.TRTW=5 -Pgddr5_ctrl_core.TPPD=2
CORE_FAW   := -Pgddr5_ctrl_core.TRCDRD=2 -Pgddr5_ctrl_core.TRCDWR=2 -Pgddr5_ctrl_core.TRAS=4 -Pgddr5_ctrl_core.TRC=8 -Pgddr5_ctrl_core.TRP=2 -Pgddr5_ctrl_core.TRTP=1 -Pgddr5_ctrl_core.TW2PRE=3 -Pgddr5_ctrl_core.TRFCPB=10 -Pgddr5_ctrl_core.TRRDS=1 -Pgddr5_ctrl_core.TRRDL=2 -Pgddr5_ctrl_core.TFAW=24 -Pgddr5_ctrl_core.T32AW=60 -Pgddr5_ctrl_core.TCCDS=1 -Pgddr5_ctrl_core.TCCDL=2 -Pgddr5_ctrl_core.TW2RS=2 -Pgddr5_ctrl_core.TW2RL=3 -Pgddr5_ctrl_core.TRTW=3 -Pgddr5_ctrl_core.TPPD=1
CORE_W32   := -Pgddr5_ctrl_core.TRCDRD=2 -Pgddr5_ctrl_core.TRCDWR=2 -Pgddr5_ctrl_core.TRAS=4 -Pgddr5_ctrl_core.TRC=8 -Pgddr5_ctrl_core.TRP=2 -Pgddr5_ctrl_core.TRTP=1 -Pgddr5_ctrl_core.TW2PRE=3 -Pgddr5_ctrl_core.TRFCPB=10 -Pgddr5_ctrl_core.TRRDS=1 -Pgddr5_ctrl_core.TRRDL=2 -Pgddr5_ctrl_core.TFAW=8 -Pgddr5_ctrl_core.T32AW=150 -Pgddr5_ctrl_core.TCCDS=1 -Pgddr5_ctrl_core.TCCDL=2 -Pgddr5_ctrl_core.TW2RS=2 -Pgddr5_ctrl_core.TW2RL=3 -Pgddr5_ctrl_core.TRTW=3 -Pgddr5_ctrl_core.TPPD=1

TOP_SMALL := -Pgddr5_ctrl_top.TRCDRD=4 -Pgddr5_ctrl_top.TRCDWR=3 -Pgddr5_ctrl_top.TRAS=8 -Pgddr5_ctrl_top.TRC=14 -Pgddr5_ctrl_top.TRP=4 -Pgddr5_ctrl_top.TRTP=2 -Pgddr5_ctrl_top.TW2PRE=6 -Pgddr5_ctrl_top.TRFCPB=10 -Pgddr5_ctrl_top.TRRDS=2 -Pgddr5_ctrl_top.TRRDL=3 -Pgddr5_ctrl_top.TFAW=10 -Pgddr5_ctrl_top.T32AW=100 -Pgddr5_ctrl_top.TCCDS=2 -Pgddr5_ctrl_top.TCCDL=4 -Pgddr5_ctrl_top.TW2RS=6 -Pgddr5_ctrl_top.TW2RL=8 -Pgddr5_ctrl_top.TRTW=5 -Pgddr5_ctrl_top.TPPD=2

# Data path: timing parameters consistent with WL and CL (tWTR 1, tCCD >= 2): TRTW = CL + 4 - WL,
# TW2R = WL + 2 + tWTR (+ 2 for the same group).
DATA_A := -Pgddr5_ctrl_data.TRTW=16 -Pgddr5_ctrl_data.TW2RS=8 -Pgddr5_ctrl_data.TW2RL=10
DATA_B := -Pgddr5_ctrl_data.TRCDRD=4 -Pgddr5_ctrl_data.TRCDWR=3 -Pgddr5_ctrl_data.TRAS=8 -Pgddr5_ctrl_data.TRC=14 -Pgddr5_ctrl_data.TRP=4 -Pgddr5_ctrl_data.TRTP=2 -Pgddr5_ctrl_data.TW2PRE=6 -Pgddr5_ctrl_data.TRFCPB=10 -Pgddr5_ctrl_data.TRRDS=2 -Pgddr5_ctrl_data.TRRDL=3 -Pgddr5_ctrl_data.TFAW=10 -Pgddr5_ctrl_data.T32AW=100 -Pgddr5_ctrl_data.TCCDS=2 -Pgddr5_ctrl_data.TCCDL=4 -Pgddr5_ctrl_data.TPPD=2 -Pgddr5_ctrl_data.TW2RS=6 -Pgddr5_ctrl_data.TW2RL=8 -Pgddr5_ctrl_data.TRTW=7 -Pgddr5_ctrl_data.DATA_WL=3 -Pgddr5_ctrl_data.DATA_CL=6 -Pgddr5_ctrl_data.REFRESH_EN=1 -Pgddr5_ctrl_data.TREFI=60 -Pgddr5_ctrl_data.TRFC=14
DATA_C := $(DATA_A) -Pgddr5_ctrl_data.FIFO_DEPTH=1 -Pgddr5_ctrl_data.MAP_XOR=1 -Pgddr5_ctrl_data.AUTO_PRECHARGE=1 -Pgddr5_ctrl_data.REFRESH_EN=1 -Pgddr5_ctrl_data.TREFI=400 -Pgddr5_ctrl_data.TRFC=40

# DBI and CRC (phase 2a): D = A with DBI both ways; E = A with DBI and CRC (CRCWL 8, CRCRL 3);
# F = B with DBI and CRC at the ends of the latency ranges (CRCWL 7, CRCRL 0); G = C with CRC only
# (no DBI), CRCWL 14, CRCRL 4.
DATA_D := $(DATA_A) -Pgddr5_ctrl_data.DATA_WDBI=1 -Pgddr5_ctrl_data.DATA_RDBI=1
DATA_E := $(DATA_D) -Pgddr5_ctrl_data.DATA_CRC_W=1 -Pgddr5_ctrl_data.DATA_CRC_R=1 -Pgddr5_ctrl_data.DATA_CRCWL=8 -Pgddr5_ctrl_data.DATA_CRCRL=3
DATA_F := $(DATA_B) -Pgddr5_ctrl_data.DATA_WDBI=1 -Pgddr5_ctrl_data.DATA_RDBI=1 -Pgddr5_ctrl_data.DATA_CRC_W=1 -Pgddr5_ctrl_data.DATA_CRC_R=1 -Pgddr5_ctrl_data.DATA_CRCWL=7 -Pgddr5_ctrl_data.DATA_CRCRL=0
DATA_G := $(DATA_C) -Pgddr5_ctrl_data.DATA_CRC_W=1 -Pgddr5_ctrl_data.DATA_CRC_R=1 -Pgddr5_ctrl_data.DATA_CRCWL=14 -Pgddr5_ctrl_data.DATA_CRCRL=4

# pyuvm on the data path: A = defaults with WL 5 / CL 17; D = small timings, WL 3 / CL 6, FIFO depth 4,
# XOR map and auto-precharge; R = A with refresh (lifecycle checker instead of the request plan).
UVMDATA_D := -Pgddr5_ctrl_data.TRCDRD=4 -Pgddr5_ctrl_data.TRCDWR=3 -Pgddr5_ctrl_data.TRAS=8 -Pgddr5_ctrl_data.TRC=14 -Pgddr5_ctrl_data.TRP=4 -Pgddr5_ctrl_data.TRTP=2 -Pgddr5_ctrl_data.TW2PRE=6 -Pgddr5_ctrl_data.TRFCPB=10 -Pgddr5_ctrl_data.TRRDS=2 -Pgddr5_ctrl_data.TRRDL=3 -Pgddr5_ctrl_data.TFAW=10 -Pgddr5_ctrl_data.T32AW=100 -Pgddr5_ctrl_data.TCCDS=2 -Pgddr5_ctrl_data.TCCDL=4 -Pgddr5_ctrl_data.TPPD=2 -Pgddr5_ctrl_data.TW2RS=6 -Pgddr5_ctrl_data.TW2RL=8 -Pgddr5_ctrl_data.TRTW=7 -Pgddr5_ctrl_data.DATA_WL=3 -Pgddr5_ctrl_data.DATA_CL=6 -Pgddr5_ctrl_data.FIFO_DEPTH=4 -Pgddr5_ctrl_data.MAP_XOR=1 -Pgddr5_ctrl_data.AUTO_PRECHARGE=1
UVMDATA_R := $(DATA_A) -Pgddr5_ctrl_data.REFRESH_EN=1 -Pgddr5_ctrl_data.TREFI=400 -Pgddr5_ctrl_data.TRFC=40
# with DBI and CRC: E = A (CRCWL 8, CRCRL 3), DC = D at the ends of the latency ranges (7, 0),
# RC = R with the other ends (14, 4).
UVMDATA_E := $(DATA_E)
DBICRC := -Pgddr5_ctrl_data.DATA_WDBI=1 -Pgddr5_ctrl_data.DATA_RDBI=1 -Pgddr5_ctrl_data.DATA_CRC_W=1 -Pgddr5_ctrl_data.DATA_CRC_R=1
UVMDATA_DC := $(UVMDATA_D) $(DBICRC) -Pgddr5_ctrl_data.DATA_CRCWL=7 -Pgddr5_ctrl_data.DATA_CRCRL=0
UVMDATA_NC := $(filter-out -Pgddr5_ctrl_data.TW2RS=6 -Pgddr5_ctrl_data.TW2RL=8,$(UVMDATA_D)) -Pgddr5_ctrl_data.DATA_CRC_W=1 -Pgddr5_ctrl_data.DATA_CRC_R=1 -Pgddr5_ctrl_data.DATA_CRCWL=10 -Pgddr5_ctrl_data.DATA_CRCRL=2 -Pgddr5_ctrl_data.TW2RS=8 -Pgddr5_ctrl_data.TW2RL=10
UVMDATA_RC := $(UVMDATA_R) $(DBICRC) -Pgddr5_ctrl_data.DATA_CRCWL=14 -Pgddr5_ctrl_data.DATA_CRCRL=4



.PHONY: all lint sim cocotb clean check-timeouts formal formal-mutate pyuvm pyuvm-life pyuvm-data pyuvm-mutate trace trace-check synth synth-map gatesim report

all: check-timeouts lint sim cocotb

# Every cocotb test must carry a simulation-time timeout.
check-timeouts:
	python3 scripts/check_cocotb_timeouts.py

# Formal proofs (SymbiYosys). Not part of `make all`: it needs sby, yosys,
# yosys-smtbmc, yosys-abc and z3 on the PATH. See formal/README.md.
FORMAL_REFRESH_TASKS  := bmc_a prove_a bmc_b prove_b coop cover_a
FORMAL_BANK_FSM_TASKS := bmc_a prove_a bmc_b prove_b bmc_c prove_c bmc_d prove_d cover_a
FORMAL_ACT_WINDOW_TASKS := bmc_a prove_a bmc_b prove_b bmc_c prove_c bmc_d prove_d cover_a
FORMAL_REQ_FIFO_TASKS := prove_a prove_b prove_c prove_d prove_e cover_a
FORMAL_CMD_ENC_TASKS := prove_a prove_b prove_c prove_d cover_a
FORMAL_WCK_CH_TASKS := prove_a prove_b prove_c prove_d prove_e cover_a
FORMAL_ADDR_MAP_TASKS := prove_a prove_b prove_c prove_d prove_e prove_f
FORMAL_REFRESH_PB_TASKS := prove_a prove_b prove_c prove_d prove_e cover_a reach_1 reach_2 reach_3
FORMAL_WCK_TRAIN_TASKS := bmc_a bmc_b bmc_c bmc_d bmc_e bmc_f $(addprefix reach_,1 2 3 4 5 6 7)
FORMAL_ADDR_TRAIN_TASKS := bmc_a bmc_b bmc_c bmc_d $(addprefix reach_,1 2 3 4)
FORMAL_POWER_TASKS := prove_a prove_b prove_c prove_d prove_e prove_f $(addprefix reach_,1 2 3 4 5 6 7)
FORMAL_INIT_TASKS := prove_a prove_b prove_c prove_d prove_e $(addprefix reach_,1 2 3 4 5)
FORMAL_SCHED_TASKS := prove_a prove_b prove_c prove_d prove_e $(addprefix reach_,1 2 3 4 5 6 7 8)
FORMAL_CTRL_TOP_TASKS := bmc_a bmc_b bmc_c bmc_d bmc_e bmc_f bmc_g bmc_h bmc_i bmc_j bmc_k bmc_l bmc_m $(addprefix reach_,1 2 3 4 5 6 7 8 9 10 11)
FORMAL_CTRL_CORE_TASKS := bmc_a bmc_b bmc_c bmc_d bmc_e bmc_p bmc_q bmc_r bmc_s bmc_t bmc_u bmc_v bmc_w bmc_x bmc_y bmc_z bmc_k bmc_l bmc_m bmc_n $(addprefix reach_,1 2 3 4 5 6 7 8 9 10 11)
FORMAL_TIMING_TASKS := bmc_a prove_a bmc_b prove_b bmc_c prove_c bmc_d prove_d bmc_e prove_e bmc_f $(addprefix reach_,1 2 3 4 5 6 7 8 9 10 11)
formal:
	cd formal/refresh_ab && for t in $(FORMAL_REFRESH_TASKS); do sby -f refresh_ab.sby $$t || exit 1; done
	cd formal/bank_fsm && for t in $(FORMAL_BANK_FSM_TASKS); do sby -f bank_fsm.sby $$t || exit 1; done
	cd formal/act_window && for t in $(FORMAL_ACT_WINDOW_TASKS); do sby -f act_window.sby $$t || exit 1; done
	cd formal/timing && for t in $(FORMAL_TIMING_TASKS); do sby -f timing.sby $$t || exit 1; done
	cd formal/req_fifo && for t in $(FORMAL_REQ_FIFO_TASKS); do sby -f req_fifo.sby $$t || exit 1; done
	cd formal/cmd_enc && for t in $(FORMAL_CMD_ENC_TASKS); do sby -f cmd_enc.sby $$t || exit 1; done
	cd formal/wck_ch && for t in $(FORMAL_WCK_CH_TASKS); do sby -f wck_ch.sby $$t || exit 1; done
	cd formal/addr_map && for t in $(FORMAL_ADDR_MAP_TASKS); do sby -f addr_map.sby $$t || exit 1; done
	cd formal/refresh_pb && for t in $(FORMAL_REFRESH_PB_TASKS); do sby -f refresh_pb.sby $$t || exit 1; done
	cd formal/wck_train && for t in $(FORMAL_WCK_TRAIN_TASKS); do sby -f wck_train.sby $$t || exit 1; done
	cd formal/addr_train && for t in $(FORMAL_ADDR_TRAIN_TASKS); do sby -f addr_train.sby $$t || exit 1; done
	cd formal/power && for t in $(FORMAL_POWER_TASKS); do sby -f power.sby $$t || exit 1; done
	cd formal/init && for t in $(FORMAL_INIT_TASKS); do sby -f init.sby $$t || exit 1; done
	cd formal/sched && for t in $(FORMAL_SCHED_TASKS); do sby -f sched.sby $$t || exit 1; done
	cd formal/ctrl_core && for t in $(FORMAL_CTRL_CORE_TASKS); do sby -f ctrl_core.sby $$t || exit 1; done
	cd formal/ctrl_top && for t in $(FORMAL_CTRL_TOP_TASKS); do sby -f ctrl_top.sby $$t || exit 1; done

formal-mutate:
	python3 formal/mutate.py formal/refresh_ab rtl/gddr5_refresh_ab.v formal/refresh_ab/refresh_ab.sby formal/refresh_ab/gddr5_refresh_ab_formal.v prove_a,prove_b,coop formal/refresh_ab/mutants.txt
	python3 formal/mutate.py formal/bank_fsm rtl/gddr5_bank_fsm.v formal/bank_fsm/bank_fsm.sby formal/bank_fsm/gddr5_bank_fsm_formal.v prove_a,prove_b,prove_c,prove_d formal/bank_fsm/mutants.txt
	python3 formal/mutate.py formal/act_window rtl/gddr5_act_window.v formal/act_window/act_window.sby formal/act_window/gddr5_act_window_formal.v prove_a,prove_b,prove_c,prove_d formal/act_window/mutants.txt
	python3 formal/mutate.py formal/timing rtl/gddr5_timing.v formal/timing/timing.sby formal/timing/gddr5_timing_formal.v prove_a,prove_b,prove_c,prove_d,prove_e,bmc_f formal/timing/mutants.txt
	python3 formal/mutate.py formal/req_fifo rtl/gddr5_req_fifo.v formal/req_fifo/req_fifo.sby formal/req_fifo/gddr5_req_fifo_formal.v prove_a,prove_b,prove_c,prove_d,prove_e formal/req_fifo/mutants.txt
	python3 formal/mutate.py formal/cmd_enc rtl/gddr5_cmd_enc.v formal/cmd_enc/cmd_enc.sby formal/cmd_enc/gddr5_cmd_enc_formal.v prove_a,prove_b,prove_c,prove_d formal/cmd_enc/mutants.txt
	python3 formal/mutate.py formal/wck_ch rtl/gddr5_wck_ch.v formal/wck_ch/wck_ch.sby formal/wck_ch/gddr5_wck_ch_formal.v prove_a,prove_b,prove_c,prove_d,prove_e formal/wck_ch/mutants.txt
	python3 formal/mutate.py formal/addr_map rtl/gddr5_addr_map.v formal/addr_map/addr_map.sby formal/addr_map/gddr5_addr_map_formal.v prove_a,prove_b,prove_c,prove_d,prove_e,prove_f formal/addr_map/mutants.txt
	python3 formal/mutate.py formal/refresh_pb rtl/gddr5_refresh.v formal/refresh_pb/refresh_pb.sby formal/refresh_pb/gddr5_refresh_formal.v prove_a,prove_b,prove_c,prove_d,prove_e formal/refresh_pb/mutants.txt
	python3 formal/mutate.py formal/wck_train rtl/gddr5_wck_train.v formal/wck_train/wck_train.sby formal/wck_train/gddr5_wck_train_formal.v bmc_c,bmc_e,bmc_a,bmc_f,bmc_b,bmc_d formal/wck_train/mutants.txt
	python3 formal/mutate.py formal/addr_train rtl/gddr5_addr_train.v formal/addr_train/addr_train.sby formal/addr_train/gddr5_addr_train_formal.v bmc_c,bmc_a,bmc_b,bmc_d formal/addr_train/mutants.txt
	python3 formal/mutate.py formal/power rtl/gddr5_power.v formal/power/power.sby formal/power/gddr5_power_formal.v prove_a,prove_b,prove_c,prove_d,prove_e,prove_f formal/power/mutants.txt
	python3 formal/mutate.py formal/init rtl/gddr5_init.v formal/init/init.sby formal/init/gddr5_init_formal.v prove_a,prove_c,prove_d,prove_b,prove_e formal/init/mutants.txt
	python3 formal/mutate.py formal/sched rtl/gddr5_sched.v formal/sched/sched.sby formal/sched/gddr5_sched_formal.v prove_a,prove_b,prove_c,prove_d,prove_e formal/sched/mutants.txt
	python3 formal/mutate.py formal/ctrl_core rtl/gddr5_ctrl_core.v formal/ctrl_core/ctrl_core.sby formal/ctrl_core/gddr5_ctrl_core_formal.v bmc_b,bmc_r,bmc_x,bmc_z,bmc_u,bmc_v,bmc_w,bmc_y,bmc_q,bmc_t,bmc_s,bmc_c,bmc_a,bmc_d,bmc_p formal/ctrl_core/mutants.txt
	python3 formal/mutate.py formal/ctrl_top rtl/gddr5_ctrl_top.v formal/ctrl_top/ctrl_top.sby formal/ctrl_top/gddr5_ctrl_top_formal.v bmc_a,bmc_c,bmc_d,bmc_f,bmc_e,bmc_h,bmc_g,bmc_i,bmc_b formal/ctrl_top/mutants.txt

lint:
	@for f in $(RTL_FILES); do \
	  echo "lint $$f"; \
	  $(VERILATOR) --lint-only -Wall --language 1364-2005 -Irtl -y rtl $$f || exit 1; \
	done

TBS := tb_gddr5_cmd_enc tb_gddr5_bank_fsm tb_gddr5_act_window tb_gddr5_timing tb_gddr5_sched tb_gddr5_req_fifo tb_gddr5_addr_map tb_gddr5_refresh tb_gddr5_h5gq2h24afr tb_gddr5_refresh_ab tb_gddr5_init

sim: $(addprefix $(BUILD)/,$(addsuffix .log,$(TBS)))

$(BUILD)/%.log: $(BUILD)/%.vvp
	$(VVP) $< | tee $@
	@grep -q '^PASS$$' $@

# Each testbench depends on every RTL file and header; Icarus compiles them all.
$(BUILD)/%.vvp: tb/%.v $(RTL_FILES) rtl/gddr5_cmds.vh
	@mkdir -p $(BUILD)
	$(IVERILOG) -g2005 -Wall -Irtl -o $@ $(RTL_FILES) $<

# bank FSM tests run with the default timings and with two small sets
# (the second sets every spacing to 1 cycle, the smallest legal value).
BANK_SMALL := -Pgddr5_bank_fsm.TRCDRD=4 -Pgddr5_bank_fsm.TRCDWR=3 \
  -Pgddr5_bank_fsm.TRAS=8 -Pgddr5_bank_fsm.TRC=14 -Pgddr5_bank_fsm.TRP=4 \
  -Pgddr5_bank_fsm.TRTP=2 -Pgddr5_bank_fsm.TW2PRE=6 -Pgddr5_bank_fsm.TRFCPB=10
BANK_EDGE := -Pgddr5_bank_fsm.TRCDRD=1 -Pgddr5_bank_fsm.TRCDWR=1 \
  -Pgddr5_bank_fsm.TRAS=1 -Pgddr5_bank_fsm.TRC=1 -Pgddr5_bank_fsm.TRP=1 \
  -Pgddr5_bank_fsm.TRTP=1 -Pgddr5_bank_fsm.TW2PRE=1 -Pgddr5_bank_fsm.TRFCPB=1

# gddr5_timing variants: default values, small values where t32AW > 8*tFAW
# (so t32AW can bind), bank groups off, 8-bank grouping, and an unusual set in
# which the write-to-read and read-to-write spacings are shorter than tCCDL.
T := -Pgddr5_timing.
TIM_SMALL := $(T)TRRDS=2 $(T)TRRDL=3 $(T)TFAW=10 $(T)T32AW=100 $(T)TCCDS=2 \
  $(T)TCCDL=4 $(T)TW2RS=6 $(T)TW2RL=8 $(T)TRTW=5 $(T)TPPD=2
TIM_NOBG  := $(TIM_SMALL) $(T)BG_ENABLE=0
TIM_LSB1  := $(TIM_SMALL) $(T)GROUP_LSB=1
TIM_ODD   := $(TIM_SMALL) $(T)TCCDL=9 $(T)TW2RS=2 $(T)TW2RL=3 $(T)TRTW=2

# pyuvm environment on the top (see tests_pyuvm/README.md). Not part of `make all`.
pyuvm:
	python3 -m pytest -q tests_pyuvm/test_address_map.py
	for t in smoke random linear bank_sweep conflict burst sparse closure; do $(MAKE) -C tests_pyuvm TEST=$$t || exit 1; done
	$(MAKE) -C tests_pyuvm TEST=closure TAG=_m0 PARAMS="-Pgddr5_ctrl_top.MAP_MODE=0"
	$(MAKE) -C tests_pyuvm TEST=closure TAG=_xap PARAMS="-Pgddr5_ctrl_top.MAP_XOR=1 -Pgddr5_ctrl_top.AUTO_PRECHARGE=1"
	$(MAKE) -C tests_pyuvm TEST=closure TAG=_d1 PARAMS="$(TOP_SMALL) -Pgddr5_ctrl_top.FIFO_DEPTH=1 -Pgddr5_ctrl_top.MAP_XOR=1"
	$(MAKE) -C tests_pyuvm TEST=closure TAG=_d3 PARAMS="$(TOP_SMALL) -Pgddr5_ctrl_top.FIFO_DEPTH=3 -Pgddr5_ctrl_top.MAP_MODE=0"
	$(MAKE) -C tests_pyuvm TEST=mask TAG=_w1 PARAMS="-Pgddr5_ctrl_top.WMASK_EN=1"
	$(MAKE) -C tests_pyuvm TEST=closure TAG=_w1 PARAMS="-Pgddr5_ctrl_top.WMASK_EN=1"
	$(MAKE) -C tests_pyuvm TEST=closure TAG=_w3 PARAMS="-Pgddr5_ctrl_top.WMASK_EN=1 -Pgddr5_ctrl_top.AUTO_PRECHARGE=1"
	$(MAKE) -C tests_pyuvm TEST=closure TAG=_w2 PARAMS="$(TOP_SMALL) -Pgddr5_ctrl_top.WMASK_EN=1 -Pgddr5_ctrl_top.MASK_FORCE_WSM=1 -Pgddr5_ctrl_top.AUTO_PRECHARGE=1 -Pgddr5_ctrl_top.FIFO_DEPTH=3"

# pyuvm lifecycle tests: init, power-down/self-refresh and training on the cocotb configs
# (tests_pyuvm/life_configs.txt). Not part of `make pyuvm`; about 2 minutes.
pyuvm-life:
	for c in init_a init_b power_a power_b train_a train_b; do tests_pyuvm/run_life.sh $$c life_closure || exit 1; done
	for t in init init_quiet; do tests_pyuvm/run_life.sh init_a $$t || exit 1; done
	for t in power power_pd power_sr power_idle; do tests_pyuvm/run_life.sh power_a $$t || exit 1; done
	for t in train train_busy train_fail train_idle train_power train_power_req train_retrain; do tests_pyuvm/run_life.sh train_a $$t || exit 1; done

# pyuvm data-path tests on gddr5_ctrl_data: A = DATA_A, D = small timings, R = A with refresh.
pyuvm-data:
	for t in data_raw data_pattern data_run data_mix data_closure; do \
	  $(MAKE) -C tests_pyuvm DUT=data TEST=$$t TAG=_A PARAMS="$(DATA_A)" || exit 1; \
	  $(MAKE) -C tests_pyuvm DUT=data TEST=$$t TAG=_D PARAMS="$(UVMDATA_D)" || exit 1; \
	  $(MAKE) -C tests_pyuvm DUT=data TEST=$$t TAG=_R PARAMS="$(UVMDATA_R)" || exit 1; \
	  $(MAKE) -C tests_pyuvm DUT=data TEST=$$t TAG=_E PARAMS="$(UVMDATA_E)" || exit 1; \
	  $(MAKE) -C tests_pyuvm DUT=data TEST=$$t TAG=_DC PARAMS="$(UVMDATA_DC)" || exit 1; \
	  $(MAKE) -C tests_pyuvm DUT=data TEST=$$t TAG=_NC PARAMS="$(UVMDATA_NC)" || exit 1; \
	  $(MAKE) -C tests_pyuvm DUT=data TEST=$$t TAG=_RC PARAMS="$(UVMDATA_RC)" || exit 1; done
	# write masks on the data path: MA = A, MR = R (lifecycle checker), MC = DC (auto-precharge, DBI,
	# CRC), MQ = A with refresh every 70 cycles (a refresh then often meets a mask cycle)
	for t in mask data_closure; do \
	  $(MAKE) -C tests_pyuvm DUT=data TEST=$$t TAG=_MA PARAMS="$(DATA_A) -Pgddr5_ctrl_data.WMASK_EN=1" || exit 1; \
	  $(MAKE) -C tests_pyuvm DUT=data TEST=$$t TAG=_MR PARAMS="$(UVMDATA_R) -Pgddr5_ctrl_data.WMASK_EN=1" || exit 1; \
	  $(MAKE) -C tests_pyuvm DUT=data TEST=$$t TAG=_MC PARAMS="$(UVMDATA_DC) -Pgddr5_ctrl_data.WMASK_EN=1" || exit 1; \
	  $(MAKE) -C tests_pyuvm DUT=data TEST=$$t TAG=_MQ PARAMS="$(DATA_A) -Pgddr5_ctrl_data.REFRESH_EN=1 -Pgddr5_ctrl_data.TREFI=70 -Pgddr5_ctrl_data.TRFC=14 -Pgddr5_ctrl_data.WMASK_EN=1" || exit 1; done

# Mutation check of the pyuvm environment (about 40 minutes with the lifecycle runs).
pyuvm-mutate:
	python3 tests_pyuvm/mutate.py

# Requirement-to-verification traceability (traceability/requirements.csv -> docs/traceability.md).
trace:
	python3 scripts/trace.py
trace-check:
	python3 scripts/trace.py --check

# Synthesis checks (Yosys, OpenSTA); see synth/README.md. Not part of `make all`.
SYNTH_CFGS := $(shell grep -v '^\#' synth/configs.txt | cut -d'|' -f1 | tr -d ' ')
synth:
	for c in $(SYNTH_CFGS); do synth/synth.sh $$c || exit 1; done
synth-map:
	for c in $(filter-out data_%,$(SYNTH_CFGS)); do synth/map.sh $$c || exit 1; done
gatesim:
	for c in $(filter-out data_%,$(SYNTH_CFGS)); do synth/gatesim.sh $$c || exit 1; done

# Tables of the cocotb and synthesis results already on disk (reads only; see scripts/report.pl).
report:
	perl scripts/report.pl

cocotb:
	$(MAKE) -C tests_cocotb DUT=cmd_enc
	$(MAKE) -C tests_cocotb DUT=bank_fsm
	$(MAKE) -C tests_cocotb DUT=bank_fsm TAG=_small PARAMS="$(BANK_SMALL)"
	$(MAKE) -C tests_cocotb DUT=bank_fsm TAG=_edge PARAMS="$(BANK_EDGE)"
	$(MAKE) -C tests_cocotb DUT=timing
	$(MAKE) -C tests_cocotb DUT=timing TAG=_small PARAMS="$(TIM_SMALL)"
	$(MAKE) -C tests_cocotb DUT=timing TAG=_nobg PARAMS="$(TIM_NOBG)"
	$(MAKE) -C tests_cocotb DUT=timing TAG=_lsb1 PARAMS="$(TIM_LSB1)"
	$(MAKE) -C tests_cocotb DUT=timing TAG=_odd PARAMS="$(TIM_ODD)"
	$(MAKE) -C tests_cocotb DUT=sched
	$(MAKE) -C tests_cocotb DUT=sched TAG=_ap PARAMS="-Pgddr5_sched.AUTO_PRECHARGE=1"
	$(MAKE) -C tests_cocotb DUT=refresh TAG=_a PARAMS="-Pgddr5_refresh.TREFIPB=20 -Pgddr5_refresh.MAX_DEBT=4 -Pgddr5_refresh.URGENT_DEBT=3 -Pgddr5_refresh.TRFCPB=5 -Pgddr5_refresh.TRREFD=2"
	$(MAKE) -C tests_cocotb DUT=refresh TAG=_b PARAMS="-Pgddr5_refresh.TREFIPB=7 -Pgddr5_refresh.MAX_DEBT=8 -Pgddr5_refresh.URGENT_DEBT=6 -Pgddr5_refresh.TRFCPB=3 -Pgddr5_refresh.TRREFD=1"
	$(MAKE) -C tests_cocotb DUT=refresh TAG=_c PARAMS="-Pgddr5_refresh.TREFIPB=1 -Pgddr5_refresh.MAX_DEBT=2 -Pgddr5_refresh.URGENT_DEBT=1 -Pgddr5_refresh.TRFCPB=1 -Pgddr5_refresh.TRREFD=0"
	$(MAKE) -C tests_cocotb DUT=refresh TAG=_e PARAMS="-Pgddr5_refresh.TREFIPB=11 -Pgddr5_refresh.MAX_DEBT=31 -Pgddr5_refresh.URGENT_DEBT=20 -Pgddr5_refresh.TRFCPB=9 -Pgddr5_refresh.TRREFD=4"
	$(MAKE) -C tests_cocotb DUT=addr_map TAG=_m0 PARAMS="-Pgddr5_addr_map.MODE=0 -Pgddr5_addr_map.XOR_BANK=0"
	$(MAKE) -C tests_cocotb DUT=addr_map TAG=_m1 PARAMS="-Pgddr5_addr_map.MODE=1 -Pgddr5_addr_map.XOR_BANK=0"
	$(MAKE) -C tests_cocotb DUT=addr_map TAG=_m0x PARAMS="-Pgddr5_addr_map.MODE=0 -Pgddr5_addr_map.XOR_BANK=1"
	$(MAKE) -C tests_cocotb DUT=addr_map TAG=_m1x PARAMS="-Pgddr5_addr_map.MODE=1 -Pgddr5_addr_map.XOR_BANK=1"
	$(MAKE) -C tests_cocotb DUT=addr_map TAG=_w PARAMS="-Pgddr5_addr_map.MODE=1 -Pgddr5_addr_map.XOR_BANK=1 -Pgddr5_addr_map.ROW_W=10 -Pgddr5_addr_map.COL_W=5"
	$(MAKE) -C tests_cocotb DUT=req_fifo
	$(MAKE) -C tests_cocotb DUT=req_fifo TAG=_d1 PARAMS="-Pgddr5_req_fifo.DEPTH=1"
	$(MAKE) -C tests_cocotb DUT=req_fifo TAG=_d16 PARAMS="-Pgddr5_req_fifo.DEPTH=16 -Pgddr5_req_fifo.WIDTH=26"
	$(MAKE) -C tests_cocotb DUT=req_fifo TAG=_d5 PARAMS="-Pgddr5_req_fifo.DEPTH=5 -Pgddr5_req_fifo.WIDTH=7"
	$(MAKE) -C tests_cocotb DUT=refresh_ab TAG=_a PARAMS="-Pgddr5_refresh_ab.TREFI=60 -Pgddr5_refresh_ab.TRFC=11 -Pgddr5_refresh_ab.TRP=6"
	$(MAKE) -C tests_cocotb DUT=refresh_ab TAG=_b PARAMS="-Pgddr5_refresh_ab.TREFI=25 -Pgddr5_refresh_ab.TRFC=20 -Pgddr5_refresh_ab.TRP=3 -Pgddr5_refresh_ab.MAX_DEBT=4 -Pgddr5_refresh_ab.URGENT_DEBT=2"
	$(MAKE) -C tests_cocotb DUT=refresh_ab TAG=_c PARAMS="-Pgddr5_refresh_ab.TREFI=200 -Pgddr5_refresh_ab.TRFC=1 -Pgddr5_refresh_ab.TRP=1 -Pgddr5_refresh_ab.MAX_DEBT=8 -Pgddr5_refresh_ab.URGENT_DEBT=7"
	$(MAKE) -C tests_cocotb DUT=refresh_ab TAG=_d PARAMS="-Pgddr5_refresh_ab.TREFI=7 -Pgddr5_refresh_ab.TRFC=0 -Pgddr5_refresh_ab.TRP=0 -Pgddr5_refresh_ab.MAX_DEBT=2 -Pgddr5_refresh_ab.URGENT_DEBT=1"
	$(MAKE) -C tests_cocotb DUT=data TAG=_a PARAMS="$(DATA_A)"
	$(MAKE) -C tests_cocotb DUT=data TAG=_b PARAMS="$(DATA_B)"
	$(MAKE) -C tests_cocotb DUT=data TAG=_c PARAMS="$(DATA_C)"
	$(MAKE) -C tests_cocotb DUT=data TAG=_d PARAMS="$(DATA_D)"
	$(MAKE) -C tests_cocotb DUT=data TAG=_e PARAMS="$(DATA_E)"
	$(MAKE) -C tests_cocotb DUT=data TAG=_f PARAMS="$(DATA_F)"
	$(MAKE) -C tests_cocotb DUT=data TAG=_g PARAMS="$(DATA_G)"
	$(MAKE) -C tests_cocotb DUT=data TAG=_m1 PARAMS="$(DATA_A) -Pgddr5_ctrl_data.WMASK_EN=1"
	$(MAKE) -C tests_cocotb DUT=data TAG=_m2 PARAMS="$(DATA_F) -Pgddr5_ctrl_data.WMASK_EN=1 -Pgddr5_ctrl_data.MASK_FORCE_WSM=1"
	$(MAKE) -C tests_cocotb DUT=data TAG=_m3 PARAMS="$(DATA_C) -Pgddr5_ctrl_data.WMASK_EN=1"
	$(MAKE) -C tests_cocotb DUT=datapath TAG=_a PARAMS="-Pgddr5_datapath.WL=3 -Pgddr5_datapath.CL=6 -Pgddr5_datapath.CRC_W=1 -Pgddr5_datapath.CRC_R=1 -Pgddr5_datapath.CRCWL=14 -Pgddr5_datapath.CRCRL=0"
	$(MAKE) -C tests_cocotb DUT=datapath TAG=_b PARAMS="-Pgddr5_datapath.CRC_W=1 -Pgddr5_datapath.CRC_R=1 -Pgddr5_datapath.CRCWL=14 -Pgddr5_datapath.CRCRL=4"
	$(MAKE) -C tests_cocotb DUT=ctrl_top
	$(MAKE) -C tests_cocotb DUT=ctrl_top TAG=_m0 PARAMS="-Pgddr5_ctrl_top.MAP_MODE=0"
	$(MAKE) -C tests_cocotb DUT=ctrl_top TAG=_xap PARAMS="-Pgddr5_ctrl_top.MAP_XOR=1 -Pgddr5_ctrl_top.AUTO_PRECHARGE=1"
	$(MAKE) -C tests_cocotb DUT=ctrl_top TAG=_d1 PARAMS="$(TOP_SMALL) -Pgddr5_ctrl_top.FIFO_DEPTH=1 -Pgddr5_ctrl_top.MAP_XOR=1"
	$(MAKE) -C tests_cocotb DUT=ctrl_top TAG=_d3 PARAMS="$(TOP_SMALL) -Pgddr5_ctrl_top.FIFO_DEPTH=3 -Pgddr5_ctrl_top.MAP_MODE=0"
	$(MAKE) -C tests_cocotb DUT=ctrl_top TAG=_wm1 PARAMS="-Pgddr5_ctrl_top.WMASK_EN=1"
	$(MAKE) -C tests_cocotb DUT=ctrl_top TAG=_wm2 PARAMS="$(TOP_SMALL) -Pgddr5_ctrl_top.WMASK_EN=1 -Pgddr5_ctrl_top.MASK_FORCE_WSM=1 -Pgddr5_ctrl_top.AUTO_PRECHARGE=1 -Pgddr5_ctrl_top.FIFO_DEPTH=3"
	$(MAKE) -C tests_cocotb DUT=hynix TAG=_a PARAMS="-Pgddr5_h5gq2h24afr.REFRESH_EN=0"
	$(MAKE) -C tests_cocotb DUT=hynix TAG=_wm PARAMS="-Pgddr5_h5gq2h24afr.REFRESH_EN=0 -Pgddr5_h5gq2h24afr.WMASK_EN=1"
	$(MAKE) -C tests_cocotb DUT=hynix TAG=_b PARAMS="-Pgddr5_h5gq2h24afr.REFRESH_EN=0 -Pgddr5_h5gq2h24afr.TCK_PS=800 -Pgddr5_h5gq2h24afr.BG_ENABLE=0 -Pgddr5_h5gq2h24afr.MAP_MODE=0"
	$(MAKE) -C tests_cocotb DUT=hynix TAG=_c PARAMS="-Pgddr5_h5gq2h24afr.REFRESH_EN=0 -Pgddr5_h5gq2h24afr.TCK_PS=1000 -Pgddr5_h5gq2h24afr.VDD_135=1 -Pgddr5_h5gq2h24afr.WL=4 -Pgddr5_h5gq2h24afr.CL=15 -Pgddr5_h5gq2h24afr.MAP_XOR=1"
	$(MAKE) -C tests_cocotb DUT=hynix TAG=_d PARAMS="-Pgddr5_h5gq2h24afr.REFRESH_EN=0 -Pgddr5_h5gq2h24afr.TCK_PS=800 -Pgddr5_h5gq2h24afr.VDD_135=1 -Pgddr5_h5gq2h24afr.X16=1 -Pgddr5_h5gq2h24afr.BANK_GROUPS=8 -Pgddr5_h5gq2h24afr.AUTO_PRECHARGE=1 -Pgddr5_h5gq2h24afr.FIFO_DEPTH=3"
	$(MAKE) -C tests_cocotb DUT=init TAG=_a PARAMS="-Pgddr5_init.T_RESET=10 -Pgddr5_init.T_ATS=3 -Pgddr5_init.T_ATH=2 -Pgddr5_init.T_PWR=20 -Pgddr5_init.CKE_AT_RESET=1 -Pgddr5_init.NOP_COUNT=2 -Pgddr5_init.TRP=4 -Pgddr5_init.TMRD=3 -Pgddr5_init.WCK_WAIT=5 -Pgddr5_init.TRFC=6 -Pgddr5_init.N_MRS=3 -Pgddr5_init.N_MRS_A=1 -Pgddr5_init.MRS_BANKS=64'h0000000000000321 -Pgddr5_init.MRS_OPS=192'h000000000000000000000000000000000000000789456123"
	$(MAKE) -C tests_cocotb DUT=init TAG=_b PARAMS="-Pgddr5_init.T_RESET=4 -Pgddr5_init.T_ATS=2 -Pgddr5_init.T_ATH=2 -Pgddr5_init.T_PWR=3 -Pgddr5_init.NOP_COUNT=2 -Pgddr5_init.TRP=4 -Pgddr5_init.WCK_WAIT=2 -Pgddr5_init.TRFC=3 -Pgddr5_init.N_MRS=0 -Pgddr5_init.N_MRS_A=0"
	$(MAKE) -C tests_cocotb DUT=init TAG=_c PARAMS="-Pgddr5_init.T_RESET=1 -Pgddr5_init.T_ATS=1 -Pgddr5_init.T_ATH=1 -Pgddr5_init.T_PWR=3 -Pgddr5_init.CKE_AT_RESET=1 -Pgddr5_init.NOP_COUNT=1 -Pgddr5_init.TRP=1 -Pgddr5_init.TMRD=1 -Pgddr5_init.WCK_WAIT=0 -Pgddr5_init.TRFC=1 -Pgddr5_init.N_MRS=2 -Pgddr5_init.N_MRS_A=2 -Pgddr5_init.MRS_BANKS=64'h54 -Pgddr5_init.MRS_OPS=192'hABC0F0"
	$(MAKE) -C tests_cocotb DUT=init TAG=_d PARAMS="-Pgddr5_init.T_RESET=7 -Pgddr5_init.T_ATS=4 -Pgddr5_init.T_ATH=3 -Pgddr5_init.T_PWR=40 -Pgddr5_init.NOP_COUNT=3 -Pgddr5_init.TRP=5 -Pgddr5_init.TMRD=2 -Pgddr5_init.WCK_WAIT=9 -Pgddr5_init.TRFC=7 -Pgddr5_init.N_MRS=16 -Pgddr5_init.N_MRS_A=6 -Pgddr5_init.MRS_BANKS=64'hFEDCBA9876543210 -Pgddr5_init.MRS_OPS=192'h111222333444555666777888999AAABBBCCCDDDEEEFFF000"
	$(MAKE) -C tests_cocotb DUT=init TAG=_e PARAMS="-Pgddr5_init.T_RESET=5 -Pgddr5_init.T_ATS=2 -Pgddr5_init.T_ATH=2 -Pgddr5_init.T_PWR=12 -Pgddr5_init.NOP_COUNT=2 -Pgddr5_init.TRP=3 -Pgddr5_init.TMRD=4 -Pgddr5_init.WCK_WAIT=6 -Pgddr5_init.TRFC=5 -Pgddr5_init.N_MRS=4 -Pgddr5_init.N_MRS_A=0 -Pgddr5_init.MRS_BANKS=64'h3210 -Pgddr5_init.MRS_OPS=192'hF00E00D00C00"
	$(MAKE) -C tests_cocotb DUT=init TAG=_f PARAMS="-Pgddr5_init.T_RESET=3 -Pgddr5_init.T_ATS=2 -Pgddr5_init.T_ATH=1 -Pgddr5_init.T_PWR=6 -Pgddr5_init.NOP_COUNT=0 -Pgddr5_init.TRP=0 -Pgddr5_init.TMRD=0 -Pgddr5_init.WCK_WAIT=0 -Pgddr5_init.TRFC=0 -Pgddr5_init.N_MRS=3 -Pgddr5_init.N_MRS_A=3 -Pgddr5_init.MRS_BANKS=64'h210 -Pgddr5_init.MRS_OPS=192'h003002001"
	$(MAKE) -C tests_cocotb DUT=core_ext TAG=_a PARAMS="$(CORE_SMALL)"
	$(MAKE) -C tests_cocotb DUT=core_ext TAG=_b PARAMS="$(CORE_SMALL) -Pgddr5_ctrl_core.REFRESH_EN=1 -Pgddr5_ctrl_core.TREFI=60 -Pgddr5_ctrl_core.TRFC=14"
	$(MAKE) -C tests_cocotb DUT=top_init TAG=_a PARAMS="-Pgddr5_ctrl_top.INIT_EN=1 -Pgddr5_ctrl_top.REFRESH_EN=1 -Pgddr5_ctrl_top.TREFI=20 -Pgddr5_ctrl_top.TRFC=6 -Pgddr5_ctrl_top.TRP=4 -Pgddr5_ctrl_top.INIT_T_RESET=60 -Pgddr5_ctrl_top.INIT_T_ATS=3 -Pgddr5_ctrl_top.INIT_T_ATH=2 -Pgddr5_ctrl_top.INIT_T_PWR=100 -Pgddr5_ctrl_top.INIT_CKE_AT_RESET=1 -Pgddr5_ctrl_top.INIT_TMRD=3 -Pgddr5_ctrl_top.INIT_WCK_WAIT=5 -Pgddr5_ctrl_top.INIT_N_MRS=3 -Pgddr5_ctrl_top.INIT_N_MRS_A=1 -Pgddr5_ctrl_top.INIT_MRS_BANKS=801 -Pgddr5_ctrl_top.INIT_MRS_OPS=32367796515"
	$(MAKE) -C tests_cocotb DUT=top_init TAG=_b PARAMS="-Pgddr5_ctrl_top.INIT_EN=1 -Pgddr5_ctrl_top.REFRESH_EN=1 -Pgddr5_ctrl_top.TREFI=30 -Pgddr5_ctrl_top.TRFC=4 -Pgddr5_ctrl_top.TRP=3 -Pgddr5_ctrl_top.INIT_T_RESET=40 -Pgddr5_ctrl_top.INIT_T_ATS=2 -Pgddr5_ctrl_top.INIT_T_ATH=2 -Pgddr5_ctrl_top.INIT_T_PWR=30 -Pgddr5_ctrl_top.INIT_NOP_COUNT=3 -Pgddr5_ctrl_top.INIT_TMRD=2 -Pgddr5_ctrl_top.INIT_WCK_WAIT=0 -Pgddr5_ctrl_top.INIT_N_MRS=0 -Pgddr5_ctrl_top.INIT_N_MRS_A=0"
	$(MAKE) -C tests_cocotb DUT=hynix_init TAG=_a PARAMS="-Pgddr5_h5gq2h24afr.TCK_PS=50000 -Pgddr5_h5gq2h24afr.INIT_EN=1 -Pgddr5_h5gq2h24afr.INIT_WCK_WAIT=5 -Pgddr5_h5gq2h24afr.INIT_CKE_AT_RESET=1"
	$(MAKE) -C tests_cocotb DUT=top_power TAG=_a PARAMS="$(TOP_SMALL) -Pgddr5_ctrl_top.REFRESH_EN=1 -Pgddr5_ctrl_top.TREFI=60 -Pgddr5_ctrl_top.TRFC=14 -Pgddr5_ctrl_top.POWER_EN=1 -Pgddr5_ctrl_top.PM_TCKE=4 -Pgddr5_ctrl_top.PM_TCKSRE=3 -Pgddr5_ctrl_top.PM_TCKSRX=3 -Pgddr5_ctrl_top.PM_TPD=5 -Pgddr5_ctrl_top.PM_TXPN=6 -Pgddr5_ctrl_top.PM_TXSNRW=14 -Pgddr5_ctrl_top.PM_TRDSRE=7 -Pgddr5_ctrl_top.PM_TWRSRE=11"
	$(MAKE) -C tests_cocotb DUT=top_power TAG=_b PARAMS="$(TOP_SMALL) -Pgddr5_ctrl_top.REFRESH_EN=1 -Pgddr5_ctrl_top.TREFI=60 -Pgddr5_ctrl_top.TRFC=14 -Pgddr5_ctrl_top.POWER_EN=1 -Pgddr5_ctrl_top.PM_TCKE=4 -Pgddr5_ctrl_top.PM_TCKSRE=3 -Pgddr5_ctrl_top.PM_TCKSRX=3 -Pgddr5_ctrl_top.PM_TPD=5 -Pgddr5_ctrl_top.PM_TXPN=6 -Pgddr5_ctrl_top.PM_TXSNRW=14 -Pgddr5_ctrl_top.PM_TRDSRE=40 -Pgddr5_ctrl_top.PM_TWRSRE=60"
	$(MAKE) -C tests_cocotb DUT=hynix_power TAG=_a PARAMS="-Pgddr5_h5gq2h24afr.POWER_EN=1"
	$(MAKE) -C tests_cocotb DUT=hynix_power TAG=_b PARAMS="-Pgddr5_h5gq2h24afr.POWER_EN=1 -Pgddr5_h5gq2h24afr.TCK_PS=800 -Pgddr5_h5gq2h24afr.VDD_135=1 -Pgddr5_h5gq2h24afr.CL=16"
	$(MAKE) -C tests_cocotb DUT=wck_train TAG=_a PARAMS="-Pgddr5_wck_train.ENTER_OPS=18902454178064 -Pgddr5_wck_train.EXIT_OPS=35399156109824 -Pgddr5_wck_train.PLLRST_OP=1445 -Pgddr5_wck_train.TLK=50"
	$(MAKE) -C tests_cocotb DUT=wck_train TAG=_b PARAMS="-Pgddr5_wck_train.ENTER_OPS=18902454178064 -Pgddr5_wck_train.EXIT_OPS=35399156109824 -Pgddr5_wck_train.PLLRST_OP=1445 -Pgddr5_wck_train.PLL_ON=1 -Pgddr5_wck_train.SETTLE=0 -Pgddr5_wck_train.CONFIRM=1 -Pgddr5_wck_train.BACKOFF=2 -Pgddr5_wck_train.TMRD=1 -Pgddr5_wck_train.MAX_STEPS=20 -Pgddr5_wck_train.TLK=30"
	$(MAKE) -C tests_cocotb DUT=wck_train TAG=_c PARAMS="-Pgddr5_wck_train.ENTER_OPS=18902454178064 -Pgddr5_wck_train.EXIT_OPS=35399156109824 -Pgddr5_wck_train.PLLRST_OP=1445 -Pgddr5_wck_train.CONFIRM=2 -Pgddr5_wck_train.SETTLE=3 -Pgddr5_wck_train.INV_FIX=0 -Pgddr5_wck_train.TMRD=3 -Pgddr5_wck_train.TLK=5"
	$(MAKE) -C tests_cocotb DUT=wck_train TAG=_d PARAMS="-Pgddr5_wck_train.ENTER_OPS=18902454178064 -Pgddr5_wck_train.EXIT_OPS=35399156109824 -Pgddr5_wck_train.PLLRST_OP=1445 -Pgddr5_wck_train.CONFIRM=5 -Pgddr5_wck_train.SETTLE=1 -Pgddr5_wck_train.PLL_ON=1 -Pgddr5_wck_train.TLK=1 -Pgddr5_wck_train.BACKOFF=1 -Pgddr5_wck_train.TMRD=2 -Pgddr5_wck_train.MAX_STEPS=14"
	$(MAKE) -C tests_cocotb DUT=addr_train
	$(MAKE) -C tests_cocotb DUT=addr_train TAG=_b PARAMS="-Pgddr5_addr_train.NTAP=12 -Pgddr5_addr_train.MIN_WIDTH=1 -Pgddr5_addr_train.TMRD=1 -Pgddr5_addr_train.SAMPLE_DLY=1 -Pgddr5_addr_train.SETTLE=1 -Pgddr5_addr_train.TADZ=1 -Pgddr5_addr_train.HAS_A12A13=0"
	$(MAKE) -C tests_cocotb DUT=addr_train TAG=_c PARAMS="-Pgddr5_addr_train.NTAP=48 -Pgddr5_addr_train.MIN_WIDTH=5 -Pgddr5_addr_train.TMRD=3 -Pgddr5_addr_train.SAMPLE_DLY=5 -Pgddr5_addr_train.SETTLE=3 -Pgddr5_addr_train.TADZ=7 -Pgddr5_addr_train.ENTER_OP=1536 -Pgddr5_addr_train.EXIT_OP=256"
	$(MAKE) -C tests_cocotb DUT=top_train TAG=_a PARAMS="$(TOP_SMALL) -Pgddr5_ctrl_top.REFRESH_EN=1 -Pgddr5_ctrl_top.TREFI=60 -Pgddr5_ctrl_top.TRFC=14 -Pgddr5_ctrl_top.POWER_EN=1 -Pgddr5_ctrl_top.PM_TCKE=4 -Pgddr5_ctrl_top.PM_TCKSRE=3 -Pgddr5_ctrl_top.PM_TCKSRX=3 -Pgddr5_ctrl_top.PM_TPD=5 -Pgddr5_ctrl_top.PM_TXPN=6 -Pgddr5_ctrl_top.PM_TXSNRW=14 -Pgddr5_ctrl_top.PM_TRDSRE=7 -Pgddr5_ctrl_top.PM_TWRSRE=11 -Pgddr5_ctrl_top.PM_TRAIN_EN=1 -Pgddr5_ctrl_top.WCK_TRAIN_EN=1 -Pgddr5_ctrl_top.WT_ENTER_OPS=18902454178064 -Pgddr5_ctrl_top.WT_EXIT_OPS=35399156109824 -Pgddr5_ctrl_top.WT_PLLRST_OP=1445 -Pgddr5_ctrl_top.WT_TMRD=3 -Pgddr5_ctrl_top.WT_TLK=20 -Pgddr5_ctrl_top.WT_SETTLE=2 -Pgddr5_ctrl_top.WT_CONFIRM=2 -Pgddr5_ctrl_top.WT_MAX_STEPS=12 -Pgddr5_ctrl_top.WT_BACKOFF=1 -Pgddr5_ctrl_top.WT_PLL_ON=1"
	$(MAKE) -C tests_cocotb DUT=top_train TAG=_b PARAMS="$(TOP_SMALL) -Pgddr5_ctrl_top.REFRESH_EN=1 -Pgddr5_ctrl_top.TREFI=60 -Pgddr5_ctrl_top.TRFC=14 -Pgddr5_ctrl_top.POWER_EN=1 -Pgddr5_ctrl_top.PM_TCKE=4 -Pgddr5_ctrl_top.PM_TCKSRE=3 -Pgddr5_ctrl_top.PM_TCKSRX=3 -Pgddr5_ctrl_top.PM_TPD=5 -Pgddr5_ctrl_top.PM_TXPN=6 -Pgddr5_ctrl_top.PM_TXSNRW=14 -Pgddr5_ctrl_top.PM_TRDSRE=7 -Pgddr5_ctrl_top.PM_TWRSRE=11 -Pgddr5_ctrl_top.PM_TRAIN_EN=1 -Pgddr5_ctrl_top.WCK_TRAIN_EN=1 -Pgddr5_ctrl_top.WT_ENTER_OPS=18902454178064 -Pgddr5_ctrl_top.WT_EXIT_OPS=35399156109824 -Pgddr5_ctrl_top.WT_PLLRST_OP=1445 -Pgddr5_ctrl_top.WT_TMRD=2 -Pgddr5_ctrl_top.WT_TLK=1 -Pgddr5_ctrl_top.WT_SETTLE=0 -Pgddr5_ctrl_top.WT_CONFIRM=1 -Pgddr5_ctrl_top.WT_MAX_STEPS=9 -Pgddr5_ctrl_top.WT_BACKOFF=0 -Pgddr5_ctrl_top.WT_PLL_ON=0 -Pgddr5_ctrl_top.PM_TRAIN_PD=1"
	$(MAKE) -C tests_cocotb DUT=hynix_train TAG=_a PARAMS="-Pgddr5_h5gq2h24afr.POWER_EN=1 -Pgddr5_h5gq2h24afr.PM_TRAIN_EN=1 -Pgddr5_h5gq2h24afr.WCK_TRAIN_EN=1 -Pgddr5_h5gq2h24afr.WT_TLK=40 -Pgddr5_h5gq2h24afr.WT_MAX_STEPS=16 -Pgddr5_h5gq2h24afr.WT_BACKOFF=1 -Pgddr5_h5gq2h24afr.WT_SETTLE=3 -Pgddr5_h5gq2h24afr.WT_CONFIRM=2 -Pgddr5_h5gq2h24afr.PLL_ON=1"
	$(MAKE) -C tests_cocotb DUT=hynix_train TAG=_b PARAMS="-Pgddr5_h5gq2h24afr.POWER_EN=1 -Pgddr5_h5gq2h24afr.PM_TRAIN_EN=1 -Pgddr5_h5gq2h24afr.PM_TRAIN_PD=1 -Pgddr5_h5gq2h24afr.WCK_TRAIN_EN=1 -Pgddr5_h5gq2h24afr.WT_TLK=10 -Pgddr5_h5gq2h24afr.WT_MAX_STEPS=10 -Pgddr5_h5gq2h24afr.WT_SETTLE=1 -Pgddr5_h5gq2h24afr.WT_CONFIRM=1 -Pgddr5_h5gq2h24afr.TCK_PS=800 -Pgddr5_h5gq2h24afr.VDD_135=1 -Pgddr5_h5gq2h24afr.CL=16"
	$(MAKE) -C tests_cocotb DUT=hynix_mr TAG=_a
	$(MAKE) -C tests_cocotb DUT=hynix_mr TAG=_b PARAMS="-Pgddr5_h5gq2h24afr.TCK_PS=1000 -Pgddr5_h5gq2h24afr.VDD_135=1 -Pgddr5_h5gq2h24afr.WL=4 -Pgddr5_h5gq2h24afr.CL=15 -Pgddr5_h5gq2h24afr.BG_ENABLE=0"
	$(MAKE) -C tests_cocotb DUT=hynix_mr TAG=_c PARAMS="-Pgddr5_h5gq2h24afr.TCK_PS=667 -Pgddr5_h5gq2h24afr.WL=7 -Pgddr5_h5gq2h24afr.CL=20 -Pgddr5_h5gq2h24afr.WR=19 -Pgddr5_h5gq2h24afr.CRC_EN=1 -Pgddr5_h5gq2h24afr.CRCWL=14 -Pgddr5_h5gq2h24afr.CRCRL=0 -Pgddr5_h5gq2h24afr.PLL_ON=0 -Pgddr5_h5gq2h24afr.PLL_BW=7 -Pgddr5_h5gq2h24afr.WCK_PIN=1 -Pgddr5_h5gq2h24afr.RDBI=1 -Pgddr5_h5gq2h24afr.WDBI=1 -Pgddr5_h5gq2h24afr.ABI_ON=0 -Pgddr5_h5gq2h24afr.DATA_TERM=2 -Pgddr5_h5gq2h24afr.WCK_TERM=2 -Pgddr5_h5gq2h24afr.SR_INT=2 -Pgddr5_h5gq2h24afr.LOW_FREQ=1 -Pgddr5_h5gq2h24afr.AUTO_SYNC=1 -Pgddr5_h5gq2h24afr.DATA_PREAMBLE=1"
	$(MAKE) -C tests_cocotb DUT=hynix_mr TAG=_d PARAMS="-Pgddr5_h5gq2h24afr.TCK_PS=6000 -Pgddr5_h5gq2h24afr.WL=1 -Pgddr5_h5gq2h24afr.CL=5 -Pgddr5_h5gq2h24afr.DATA_TERM=0 -Pgddr5_h5gq2h24afr.WCK_TERM=0 -Pgddr5_h5gq2h24afr.SR_INT=1 -Pgddr5_h5gq2h24afr.PLL_BW=5 -Pgddr5_h5gq2h24afr.CRCWL=7 -Pgddr5_h5gq2h24afr.CRCRL=1"
	$(MAKE) -C tests_cocotb DUT=hynix_mr TAG=_e PARAMS="-Pgddr5_h5gq2h24afr.RDBI=1 -Pgddr5_h5gq2h24afr.WDBI=0 -Pgddr5_h5gq2h24afr.AUTO_SYNC=1 -Pgddr5_h5gq2h24afr.DATA_PREAMBLE=0 -Pgddr5_h5gq2h24afr.CRC_EN=1 -Pgddr5_h5gq2h24afr.CRCWL=10 -Pgddr5_h5gq2h24afr.CRCRL=2"
	$(MAKE) -C tests_cocotb DUT=hynix_mr TAG=_f PARAMS="-Pgddr5_h5gq2h24afr.RDBI=0 -Pgddr5_h5gq2h24afr.WDBI=1 -Pgddr5_h5gq2h24afr.AUTO_SYNC=0 -Pgddr5_h5gq2h24afr.DATA_PREAMBLE=1 -Pgddr5_h5gq2h24afr.ABI_ON=0 -Pgddr5_h5gq2h24afr.PLL_BW=2"
	$(MAKE) -C tests_cocotb DUT=power TAG=_a PARAMS="-Pgddr5_power.TCKE=4 -Pgddr5_power.TCKSRE=3 -Pgddr5_power.TCKSRX=3 -Pgddr5_power.TPD=5 -Pgddr5_power.TXPN=6 -Pgddr5_power.TXSNRW=9 -Pgddr5_power.TRFC=8 -Pgddr5_power.TRDSRE=7 -Pgddr5_power.TWRSRE=11"
	$(MAKE) -C tests_cocotb DUT=power TAG=_b PARAMS="-Pgddr5_power.TCKE=4 -Pgddr5_power.TCKSRE=3 -Pgddr5_power.TCKSRX=3 -Pgddr5_power.TPD=5 -Pgddr5_power.TXPN=6 -Pgddr5_power.TXSNRW=9 -Pgddr5_power.TRFC=8 -Pgddr5_power.TRDSRE=7 -Pgddr5_power.TWRSRE=11 -Pgddr5_power.TRAIN_EN=1 -Pgddr5_power.TRAIN_PD=1"
	$(MAKE) -C tests_cocotb DUT=power TAG=_c PARAMS="-Pgddr5_power.TCKE=4 -Pgddr5_power.TCKSRE=3 -Pgddr5_power.TCKSRX=3 -Pgddr5_power.TPD=5 -Pgddr5_power.TXPN=6 -Pgddr5_power.TXSNRW=9 -Pgddr5_power.TRFC=8 -Pgddr5_power.TRDSRE=7 -Pgddr5_power.TWRSRE=11 -Pgddr5_power.TRAIN_EN=1"
	$(MAKE) -C tests_cocotb DUT=power TAG=_d PARAMS="-Pgddr5_power.TCKE=1 -Pgddr5_power.TCKSRE=0 -Pgddr5_power.TCKSRX=0 -Pgddr5_power.TPD=1 -Pgddr5_power.TXPN=1 -Pgddr5_power.TXSNRW=1 -Pgddr5_power.TRFC=1 -Pgddr5_power.TRDSRE=0 -Pgddr5_power.TWRSRE=1"
	$(MAKE) -C tests_cocotb DUT=power TAG=_e
	$(MAKE) -C tests_cocotb DUT=power TAG=_f PARAMS="-Pgddr5_power.TCKE=12 -Pgddr5_power.TCKSRE=2 -Pgddr5_power.TCKSRX=2 -Pgddr5_power.TPD=3 -Pgddr5_power.TXPN=4 -Pgddr5_power.TXSNRW=5 -Pgddr5_power.TRFC=4 -Pgddr5_power.TRDSRE=6 -Pgddr5_power.TWRSRE=9"
	$(MAKE) -C tests_cocotb DUT=core_drain TAG=_a PARAMS="$(CORE_SMALL)"
	$(MAKE) -C tests_cocotb DUT=core_drain TAG=_b PARAMS="$(CORE_SMALL) -Pgddr5_ctrl_core.REFRESH_EN=1 -Pgddr5_ctrl_core.TREFI=60 -Pgddr5_ctrl_core.TRFC=14"
	$(MAKE) -C tests_cocotb DUT=ctrl_ref_ab TAG=_a PARAMS="$(CORE_SMALL) -Pgddr5_ctrl_core.REFRESH_EN=1 -Pgddr5_ctrl_core.TREFI=150 -Pgddr5_ctrl_core.TRFC=14"
	$(MAKE) -C tests_cocotb DUT=ctrl_ref_ab TAG=_b PARAMS="-Pgddr5_ctrl_core.REFRESH_EN=1 -Pgddr5_ctrl_core.TREFI=500 -Pgddr5_ctrl_core.TRFC=98"
	$(MAKE) -C tests_cocotb DUT=ctrl_ref_ab TAG=_c PARAMS="$(CORE_SMALL) -Pgddr5_ctrl_core.REFRESH_EN=1 -Pgddr5_ctrl_core.TREFI=100 -Pgddr5_ctrl_core.TRFC=30 -Pgddr5_ctrl_core.AUTO_PRECHARGE=1"
	$(MAKE) -C tests_cocotb DUT=ctrl_ref_ab TAG=_d PARAMS="$(CORE_SMALL) -Pgddr5_ctrl_core.REFRESH_EN=1 -Pgddr5_ctrl_core.TREFI=70 -Pgddr5_ctrl_core.TRFC=60 -Pgddr5_ctrl_core.URGENT_DEBT=3"
	$(MAKE) -C tests_cocotb DUT=ctrl_ref_ab TAG=_e PARAMS="$(CORE_SMALL) -Pgddr5_ctrl_core.TPPD=20 -Pgddr5_ctrl_core.TRC=30 -Pgddr5_ctrl_core.REFRESH_EN=1 -Pgddr5_ctrl_core.TREFI=120 -Pgddr5_ctrl_core.TRFC=14"
	$(MAKE) -C tests_cocotb DUT=hynix_ref TAG=_a
	$(MAKE) -C tests_cocotb DUT=hynix_ref TAG=_b PARAMS="-Pgddr5_h5gq2h24afr.TCK_PS=8000"
	$(MAKE) -C tests_cocotb DUT=hynix_ref TAG=_c PARAMS="-Pgddr5_h5gq2h24afr.TCK_PS=1000 -Pgddr5_h5gq2h24afr.VDD_135=1 -Pgddr5_h5gq2h24afr.WL=4 -Pgddr5_h5gq2h24afr.CL=15 -Pgddr5_h5gq2h24afr.AUTO_PRECHARGE=1"
	$(MAKE) -C tests_cocotb DUT=ctrl_core
	$(MAKE) -C tests_cocotb DUT=ctrl_core TAG=_ap PARAMS="-Pgddr5_ctrl_core.AUTO_PRECHARGE=1"
	$(MAKE) -C tests_cocotb DUT=ctrl_core TAG=_small PARAMS="$(CORE_SMALL)"
	$(MAKE) -C tests_cocotb DUT=ctrl_core TAG=_small_ap PARAMS="$(CORE_SMALL) -Pgddr5_ctrl_core.AUTO_PRECHARGE=1"
	$(MAKE) -C tests_cocotb DUT=ctrl_core TAG=_faw PARAMS="$(CORE_FAW)"
	$(MAKE) -C tests_cocotb DUT=ctrl_core TAG=_w32 PARAMS="$(CORE_W32)"

clean:
	rm -rf $(BUILD)
	$(MAKE) -C tests_cocotb clean

# Every module proof except the whole command path (gddr5_ctrl_core) and the host-facing top
# (gddr5_ctrl_top), which need hours. `make formal-fast` runs them in turn; CI runs one
# `formal-fast-<module>` per job. `make formal` runs everything.
FAST_MODS := refresh_ab bank_fsm act_window timing req_fifo cmd_enc wck_ch addr_map refresh_pb wck_train addr_train power init sched
.PHONY: formal-fast $(addprefix formal-fast-,$(FAST_MODS))
formal-fast: $(addprefix formal-fast-,$(FAST_MODS))

formal-fast-refresh_ab:
	cd formal/refresh_ab && for t in $(FORMAL_REFRESH_TASKS); do sby -f refresh_ab.sby $$t || exit 1; done
formal-fast-bank_fsm:
	cd formal/bank_fsm && for t in $(FORMAL_BANK_FSM_TASKS); do sby -f bank_fsm.sby $$t || exit 1; done
formal-fast-act_window:
	cd formal/act_window && for t in $(FORMAL_ACT_WINDOW_TASKS); do sby -f act_window.sby $$t || exit 1; done
formal-fast-timing:
	cd formal/timing && for t in $(FORMAL_TIMING_TASKS); do sby -f timing.sby $$t || exit 1; done
formal-fast-req_fifo:
	cd formal/req_fifo && for t in $(FORMAL_REQ_FIFO_TASKS); do sby -f req_fifo.sby $$t || exit 1; done
formal-fast-cmd_enc:
	cd formal/cmd_enc && for t in $(FORMAL_CMD_ENC_TASKS); do sby -f cmd_enc.sby $$t || exit 1; done
formal-fast-wck_ch:
	cd formal/wck_ch && for t in $(FORMAL_WCK_CH_TASKS); do sby -f wck_ch.sby $$t || exit 1; done
formal-fast-addr_map:
	cd formal/addr_map && for t in $(FORMAL_ADDR_MAP_TASKS); do sby -f addr_map.sby $$t || exit 1; done
formal-fast-refresh_pb:
	cd formal/refresh_pb && for t in $(FORMAL_REFRESH_PB_TASKS); do sby -f refresh_pb.sby $$t || exit 1; done
formal-fast-addr_train:
	cd formal/addr_train && for t in $(FORMAL_ADDR_TRAIN_TASKS); do sby -f addr_train.sby $$t || exit 1; done
formal-fast-wck_train:
	cd formal/wck_train && for t in $(FORMAL_WCK_TRAIN_TASKS); do sby -f wck_train.sby $$t || exit 1; done
formal-fast-power:
	cd formal/power && for t in $(FORMAL_POWER_TASKS); do sby -f power.sby $$t || exit 1; done
formal-fast-init:
	cd formal/init && for t in $(FORMAL_INIT_TASKS); do sby -f init.sby $$t || exit 1; done
formal-fast-sched:
	cd formal/sched && for t in $(FORMAL_SCHED_TASKS); do sby -f sched.sby $$t || exit 1; done
