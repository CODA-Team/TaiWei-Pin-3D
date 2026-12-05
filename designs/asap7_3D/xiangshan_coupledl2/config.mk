export DESIGN_NAME = CoupledL2
export DESIGN_NICKNAME = xiangshan_coupledl2
export PLATFORM = asap7_3D

export PIN3D_SPLIT_PORT_DRIVEN_NETS ?= 1
export PIN3D_INACTIVE_TIER_DONT_TOUCH ?= 1
export SKIP_INCREMENTAL_REPAIR = 0
export SKIP_GATE_CLONING = 0

export SC_LEF_UPPER_COVER ?= \
  $(PLATFORM_DIR)/lef_bottom/asap7sc7p5t_28_R_1x_220121a.bottom.lef \
  $(PLATFORM_DIR)/lef_upper/asap7sc7p5t_28_R_1x_220121a.upper.cover.lef
export SC_LEF_BOTTOM_COVER ?= \
  $(PLATFORM_DIR)/lef_bottom/asap7sc7p5t_28_R_1x_220121a.bottom.cover.lef \
  $(PLATFORM_DIR)/lef_upper/asap7sc7p5t_28_R_1x_220121a.upper.lef
export ADDITIONAL_LEFS = \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/xiangshan_coupledl2/array_2048x137_bk.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/xiangshan_coupledl2/array_256x104.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/xiangshan_coupledl2/array_256x13.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/xiangshan_coupledl2/array_256x16.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/xiangshan_coupledl2/array_256x164.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/xiangshan_coupledl2/array_256x8_0.bottom.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/xiangshan_coupledl2/array_2048x137_bk.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/xiangshan_coupledl2/array_256x104.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/xiangshan_coupledl2/array_256x13.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/xiangshan_coupledl2/array_256x16.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/xiangshan_coupledl2/array_256x164.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/xiangshan_coupledl2/array_256x8_0.upper.lef
export ADDITIONAL_LEFS_UPPER_COVER = \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/xiangshan_coupledl2/array_2048x137_bk.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/xiangshan_coupledl2/array_256x104.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/xiangshan_coupledl2/array_256x13.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/xiangshan_coupledl2/array_256x16.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/xiangshan_coupledl2/array_256x164.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/xiangshan_coupledl2/array_256x8_0.bottom.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_cover/xiangshan_coupledl2/array_2048x137_bk.upper.cover.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_cover/xiangshan_coupledl2/array_256x104.upper.cover.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_cover/xiangshan_coupledl2/array_256x13.upper.cover.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_cover/xiangshan_coupledl2/array_256x16.upper.cover.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_cover/xiangshan_coupledl2/array_256x164.upper.cover.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_cover/xiangshan_coupledl2/array_256x8_0.upper.cover.lef
export ADDITIONAL_LEFS_BOTTOM_COVER = \
  $(PLATFORM_DIR)/lef_bottom/fakeram_cover/xiangshan_coupledl2/array_2048x137_bk.bottom.cover.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_cover/xiangshan_coupledl2/array_256x104.bottom.cover.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_cover/xiangshan_coupledl2/array_256x13.bottom.cover.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_cover/xiangshan_coupledl2/array_256x16.bottom.cover.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_cover/xiangshan_coupledl2/array_256x164.bottom.cover.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_cover/xiangshan_coupledl2/array_256x8_0.bottom.cover.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/xiangshan_coupledl2/array_2048x137_bk.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/xiangshan_coupledl2/array_256x104.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/xiangshan_coupledl2/array_256x13.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/xiangshan_coupledl2/array_256x16.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/xiangshan_coupledl2/array_256x164.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/xiangshan_coupledl2/array_256x8_0.upper.lef
export ADDITIONAL_LIBS = \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/xiangshan_coupledl2/array_2048x137_bk.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/xiangshan_coupledl2/array_256x104.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/xiangshan_coupledl2/array_256x13.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/xiangshan_coupledl2/array_256x16.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/xiangshan_coupledl2/array_256x164.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/xiangshan_coupledl2/array_256x8_0.bottom.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/xiangshan_coupledl2/array_2048x137_bk.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/xiangshan_coupledl2/array_256x104.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/xiangshan_coupledl2/array_256x13.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/xiangshan_coupledl2/array_256x16.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/xiangshan_coupledl2/array_256x164.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/xiangshan_coupledl2/array_256x8_0.upper.lib

# Microns per axis; used by the successful physical-flow regression.
# Keep the budget with the design so normal launches do not need job overrides.
export PIN3D_DPL_MAX_DISPLACEMENT ?= 100 100

export MACRO_PLACE_HALO = 1 1
export MACRO_PLACE_HALO_UPPER = 1 1
export MACRO_PLACE_HALO_BOTTOM = 1 1

export CORE_UTILIZATION = 50
export CORE_ASPECT_RATIO = 1
export CORE_MARGIN = 5
export PLACE_DENSITY_LB_ADDON = 0.08
export TNS_END_PERCENT = 100
export DETAILED_ROUTE_END_ITERATION = 20
export GLOBAL_ROUTE_ARGS = -verbose -congestion_iterations 30

export NUM_CORES ?= 32
