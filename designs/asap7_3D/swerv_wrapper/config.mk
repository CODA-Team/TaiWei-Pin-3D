# 3D implementation from ord-pre through routing.
export DESIGN_NAME = swerv_wrapper
export PLATFORM = asap7_3D

export CORE_UTILIZATION ?= 50
export CORE_MARGIN ?= 2
export PLACE_DENSITY_LB_ADDON ?= 0.08
export MACRO_PLACE_HALO ?= 1 1

# Legalization limits in microns (x y).
ifeq ($(origin PIN3D_DPL_MAX_DISPLACEMENT),undefined)
  # Macro-halo row cuts leave some bottom buffers over 40um from usable rows.
  # Use this budget in bottom legalization and the owner CTS placement calls.
  export PIN3D_DPL_MAX_DISPLACEMENT_BOTTOM ?= 50 50
  export PIN3D_CTS_DPL_MAX_DISPLACEMENT ?= 50 50
endif

# Design inputs
export ADDITIONAL_LEFS = $(sort $(wildcard $(PLATFORM_DIR)/lef_bottom/fakeram_block/*.lef)) \
                         $(sort $(wildcard $(PLATFORM_DIR)/lef_upper/fakeram_block/*.lef))
export ADDITIONAL_LIBS = $(sort $(wildcard $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/*.lib)) \
                         $(sort $(wildcard $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/*.lib))
