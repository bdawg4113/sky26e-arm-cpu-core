# Unit tests (cocotb, Icarus):  make          alu and decoder
#                               make DUT=alu  one: alu decoder control systick exceptions
SIM ?= icarus
TOPLEVEL_LANG = verilog
SRC = $(PWD)/../../src
# control, systick and exceptions test pipeline blocks the chip does not use yet
ALL_DUTS = alu decoder

ifeq ($(DUT),)

.PHONY: all
all:
	for d in $(ALL_DUTS); do $(MAKE) DUT=$$d || exit 1; done
	for d in $(ALL_DUTS); do python3 -m cocotb_tools.check_results results_$$d.xml || exit 1; done

clean:
	rm -rf sim_build results_*.xml

else

PKGS = $(SRC)/ahb_pkg.sv $(SRC)/cpu_pkg.sv
ifeq ($(DUT),alu)
VERILOG_SOURCES = $(PKGS) $(SRC)/alu.sv $(PWD)/alu_tb.sv
TOPLEVEL = alu_tb
else ifeq ($(DUT),decoder)
VERILOG_SOURCES = $(PKGS) $(SRC)/decoder.sv $(PWD)/decoder_tb.sv
TOPLEVEL = decoder_tb
else ifeq ($(DUT),control)
VERILOG_SOURCES = $(PKGS) $(SRC)/control.sv $(PWD)/control_tb.sv
TOPLEVEL = control_tb
else ifeq ($(DUT),systick)
VERILOG_SOURCES = $(SRC)/systick.sv
TOPLEVEL = systick
else ifeq ($(DUT),exceptions)
VERILOG_SOURCES = $(SRC)/exception_controller.sv
TOPLEVEL = exception_controller
endif

COCOTB_TEST_MODULES = test_$(DUT)
SIM_BUILD = sim_build/$(DUT)
COCOTB_RESULTS_FILE = results_$(DUT).xml

include $(shell cocotb-config --makefiles)/Makefile.sim

endif
