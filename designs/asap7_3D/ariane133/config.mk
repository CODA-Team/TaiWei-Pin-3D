# 3D implementation from ord-pre through routing.
export DESIGN_NAME = ariane
export DESIGN_NICKNAME = ariane133
export PLATFORM = asap7_3D

export CORE_UTILIZATION ?= 50
export CORE_MARGIN ?= 5
export PLACE_DENSITY_LB_ADDON ?= 0.08
export MACRO_PLACE_HALO ?= 1 1

# Legalization limits in microns (x y).
ifeq ($(origin PIN3D_DPL_MAX_DISPLACEMENT),undefined)
  # The bottom legalization pass relocates 2D timing buffers around the SRAM banks.
  # CTS adds buffers in a different placement population than the initial DPL pass.
  export PIN3D_DPL_MAX_DISPLACEMENT_BOTTOM ?= 27 50
  export PIN3D_CTS_DPL_MAX_DISPLACEMENT ?= 50 50
endif

# Design inputs
export ADDITIONAL_LEFS = $(PLATFORM_DIR)/lef_bottom/fakeram_block/sram_asap7_16x256_1rw.bottom.lef \
                         $(PLATFORM_DIR)/lef_upper/fakeram_block/sram_asap7_16x256_1rw.upper.lef
export ADDITIONAL_LIBS = $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/sram_asap7_16x256_1rw.bottom.lib \
                         $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/sram_asap7_16x256_1rw.upper.lib
