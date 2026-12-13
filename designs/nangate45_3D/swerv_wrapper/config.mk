# 3D implementation from ord-pre through routing.
export DESIGN_NAME = swerv_wrapper
export PLATFORM = nangate45_3D

export CORE_UTILIZATION ?= 40
export CORE_MARGIN ?= 2
export PLACE_DENSITY_LB_ADDON ?= 0.08
export MACRO_PLACE_HALO ?= 5 5

# Design inputs
export ADDITIONAL_LEFS = $(sort $(wildcard $(PLATFORM_DIR)/lef_bottom/fakeram_block/*.lef)) \
                         $(sort $(wildcard $(PLATFORM_DIR)/lef_upper/fakeram_block/*.lef))
export ADDITIONAL_LIBS = $(sort $(wildcard $(PLATFORM_DIR)/lib_bottom/fakeram/*.lib)) \
                         $(sort $(wildcard $(PLATFORM_DIR)/lib_upper/fakeram/*.lib))
export FASTROUTE_TCL ?= $(DESIGN_HOME)/$(PLATFORM)/$(DESIGN_NAME)/fastroute.tcl
