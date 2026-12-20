# Makefile for SystemVerilog simulation with Verilator
# Usage: make sim TOP=<testbench_name>

# Default target
TOP     ?= and_gate_tb
RTL_DIR  = ../rtl
TB_DIR   = ../tb
TB_ASSERT_DIR = ../tb/assertions
PKG_FILES = $(wildcard $(RTL_DIR)/*_pkg.sv)
RTL_FILES = $(filter-out $(PKG_FILES), $(wildcard $(RTL_DIR)/*.sv))

sim:
	verilator --binary --sv --trace \
		-o $(TOP) \
		$(PKG_FILES) $(RTL_FILES) $(TB_DIR)/$(TOP).sv $(TB_ASSERT_DIR)/*.sv \
		--top-module $(TOP)
	./obj_dir/$(TOP) +verilator+seed+$(shell date +%s)
	gtkwave ../sim/$(TOP).vcd

synth:
	yosys -p "read_verilog -sv $(RTL_DIR)/$(MODULE).sv; \
	           synth -top $(MODULE); \
	           write_verilog ../sim/$(MODULE)_synth.v; \
	           stat"

cpu_synth:
	yosys -p "read_verilog -sv $(RTL_DIR)/*.sv; \
	           synth -top $(TOP); \
	           stat"

clean:
	rm -rf obj_dir
	rm -f ../sim/*.vcd
