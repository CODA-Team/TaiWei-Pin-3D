export DESIGN_NAME = DigitalTop
export DESIGN_NICKNAME = rocket_gemmini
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
export ADDITIONAL_LEFS_UPPER_COVER = \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_cc_banks_0_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_cc_dir_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_mem_0_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_mem_1_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_mem_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_dcache_data_arrays_0_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_dcache_tag_array_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_icache_data_arrays_0_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_icache_tag_array_ext.bottom.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_cover/rocket_gemmini/ht_asap7_rocketgemmini_cc_banks_0_ext.upper.cover.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_cover/rocket_gemmini/ht_asap7_rocketgemmini_cc_dir_ext.upper.cover.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_cover/rocket_gemmini/ht_asap7_rocketgemmini_mem_0_ext.upper.cover.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_cover/rocket_gemmini/ht_asap7_rocketgemmini_mem_1_ext.upper.cover.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_cover/rocket_gemmini/ht_asap7_rocketgemmini_mem_ext.upper.cover.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_cover/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_dcache_data_arrays_0_ext.upper.cover.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_cover/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_dcache_tag_array_ext.upper.cover.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_cover/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_icache_data_arrays_0_ext.upper.cover.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_cover/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_icache_tag_array_ext.upper.cover.lef
export ADDITIONAL_LEFS_BOTTOM_COVER = \
  $(PLATFORM_DIR)/lef_bottom/fakeram_cover/rocket_gemmini/ht_asap7_rocketgemmini_cc_banks_0_ext.bottom.cover.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_cover/rocket_gemmini/ht_asap7_rocketgemmini_cc_dir_ext.bottom.cover.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_cover/rocket_gemmini/ht_asap7_rocketgemmini_mem_0_ext.bottom.cover.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_cover/rocket_gemmini/ht_asap7_rocketgemmini_mem_1_ext.bottom.cover.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_cover/rocket_gemmini/ht_asap7_rocketgemmini_mem_ext.bottom.cover.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_cover/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_dcache_data_arrays_0_ext.bottom.cover.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_cover/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_dcache_tag_array_ext.bottom.cover.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_cover/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_icache_data_arrays_0_ext.bottom.cover.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_cover/rocket_gemmini/ht_asap7_rocketgemmini_rockettile_icache_tag_array_ext.bottom.cover.lef \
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

export MACRO_PLACE_HALO = 1 1
export MACRO_PLACE_HALO_UPPER = 1 1
export MACRO_PLACE_HALO_BOTTOM = 1 1

export CORE_UTILIZATION = 50
export CORE_ASPECT_RATIO = 1.5
export CORE_MARGIN = 5
export PLACE_DENSITY_LB_ADDON = 0.08
export TNS_END_PERCENT = 100
export DETAILED_ROUTE_END_ITERATION = 20
export GLOBAL_ROUTE_ARGS = -verbose -congestion_iterations 30

# Stage-specific legalization budgets in microns; retain explicit caller overrides.
ifeq ($(origin PIN3D_DPL_MAX_DISPLACEMENT),undefined)
ord-legalize-upper: private export PIN3D_DPL_MAX_DISPLACEMENT := 150 150
ord-legalize-bottom ord-cts: private export PIN3D_DPL_MAX_DISPLACEMENT := 100 100
endif
ifeq ($(origin PIN3D_CTS_POST_TIMING_DPL_MAX_DISPLACEMENT),undefined)
ord-cts-post: private export PIN3D_CTS_POST_TIMING_DPL_MAX_DISPLACEMENT := 150 150
endif
ifeq ($(origin PIN3D_POST_DESIGN_DPL_MAX_DISPLACEMENT),undefined)
ord-route: private export PIN3D_POST_DESIGN_DPL_MAX_DISPLACEMENT := 100 100
endif

export NUM_CORES ?= 32
