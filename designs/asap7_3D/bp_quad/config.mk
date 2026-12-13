# 3D implementation from ord-pre through routing.
export DESIGN_NAME = bsg_chip
export DESIGN_NICKNAME = bp_quad
export PLATFORM = asap7_3D

export CORE_UTILIZATION ?= 45
export CORE_MARGIN ?= 5
export PLACE_DENSITY_LB_ADDON ?= 0.08
export MACRO_PLACE_HALO ?= 1 1

# Legalization limits in microns (x y).
ifeq ($(origin PIN3D_DPL_MAX_DISPLACEMENT),undefined)
  # SRAMs leave fewer legal sites, especially in the dense bottom corner.
  export PIN3D_DPL_MAX_DISPLACEMENT_UPPER ?= 50 50
  export PIN3D_DPL_MAX_DISPLACEMENT_BOTTOM ?= 100 100
  export PIN3D_CTS_DPL_MAX_DISPLACEMENT ?= 100 100
endif

# Design inputs
export ADDITIONAL_LEFS = $(PLATFORM_DIR)/lef_bottom/fakeram_block/sram_asap7_116x128_1rw.bottom.lef \
                         $(PLATFORM_DIR)/lef_bottom/fakeram_block/sram_asap7_124x64_1rw.bottom.lef \
                         $(PLATFORM_DIR)/lef_bottom/fakeram_block/sram_asap7_32x32_1rw.bottom.lef \
                         $(PLATFORM_DIR)/lef_bottom/fakeram_block/sram_asap7_48x256_1rw.bottom.lef \
                         $(PLATFORM_DIR)/lef_bottom/fakeram_block/sram_asap7_62x64_1rw.bottom.lef \
                         $(PLATFORM_DIR)/lef_bottom/fakeram_block/sram_asap7_64x512_1rw.bottom.lef \
                         $(PLATFORM_DIR)/lef_upper/fakeram_block/sram_asap7_116x128_1rw.upper.lef \
                         $(FLOW_HOME)/designs/asap7_3D/bp_quad/lef/sram_asap7_124x64_1rw.upper.lef \
                         $(PLATFORM_DIR)/lef_upper/fakeram_block/sram_asap7_32x32_1rw.upper.lef \
                         $(PLATFORM_DIR)/lef_upper/fakeram_block/sram_asap7_48x256_1rw.upper.lef \
                         $(PLATFORM_DIR)/lef_upper/fakeram_block/sram_asap7_62x64_1rw.upper.lef \
                         $(PLATFORM_DIR)/lef_upper/fakeram_block/sram_asap7_64x512_1rw.upper.lef
export ADDITIONAL_LIBS = $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/sram_asap7_116x128_1rw.bottom.lib \
                         $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/sram_asap7_124x64_1rw.bottom.lib \
                         $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/sram_asap7_32x32_1rw.bottom.lib \
                         $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/sram_asap7_48x256_1rw.bottom.lib \
                         $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/sram_asap7_62x64_1rw.bottom.lib \
                         $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/sram_asap7_64x512_1rw.bottom.lib \
                         $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/sram_asap7_116x128_1rw.upper.lib \
                         $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/sram_asap7_124x64_1rw.upper.lib \
                         $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/sram_asap7_32x32_1rw.upper.lib \
                         $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/sram_asap7_48x256_1rw.upper.lib \
                         $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/sram_asap7_62x64_1rw.upper.lib \
                         $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/sram_asap7_64x512_1rw.upper.lib
