# asap7_3D  |  ASAP7 on both tiers, RVT FF NLDM
export PROCESS ?= 7

# Both routers use the same 1 um bond lattice by default. The two RDL
# layers carry wires and hb_layer is the cut between them.
export ASAP7_HBT_RDL ?= 1
export ASAP7_HBT_RDL_GCELL_SIZE_UM ?= 1.1
export ASAP7_HBT_RDL_RCX_RULES ?= $(PLATFORM_DIR)/asap7_tech_1x_2A6M7M_hbrdl.rcx_patterns.rules
ifneq (,$(filter 1 yes true on,$(strip $(ASAP7_HBT_RDL))))
  export TECH_LEF ?= $(PLATFORM_DIR)/lef/asap7_tech_1x_2A6M7M_hbrdl.lef
  export SET_RC_TCL ?= $(PLATFORM_DIR)/setRC_2A6M7M_hbrdl.tcl
  export MAKE_TRACKS ?= $(PLATFORM_DIR)/openRoad/make_tracks.2A6M7M_hbrdl.tcl
  export RCX_RULES ?= $(ASAP7_HBT_RDL_RCX_RULES)
  export CDS_RDL_LAYERS ?= HBM_B HBM_T
  ifneq (,$(filter openroad OpenROAD,$(USE_FLOW)))
    PLATFORM_GCELL_SIZE_UM := $(ASAP7_HBT_RDL_GCELL_SIZE_UM)
  endif
else
  # Direct-cut comparison with the original 13 routing layers.
  ifneq (,$(filter openroad OpenROAD,$(USE_FLOW)))
    export TECH_LEF ?= $(PLATFORM_DIR)/lef/asap7_tech_1x_2A6M7M.lef
    export SET_RC_TCL ?= $(PLATFORM_DIR)/setRC_2A6M7M.tcl
    export MAKE_TRACKS ?= $(PLATFORM_DIR)/openRoad/make_tracks.2A6M7M.tcl
  else
    export TECH_LEF ?= $(PLATFORM_DIR)/lef/asap7_tech_1x_6M7M.lef
    export SET_RC_TCL ?= $(PLATFORM_DIR)/setRC_6M7M.tcl
    export MAKE_TRACKS ?= $(PLATFORM_DIR)/openRoad/make_tracks.6M7M.tcl
  endif
  export RCX_RULES ?= $(PLATFORM_DIR)/asap7_tech_1x_6M7M.rcx_patterns.rules
endif
export PIN3D_REQUIRE_RCX_LAYER_MATCH ?= 1

# Cadence RC. The bundled technology has no validated QRC file.
export QRC_FILE ?=
export CDS_RC_MODE ?= $(if $(strip $(QRC_FILE)),qrc,lef)

# Standard cells. OpenROAD changes the inactive tier in memory.
export SC_LEF ?= \
  $(PLATFORM_DIR)/lef_bottom/asap7sc7p5t_28_R_1x_220121a.bottom.lef \
  $(PLATFORM_DIR)/lef_upper/asap7sc7p5t_28_R_1x_220121a.upper.lef
export SC_LIB_BOTTOM ?= \
  $(PLATFORM_DIR)/lib_bottom/NLDM/asap7sc7p5t_AO_RVT_FF_nldm_211120.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/asap7sc7p5t_INVBUF_RVT_FF_nldm_220122.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/asap7sc7p5t_OA_RVT_FF_nldm_211120.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/asap7sc7p5t_SIMPLE_RVT_FF_nldm_211120.bottom.lib \
  $(PLATFORM_DIR)/lib_bottom/NLDM/asap7sc7p5t_SEQ_RVT_FF_nldm_220123.bottom.lib
export SC_LIB_UPPER ?= \
  $(PLATFORM_DIR)/lib_upper/NLDM/asap7sc7p5t_AO_RVT_FF_nldm_211120.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/asap7sc7p5t_INVBUF_RVT_FF_nldm_220122.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/asap7sc7p5t_OA_RVT_FF_nldm_211120.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/asap7sc7p5t_SIMPLE_RVT_FF_nldm_211120.upper.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/asap7sc7p5t_SEQ_RVT_FF_nldm_220123.upper.lib
export SC_LIB ?= $(SC_LIB_BOTTOM) $(SC_LIB_UPPER)
export LEF_FILES = $(TECH_LEF) $(SC_LEF) $(ADDITIONAL_LEFS)
export LIB_FILES = $(SC_LIB) $(ADDITIONAL_LIBS)
export LIB_DIR ?= $(dir $(SC_LIB))
export LEF_DIR ?= $(dir $(TECH_LEF))

# File-based views for Cadence and legacy targets
export SC_LEF_UPPER_COVER ?= \
  $(PLATFORM_DIR)/lef_bottom/asap7sc7p5t_28_R_1x_220121a.bottom.lef \
  $(PLATFORM_DIR)/lef_upper/asap7sc7p5t_28_R_1x_220121a.upper.cover.lef
export SC_LEF_BOTTOM_COVER ?= \
  $(PLATFORM_DIR)/lef_bottom/asap7sc7p5t_28_R_1x_220121a.bottom.cover.lef \
  $(PLATFORM_DIR)/lef_upper/asap7sc7p5t_28_R_1x_220121a.upper.lef

# Synthesis and technology mapping
export RTL_SEARCH_DIRS ?= $(dir $(firstword $(VERILOG_FILES)))
export MAX_UNGROUP_SIZE ?= 10000
export BOTTOM_TIEHI_CELL_AND_PORT ?= TIEHIx1_ASAP7_75t_R_bottom H
export BOTTOM_TIELO_CELL_AND_PORT ?= TIELOx1_ASAP7_75t_R_bottom L
export UPPER_TIEHI_CELL_AND_PORT ?= TIEHIx1_ASAP7_75t_R_upper H
export UPPER_TIELO_CELL_AND_PORT ?= TIELOx1_ASAP7_75t_R_upper L
export MIN_BUF_CELL_AND_PORTS ?= BUFx2_ASAP7_75t_R_bottom A Y
export ABC_DRIVER_CELL ?= BUFx2_ASAP7_75t_R_bottom
export ABC_LOAD_IN_FF ?= 3.898
export LATCH_MAP_FILE ?= $(PLATFORM_DIR)/yoSys/cells_latch_R.v
export CLKGATE_MAP_FILE ?= $(PLATFORM_DIR)/yoSys/cells_clkgate_R.v
export ADDER_MAP_FILE ?= $(PLATFORM_DIR)/yoSys/cells_adders_R.v

# Placement sites, IO layers and padding
export PLACE_SITE ?= asap7sc7p5t
export BOTTOM_SITE ?= asap7sc7p5t
export UPPER_SITE ?= asap7sc7p5t
export IO_PLACER_H_BOTTOM ?= M4
export IO_PLACER_V_BOTTOM ?= M3
export IO_PLACER_H_UPPER ?= M4_m
export IO_PLACER_V_UPPER ?= M3_m
export IO_PLACER_H ?= $(IO_PLACER_H_BOTTOM)
export IO_PLACER_V ?= $(IO_PLACER_V_BOTTOM)
export PLACE_DENSITY ?= 0.60
export CELL_PAD_IN_SITES_GLOBAL_PLACEMENT ?= 0
export CELL_PAD_IN_SITES_DETAIL_PLACEMENT ?= 0

# The standalone 3D detailed placer limits candidate HBT utilization.
export HBT_MAX_CORE_UTILIZATION ?= 0.8

# Power grids and optional tap insertion
export PDN_TCL ?= $(PLATFORM_DIR)/openRoad/pdn/grid_strategy-M1-M2-M5-M6.tcl
export PDN_TCL_BOTTOM ?= $(PLATFORM_DIR)/openRoad/pdn/grid_strategy-M1-M2-M5-M6.bottom.tcl
export PDN_TCL_UPPER ?= $(PLATFORM_DIR)/openRoad/pdn/grid_strategy-M1-M2-M5-M6.upper.tcl
export TAPCELL_TCL ?= $(PLATFORM_DIR)/openRoad/tapcell.tcl
export TAP_CELL_NAME ?= TAPCELL_ASAP7_75t_R_bottom
export MACRO_ROWS_HALO_X ?= 2
export MACRO_ROWS_HALO_Y ?= 2

# Cell restrictions and fillers
export DONT_USE_CELLS_UPPER ?= *x1p*_ASAP7*_upper *xp*_ASAP7*_upper SDF*_upper ICG*_upper
export DONT_USE_CELLS_BOTTOM ?= *x1p*_ASAP7*_bottom *xp*_ASAP7*_bottom SDF*_bottom ICG*_bottom
export DONT_USE_CELLS ?= $(DONT_USE_CELLS_UPPER) $(DONT_USE_CELLS_BOTTOM)
export DNU_FOR_UPPER ?= $(DONT_USE_CELLS_UPPER) *_bottom
export DNU_FOR_BOTTOM ?= $(DONT_USE_CELLS_BOTTOM) *_upper
export FILL_CELLS_UPPER ?= FILLERxp5_ASAP7_75t_R_upper FILLER_ASAP7_75t_R_upper \
  DECAPx1_ASAP7_75t_R_upper   DECAPx2_ASAP7_75t_R_upper \
  DECAPx4_ASAP7_75t_R_upper   DECAPx6_ASAP7_75t_R_upper \
  DECAPx10_ASAP7_75t_R_upper
export FILL_CELLS_BOTTOM ?= FILLERxp5_ASAP7_75t_R_bottom FILLER_ASAP7_75t_R_bottom \
  DECAPx1_ASAP7_75t_R_bottom   DECAPx2_ASAP7_75t_R_bottom \
  DECAPx4_ASAP7_75t_R_bottom   DECAPx6_ASAP7_75t_R_bottom \
  DECAPx10_ASAP7_75t_R_bottom
export FILL_CELLS ?= $(FILL_CELLS_BOTTOM)

export PIN3D_PORT_ROOT_MIN_FANOUT ?= 32

# Native 3D CTS root. Standard ord-cts uses CTS_BUF_LIST or auto-selection.
export CTS_BUF_CELL ?= $(if $(filter upper,$(CTS_LAYER)),BUFx8_ASAP7_75t_R_upper,BUFx8_ASAP7_75t_R_bottom)

# Routing layers and congestion controls
export MIN_CLK_ROUTING_LAYER ?= M2
export MIN_ROUTING_LAYER ?= M2
export MAX_ROUTING_LAYER ?= M2_m
export FASTROUTE_TCL ?= $(PLATFORM_DIR)/fastroute.tcl

# Power analysis
export PWR_NETS_VOLTAGES ?= "VDD 0.77"
export GND_NETS_VOLTAGES ?= "VSS 0.0"
export IR_DROP_LAYER ?= M1

# Optional physical verification inputs
export GDS_FILES = $(sort $(wildcard $(PLATFORM_DIR)/gds/*.gds)) $(ADDITIONAL_GDS)
export GDS_ALLOW_EMPTY ?= fakeram.*
export CDL_FILE ?=
