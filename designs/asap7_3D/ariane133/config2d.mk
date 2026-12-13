# 2D physical synthesis through ord-tier-partition.
export DESIGN_NAME = ariane
export DESIGN_NICKNAME = ariane133
export PLATFORM = asap7

export SYNTH_HIERARCHICAL ?= 1

export CORE_UTILIZATION ?= 30
export CORE_MARGIN ?= 5
export MACRO_PLACE_HALO ?= 5 5

# Design inputs
export VERILOG_FILES = $(DESIGN_HOME)/asap7_3D/ariane133/ariane.v
export SDC_FILE      = $(DESIGN_HOME)/asap7_3D/ariane133/ariane.sdc
export ADDITIONAL_LEFS = $(PLATFORM_DIR)/lef/fakeram/sram_asap7_16x256_1rw.lef
export ADDITIONAL_LIBS = $(PLATFORM_DIR)/lib/NLDM/fakeram/sram_asap7_16x256_1rw.lib
