# 3D implementation from ord-pre through routing.
export DESIGN_NAME = black_parrot
export DESIGN_NICKNAME = blackparrot_2
export PLATFORM = asap7_3D

export CORE_UTILIZATION ?= 50
export CORE_MARGIN ?= 5
export PLACE_DENSITY_LB_ADDON ?= 0.08
export MACRO_PLACE_HALO ?= 1 1

# Design inputs
export ADDITIONAL_LEFS = \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/blackparrot_2/ht_asap7_blackparrot_256x95.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/blackparrot_2/ht_asap7_blackparrot_512x64.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/blackparrot_2/ht_asap7_blackparrot_64x15.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/blackparrot_2/ht_asap7_blackparrot_64x7.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/blackparrot_2/ht_asap7_blackparrot_64x96.bottom.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/blackparrot_2/ht_asap7_blackparrot_256x95.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/blackparrot_2/ht_asap7_blackparrot_512x64.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/blackparrot_2/ht_asap7_blackparrot_64x15.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/blackparrot_2/ht_asap7_blackparrot_64x7.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/blackparrot_2/ht_asap7_blackparrot_64x96.upper.lef
export ADDITIONAL_LIBS = \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/blackparrot_2/ht_asap7_blackparrot_256x95.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/blackparrot_2/ht_asap7_blackparrot_512x64.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/blackparrot_2/ht_asap7_blackparrot_64x15.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/blackparrot_2/ht_asap7_blackparrot_64x7.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/blackparrot_2/ht_asap7_blackparrot_64x96.bottom.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/blackparrot_2/ht_asap7_blackparrot_256x95.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/blackparrot_2/ht_asap7_blackparrot_512x64.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/blackparrot_2/ht_asap7_blackparrot_64x15.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/blackparrot_2/ht_asap7_blackparrot_64x7.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/blackparrot_2/ht_asap7_blackparrot_64x96.upper.lib
