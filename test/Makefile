# Makefile
# See https://docs.cocotb.org/en/stable/quickstart.html for more info
#
#   make            the chip tests (test.py), what CI runs
#   make GATES=yes  the same on the gate-level netlist
#   make direct     every program on the core without the pins
#   make unit       ALU, decoder, control, SysTick and exception controller
#   make sv         the SystemVerilog benches (bus, LSU, counter, ...)
#   make all-tests  all three
#   make lint       Verilator lint of the chip

# defaults
SIM ?= icarus
FST ?= -fst # Use more efficient FST format
TOPLEVEL_LANG ?= verilog
SRC_DIR = $(PWD)/../src

# The packages come first: the files after them use their types.
PROJECT_SOURCES = ahb_pkg.sv cpu_pkg.sv \
                  project.v ahb_pin_bridge.sv cpu_core.sv \
                  ahb_manager.sv alu.sv branch_unit.sv control.sv decoder.sv \
                  exception_controller.sv exception_mem_port.sv exception_unit.sv \
                  ex_mem_reg.sv fetch.sv hazard_unit.sv id_branch_unit.sv id_ex_reg.sv \
                  if_id_reg.sv load_store_unit.sv mem_wb_reg.sv multi_transfer_unit.sv \
                  pipeline_control.sv register_file.sv special_regs.sv systick.sv writeback.sv

# The off-chip system the testbench connects to the pins
HOST_SOURCES = ahb_interconnect.sv ahb_mem.sv ahb_to_apb.sv cycle_counter.sv led_apb.sv \
               link_host.sv host_system.sv

VERILOG_SOURCES += $(PWD)/host/config_defines.vh

ifneq ($(GATES),yes)

# RTL simulation:
SIM_BUILD				= sim_build/rtl
VERILOG_SOURCES += $(addprefix $(SRC_DIR)/,$(PROJECT_SOURCES))

else

# Gate level simulation:
SIM_BUILD				= sim_build/gl
COMPILE_ARGS    += -DGL_TEST
COMPILE_ARGS    += -DGATE_LEVEL_SIM
COMPILE_ARGS    += -DFUNCTIONAL
COMPILE_ARGS    += -DUSE_POWER_PINS
COMPILE_ARGS    += -DSIM
COMPILE_ARGS    += -DUNIT_DELAY=\#1
VERILOG_SOURCES += $(PDK_ROOT)/sky130A/libs.ref/sky130_fd_sc_hd/verilog/primitives.v
VERILOG_SOURCES += $(PDK_ROOT)/sky130A/libs.ref/sky130_fd_sc_hd/verilog/sky130_fd_sc_hd.v
VERILOG_SOURCES += $(SRC_DIR)/ahb_pkg.sv

# this gets copied in by the GDS action workflow
VERILOG_SOURCES += $(PWD)/gate_level_netlist.v

endif

# Allow sharing configuration between design and testbench via `include`:
COMPILE_ARGS 		+= -I$(SRC_DIR) -I$(PWD)/host

# Include the testbench sources:
VERILOG_SOURCES += $(addprefix $(PWD)/host/,$(HOST_SOURCES))
ifeq ($(DIRECT),yes)
VERILOG_SOURCES += $(PWD)/tb_direct.v
TOPLEVEL = tb_direct
SIM_BUILD = sim_build/direct
COCOTB_RESULTS_FILE = results_direct.xml
export DIRECT
else
VERILOG_SOURCES += $(PWD)/tb.v
TOPLEVEL = tb
endif

# make WAVES=1 writes tb.fst
ifeq ($(WAVES),1)
PLUSARGS += +WAVES
endif

# List test modules to run, separated by commas and without the .py suffix:
COCOTB_TEST_MODULES = test

# include cocotb's make rules to take care of the simulator setup
include $(shell cocotb-config --makefiles)/Makefile.sim

.PHONY: unit sv lint direct all-tests

direct:
	$(MAKE) DIRECT=yes
	python3 -m cocotb_tools.check_results results_direct.xml

unit:
	$(MAKE) -C unit

sv:
	sv/run.sh

lint:
	verilator --lint-only -Wall -Wno-fatal --top-module tt_um_bdawg4113_armv6m \
	  $(addprefix $(SRC_DIR)/,$(PROJECT_SOURCES))

all-tests: sv unit direct
	$(MAKE) sim
	python3 -m cocotb_tools.check_results results.xml
