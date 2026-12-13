# 3D implementation from ord-pre through routing.
export DESIGN_NAME = bsg_chip
export DESIGN_NICKNAME = bp_quad
export PLATFORM = nangate45_3D

export CORE_UTILIZATION ?= 45
export CORE_MARGIN ?= 5
export PLACE_DENSITY_LB_ADDON ?= 0.08
export MACRO_PLACE_HALO ?= 5 5

# Legalization limits in microns (x y).
export PIN3D_POST_DESIGN_DPL_MAX_DISPLACEMENT ?= 350 350

# Design inputs
export CLOCK_PORT = p_bsg_tag_clk_i p_clk_A_i p_clk_B_i p_clk_C_i \
                    p_ci_clk_i p_ci2_tkn_i p_co_clk_i p_co2_tkn_i
export ADDITIONAL_LEFS = $(PLATFORM_DIR)/lef_bottom/fakeram_block/fakeram45_128x116.bottom.lef \
                         $(PLATFORM_DIR)/lef_bottom/fakeram_block/fakeram45_256x48.bottom.lef \
                         $(PLATFORM_DIR)/lef_bottom/fakeram_block/fakeram45_32x32.bottom.lef \
                         $(PLATFORM_DIR)/lef_bottom/fakeram_block/fakeram45_512x64.bottom.lef \
                         $(PLATFORM_DIR)/lef_bottom/fakeram_block/fakeram45_64x124.bottom.lef \
                         $(PLATFORM_DIR)/lef_bottom/fakeram_block/fakeram45_64x62.bottom.lef \
                         $(PLATFORM_DIR)/lef_upper/fakeram_block/fakeram45_128x116.upper.lef \
                         $(PLATFORM_DIR)/lef_upper/fakeram_block/fakeram45_256x48.upper.lef \
                         $(PLATFORM_DIR)/lef_upper/fakeram_block/fakeram45_32x32.upper.lef \
                         $(PLATFORM_DIR)/lef_upper/fakeram_block/fakeram45_512x64.upper.lef \
                         $(PLATFORM_DIR)/lef_upper/fakeram_block/fakeram45_64x124.upper.lef \
                         $(PLATFORM_DIR)/lef_upper/fakeram_block/fakeram45_64x62.upper.lef
export ADDITIONAL_LIBS = $(PLATFORM_DIR)/lib_bottom/fakeram/fakeram45_128x116.bottom.lib \
                         $(PLATFORM_DIR)/lib_bottom/fakeram/fakeram45_256x48.bottom.lib \
                         $(PLATFORM_DIR)/lib_bottom/fakeram/fakeram45_32x32.bottom.lib \
                         $(PLATFORM_DIR)/lib_bottom/fakeram/fakeram45_512x64.bottom.lib \
                         $(PLATFORM_DIR)/lib_bottom/fakeram/fakeram45_64x124.bottom.lib \
                         $(PLATFORM_DIR)/lib_bottom/fakeram/fakeram45_64x62.bottom.lib \
                         $(PLATFORM_DIR)/lib_upper/fakeram/fakeram45_128x116.upper.lib \
                         $(PLATFORM_DIR)/lib_upper/fakeram/fakeram45_256x48.upper.lib \
                         $(PLATFORM_DIR)/lib_upper/fakeram/fakeram45_32x32.upper.lib \
                         $(PLATFORM_DIR)/lib_upper/fakeram/fakeram45_512x64.upper.lib \
                         $(PLATFORM_DIR)/lib_upper/fakeram/fakeram45_64x124.upper.lib \
                         $(PLATFORM_DIR)/lib_upper/fakeram/fakeram45_64x62.upper.lib
