# 3D implementation from ord-pre through routing.
export DESIGN_NAME = jpeg_encoder
export DESIGN_NICKNAME = jpeg
export PLATFORM = asap7_nangate45_3D

export CORE_UTILIZATION ?= 50
export CORE_MARGIN ?= 2
export PLACE_DENSITY_LB_ADDON ?= 0.10
export MACRO_PLACE_HALO_UPPER ?= 1 1
export MACRO_PLACE_HALO_BOTTOM ?= 5 5

export SKIP_GATE_CLONING ?= 1

# Design inputs
# Preserve the original upper-first LEF order for this case.
export SC_LEF_BOTTOM_COVER ?= \
  $(PLATFORM_DIR)/lef_upper/asap7sc7p5t_28_R_1x_220121a.upper.processed.lef \
  $(PLATFORM_DIR)/lef_bottom/NangateOpenCellLibrary.macro.mod.bottom.cover.processed.lef
