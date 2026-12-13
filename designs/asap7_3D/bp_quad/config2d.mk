# 2D physical synthesis through ord-tier-partition.
export DESIGN_NAME = bsg_chip
export DESIGN_NICKNAME = bp_quad
export PLATFORM = asap7

export SYNTH_HIERARCHICAL ?= 1

export CORE_UTILIZATION ?= 30
export CORE_MARGIN ?= 5

# Design inputs
export VERILOG_FILES = $(DESIGN_HOME)/asap7_3D/$(DESIGN_NICKNAME)/bsg_chip_block.sv2v.v \
                       $(DESIGN_HOME)/asap7_3D/$(DESIGN_NICKNAME)/fakeram45_32x32_dp.v
export SDC_FILE      = $(DESIGN_HOME)/asap7_3D/$(DESIGN_NICKNAME)/bsg_chip.sdc
export ADDITIONAL_LEFS = $(PLATFORM_DIR)/lef/fakeram/sram_asap7_116x128_1rw.lef \
                         $(PLATFORM_DIR)/lef/fakeram/sram_asap7_124x64_1rw.lef \
                         $(PLATFORM_DIR)/lef/fakeram/sram_asap7_32x32_1rw.lef \
                         $(PLATFORM_DIR)/lef/fakeram/sram_asap7_48x256_1rw.lef \
                         $(PLATFORM_DIR)/lef/fakeram/sram_asap7_62x64_1rw.lef \
                         $(PLATFORM_DIR)/lef/fakeram/sram_asap7_64x512_1rw.lef
export ADDITIONAL_LIBS = $(PLATFORM_DIR)/lib/NLDM/fakeram/sram_asap7_116x128_1rw.lib \
                         $(PLATFORM_DIR)/lib/NLDM/fakeram/sram_asap7_124x64_1rw.lib \
                         $(PLATFORM_DIR)/lib/NLDM/fakeram/sram_asap7_32x32_1rw.lib \
                         $(PLATFORM_DIR)/lib/NLDM/fakeram/sram_asap7_48x256_1rw.lib \
                         $(PLATFORM_DIR)/lib/NLDM/fakeram/sram_asap7_62x64_1rw.lib \
                         $(PLATFORM_DIR)/lib/NLDM/fakeram/sram_asap7_64x512_1rw.lib
