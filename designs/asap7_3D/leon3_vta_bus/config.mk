# 3D implementation from ord-pre through routing.
export DESIGN_NAME = leon3_vta_soc
export DESIGN_NICKNAME = leon3_vta_bus
export PLATFORM = asap7_3D

export CORE_UTILIZATION ?= 50
export CORE_MARGIN ?= 5
export PLACE_DENSITY_LB_ADDON ?= 0.08
export MACRO_PLACE_HALO ?= 1 1

# Legalization limits in microns (x y).
export PIN3D_DPL_MAX_DISPLACEMENT ?= 100 100

# Design inputs
export ADDITIONAL_LEFS = \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/leon3_vta_bus/ht_asap7_leon3vtabus_256x16_1r1w.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/leon3_vta_bus/ht_asap7_leon3vtabus_256x16_1rw.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/leon3_vta_bus/ht_asap7_leon3vtabus_mem_0_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_0_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_1_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_2_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/leon3_vta_bus/ht_asap7_leon3vtabus_vta_q_512x128.bottom.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/leon3_vta_bus/ht_asap7_leon3vtabus_256x16_1r1w.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/leon3_vta_bus/ht_asap7_leon3vtabus_256x16_1rw.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/leon3_vta_bus/ht_asap7_leon3vtabus_mem_0_ext.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_0_ext.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_1_ext.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_2_ext.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_ext.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/leon3_vta_bus/ht_asap7_leon3vtabus_vta_q_512x128.upper.lef
export ADDITIONAL_LIBS = \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_256x16_1r1w.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_256x16_1rw.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_mem_0_ext.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_0_ext.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_1_ext.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_2_ext.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_ext.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_vta_q_512x128.bottom.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_256x16_1r1w.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_256x16_1rw.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_mem_0_ext.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_0_ext.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_1_ext.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_2_ext.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_ext.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_vta_q_512x128.upper.lib
