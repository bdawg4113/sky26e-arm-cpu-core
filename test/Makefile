# Makefile
# See https://docs.cocotb.org/en/stable/quickstart.html for more info
#
#   make            the chip tests (test.py), what CI runs
#   make GATES=yes  the same on the gate-level netlist
#   make unit       ALU and decoder against reference models
#   make all-tests  both
#   make lint       Verilator lint of the chip

# defaults
SIM ?= icarus
FST ?= -fst # Use more efficient FST format
TOPLEVEL_LANG ?= verilog
SRC_DIR = $(PWD)/../src

# The packages come first: the files after them use their types.
PROJECT_SOURCES = ahb_pkg.sv cpu_pkg.sv \
                  project.v mc_core.sv mc_regfile.sv mc_clock_gate.sv mc_pin_bus.sv \
                  alu.sv decoder.sv \
                  special_regs.sv exception_controller.sv systick.sv

# The off-chip system the testbench connects to the pins
HOST_SOURCES = ahb_interconnect.sv ahb_mem.sv ahb_to_apb.sv cycle_counter.sv led_apb.sv \
               link_host.sv host_system.sv

VERILOG_SOURCES += $(PWD)/host/config_defines.vh

ifneq ($(GATES),yes)

# RTL simulation:
SIM_BUILD				= sim_build/rtl
COMPILE_ARGS    += -DSIM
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
VERILOG_SOURCES += $(PWD)/tb.v
TOPLEVEL = tb

# make WAVES=1 writes tb.fst
ifeq ($(WAVES),1)
PLUSARGS += +WAVES
endif

# List test modules to run, separated by commas and without the .py suffix:
COCOTB_TEST_MODULES = test

# include cocotb's make rules to take care of the simulator setup
include $(shell cocotb-config --makefiles)/Makefile.sim

.PHONY: unit lint all-tests

unit:
	$(MAKE) -C unit

lint:
	verilator --lint-only -Wall -Wno-fatal -DSIM --top-module tt_um_bdawg4113_armv6m \
	  $(addprefix $(SRC_DIR)/,$(filter-out ahb_pkg.sv,$(PROJECT_SOURCES)))

all-tests: unit
	$(MAKE) sim
	python3 -m cocotb_tools.check_results results.xml
