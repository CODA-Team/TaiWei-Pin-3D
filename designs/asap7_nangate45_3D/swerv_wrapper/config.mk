# 3D implementation from ord-pre through routing.
export DESIGN_NAME = swerv_wrapper
export PLATFORM = asap7_nangate45_3D

export CORE_UTILIZATION ?= 40
export CORE_MARGIN ?= 2
export PLACE_DENSITY_LB_ADDON ?= 0.08
export MACRO_PLACE_HALO ?= 1 1
export MACRO_PLACE_HALO_UPPER ?= 1 1
export MACRO_PLACE_HALO_BOTTOM ?= 5 5

# Design inputs
export ADDITIONAL_LEFS = $(sort $(wildcard $(PLATFORM_DIR)/lef_bottom/fakeram_block/*.lef)) \
                         $(sort $(wildcard $(PLATFORM_DIR)/lef_upper/fakeram_block/*.lef))
export ADDITIONAL_LIBS = $(sort $(wildcard $(PLATFORM_DIR)/lib_bottom/fakeram/*.lib)) \
                         $(sort $(wildcard $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/*.lib))
