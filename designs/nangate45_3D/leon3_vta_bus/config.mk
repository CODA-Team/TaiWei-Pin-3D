# 3D implementation from ord-pre through routing.
export DESIGN_NAME = leon3_vta_soc
export DESIGN_NICKNAME = leon3_vta_bus
export PLATFORM = nangate45_3D

export CORE_UTILIZATION ?= 50
export CORE_MARGIN ?= 5
export PLACE_DENSITY_LB_ADDON ?= 0.08
export MACRO_PLACE_HALO ?= 5 5

# Legalization limits in microns (x y).
ifeq ($(origin PIN3D_DPL_MAX_DISPLACEMENT),undefined)
  export PIN3D_CTS_DPL_MAX_DISPLACEMENT ?= 350 350
  export PIN3D_CTS_POST_DPL_MAX_DISPLACEMENT ?= 350 350
endif
export PIN3D_POST_DESIGN_DPL_MAX_DISPLACEMENT ?= 350 350

# Design inputs
export ADDITIONAL_LEFS = \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/leon3_vta_bus/ht45_leon3vtabus_256x16_1r1w.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/leon3_vta_bus/ht45_leon3vtabus_256x16_1rw.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/leon3_vta_bus/ht45_leon3vtabus_mem_0_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/leon3_vta_bus/ht45_leon3vtabus_tensorFile_0_0_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/leon3_vta_bus/ht45_leon3vtabus_tensorFile_0_1_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/leon3_vta_bus/ht45_leon3vtabus_tensorFile_0_2_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/leon3_vta_bus/ht45_leon3vtabus_tensorFile_0_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/leon3_vta_bus/ht45_leon3vtabus_vta_q_512x128.bottom.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/leon3_vta_bus/ht45_leon3vtabus_256x16_1r1w.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/leon3_vta_bus/ht45_leon3vtabus_256x16_1rw.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/leon3_vta_bus/ht45_leon3vtabus_mem_0_ext.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/leon3_vta_bus/ht45_leon3vtabus_tensorFile_0_0_ext.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/leon3_vta_bus/ht45_leon3vtabus_tensorFile_0_1_ext.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/leon3_vta_bus/ht45_leon3vtabus_tensorFile_0_2_ext.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/leon3_vta_bus/ht45_leon3vtabus_tensorFile_0_ext.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/leon3_vta_bus/ht45_leon3vtabus_vta_q_512x128.upper.lef
export ADDITIONAL_LIBS = \
  $(PLATFORM_DIR)/lib_bottom/fakeram/leon3_vta_bus/ht45_leon3vtabus_256x16_1r1w.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/fakeram/leon3_vta_bus/ht45_leon3vtabus_256x16_1rw.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/fakeram/leon3_vta_bus/ht45_leon3vtabus_mem_0_ext.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/fakeram/leon3_vta_bus/ht45_leon3vtabus_tensorFile_0_0_ext.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/fakeram/leon3_vta_bus/ht45_leon3vtabus_tensorFile_0_1_ext.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/fakeram/leon3_vta_bus/ht45_leon3vtabus_tensorFile_0_2_ext.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/fakeram/leon3_vta_bus/ht45_leon3vtabus_tensorFile_0_ext.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/fakeram/leon3_vta_bus/ht45_leon3vtabus_vta_q_512x128.bottom.lib \
  $(PLATFORM_DIR)/lib_upper/fakeram/leon3_vta_bus/ht45_leon3vtabus_256x16_1r1w.upper.lib \
  $(PLATFORM_DIR)/lib_upper/fakeram/leon3_vta_bus/ht45_leon3vtabus_256x16_1rw.upper.lib \
  $(PLATFORM_DIR)/lib_upper/fakeram/leon3_vta_bus/ht45_leon3vtabus_mem_0_ext.upper.lib \
  $(PLATFORM_DIR)/lib_upper/fakeram/leon3_vta_bus/ht45_leon3vtabus_tensorFile_0_0_ext.upper.lib \
  $(PLATFORM_DIR)/lib_upper/fakeram/leon3_vta_bus/ht45_leon3vtabus_tensorFile_0_1_ext.upper.lib \
  $(PLATFORM_DIR)/lib_upper/fakeram/leon3_vta_bus/ht45_leon3vtabus_tensorFile_0_2_ext.upper.lib \
  $(PLATFORM_DIR)/lib_upper/fakeram/leon3_vta_bus/ht45_leon3vtabus_tensorFile_0_ext.upper.lib \
  $(PLATFORM_DIR)/lib_upper/fakeram/leon3_vta_bus/ht45_leon3vtabus_vta_q_512x128.upper.lib
