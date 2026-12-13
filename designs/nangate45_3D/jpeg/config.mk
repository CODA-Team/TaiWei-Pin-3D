# 3D implementation from ord-pre through routing.
export DESIGN_NAME = jpeg_encoder
export DESIGN_NICKNAME = jpeg
export PLATFORM = nangate45_3D

export CORE_UTILIZATION ?= 60
export CORE_MARGIN ?= 1
export PLACE_DENSITY_LB_ADDON ?= 0.10
export MACRO_PLACE_HALO_UPPER ?= 5 5
export MACRO_PLACE_HALO_BOTTOM ?= 5 5

export CTS3D_SKIP_INCREMENTAL_REPAIR ?= 1

# Design inputs
# Preserve the original upper-first LEF order for this case.
export SC_LEF_BOTTOM_COVER ?= \
  $(PLATFORM_DIR)/lef_upper/NangateOpenCellLibrary.macro.mod.upper.lef \
  $(PLATFORM_DIR)/lef_bottom/NangateOpenCellLibrary.macro.mod.bottom.cover.lef
