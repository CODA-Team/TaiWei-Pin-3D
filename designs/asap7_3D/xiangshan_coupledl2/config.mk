# 3D implementation from ord-pre through routing.
export DESIGN_NAME = CoupledL2
export DESIGN_NICKNAME = xiangshan_coupledl2
export PLATFORM = asap7_3D

export CORE_UTILIZATION ?= 50
export CORE_MARGIN ?= 5
export PLACE_DENSITY_LB_ADDON ?= 0.08
export MACRO_PLACE_HALO ?= 1 1

# Legalization limits in microns (x y).
export PIN3D_DPL_MAX_DISPLACEMENT ?= 100 100

# Design inputs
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
