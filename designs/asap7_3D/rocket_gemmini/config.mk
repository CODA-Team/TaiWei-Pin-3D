# 3D implementation from ord-pre through routing.
export DESIGN_NAME = DigitalTop
export DESIGN_NICKNAME = rocket_gemmini
export PLATFORM = asap7_3D

export CORE_UTILIZATION ?= 50
export CORE_ASPECT_RATIO ?= 1.5
export CORE_MARGIN ?= 5
export PLACE_DENSITY_LB_ADDON ?= 0.08
export MACRO_PLACE_HALO ?= 1 1

# Legalization limits in microns (x y).
ifeq ($(origin PIN3D_DPL_MAX_DISPLACEMENT),undefined)
  export PIN3D_DPL_MAX_DISPLACEMENT_UPPER ?= 150 150
  export PIN3D_DPL_MAX_DISPLACEMENT_BOTTOM ?= 100 100
  export PIN3D_CTS_DPL_MAX_DISPLACEMENT ?= 100 100
endif
export PIN3D_CTS_POST_TIMING_DPL_MAX_DISPLACEMENT ?= 150 150
export PIN3D_POST_DESIGN_DPL_MAX_DISPLACEMENT ?= 100 100

# Design inputs
export ADDITIONAL_LEFS = \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_cc_banks_0_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_cc_dir_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_mem_0_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_mem_1_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_mem_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_dcache_data_arrays_0_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_dcache_tag_array_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_icache_data_arrays_0_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_icache_tag_array_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_cc_banks_0_ext.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_cc_dir_ext.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_mem_0_ext.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_mem_1_ext.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_mem_ext.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_dcache_data_arrays_0_ext.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_dcache_tag_array_ext.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_icache_data_arrays_0_ext.upper.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_icache_tag_array_ext.upper.lef
export ADDITIONAL_LIBS = \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/rocket_gemmini/ht_asap7_rocketgemmini_cc_banks_0_ext.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/rocket_gemmini/ht_asap7_rocketgemmini_cc_dir_ext.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/rocket_gemmini/ht_asap7_rocketgemmini_mem_0_ext.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/rocket_gemmini/ht_asap7_rocketgemmini_mem_1_ext.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/rocket_gemmini/ht_asap7_rocketgemmini_mem_ext.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_dcache_data_arrays_0_ext.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_dcache_tag_array_ext.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_icache_data_arrays_0_ext.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_icache_tag_array_ext.bottom.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/rocket_gemmini/ht_asap7_rocketgemmini_cc_banks_0_ext.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/rocket_gemmini/ht_asap7_rocketgemmini_cc_dir_ext.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/rocket_gemmini/ht_asap7_rocketgemmini_mem_0_ext.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/rocket_gemmini/ht_asap7_rocketgemmini_mem_1_ext.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/rocket_gemmini/ht_asap7_rocketgemmini_mem_ext.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_dcache_data_arrays_0_ext.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_dcache_tag_array_ext.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_icache_data_arrays_0_ext.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_icache_tag_array_ext.upper.lib
