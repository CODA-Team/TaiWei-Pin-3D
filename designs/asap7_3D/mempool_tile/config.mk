# 3D implementation from ord-pre through routing.
export DESIGN_NAME = mempool_tile
export DESIGN_NICKNAME = mempool_tile
export PLATFORM = asap7_3D

export CORE_UTILIZATION ?= 50
export CORE_MARGIN ?= 5
export PLACE_DENSITY_LB_ADDON ?= 0.08
export MACRO_PLACE_HALO ?= 1 1

# Legalization limits in microns (x y).
ifeq ($(origin PIN3D_DPL_MAX_DISPLACEMENT),undefined)
  export PIN3D_CTS_DPL_MAX_DISPLACEMENT ?= 40 40
  export PIN3D_CTS_POST_DPL_MAX_DISPLACEMENT ?= 40 40
endif

# Design inputs
export ADDITIONAL_LEFS = \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/mempool_tile/ht_asap7_mempoolgroup_32x256.bottom.lef \
  $(PLATFORM_DIR)/lef_bottom/fakeram_block/mempool_tile/ht_asap7_mempoolgroup_64x64.bottom.lef \
  $(PLATFORM_DIR)/lef_upper/fakeram_block/mempool_tile/ht_asap7_mempoolgroup_32x256.upper.lef \
  $(FLOW_HOME)/designs/asap7_3D/mempool_tile/lef/ht_asap7_mempoolgroup_64x64.upper.lef
export ADDITIONAL_LIBS = \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/mempool_tile/ht_asap7_mempoolgroup_32x256.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/fakeram/mempool_tile/ht_asap7_mempoolgroup_64x64.bottom.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/mempool_tile/ht_asap7_mempoolgroup_32x256.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/fakeram/mempool_tile/ht_asap7_mempoolgroup_64x64.upper.lib
