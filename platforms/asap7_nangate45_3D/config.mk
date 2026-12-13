# asap7_nangate45_3D  |  Nangate45 bottom and ASAP7 upper, processed libraries
export PROCESS ?= 45

ifneq (,$(filter openroad OpenROAD,$(USE_FLOW)))
  export TECH_LEF ?= $(PLATFORM_DIR)/lef/asap7_nangate45_2A6M10M.lef
  export SET_RC_TCL ?= $(PLATFORM_DIR)/setRC_2A6M10M.tcl
  export MAKE_TRACKS ?= $(PLATFORM_DIR)/openRoad/make_tracks.2A6M10M.tcl
  export RCX_RULES ?= $(PLATFORM_DIR)/asap7_nangate45_2A6M10M.rcx_patterns.rules
  export MAX_ROUTING_LAYER ?= M3_add
else
  export TECH_LEF ?= $(PLATFORM_DIR)/lef/asap7_nangate45_6M10M.lef
  export SET_RC_TCL ?= $(PLATFORM_DIR)/setRC_6M10M.tcl
  export MAKE_TRACKS ?= $(PLATFORM_DIR)/openRoad/make_tracks.6M10M.tcl
  export MAX_ROUTING_LAYER ?= M2_m
  export RCX_RULES ?= $(PLATFORM_DIR)/asap7_nangate45_6M10M.rcx_patterns.rules
endif
export PIN3D_REQUIRE_RCX_LAYER_MATCH ?= 1

# Cadence RC. The bundled technology has no validated QRC file.
export QRC_FILE ?=
export CDS_RC_MODE ?= $(if $(strip $(QRC_FILE)),qrc,lef)

# Standard cells. OpenROAD changes the inactive tier in memory.
export SC_LEF ?= \
  $(PLATFORM_DIR)/lef_bottom/NangateOpenCellLibrary.macro.mod.bottom.processed.lef \
  $(PLATFORM_DIR)/lef_upper/asap7sc7p5t_28_R_1x_220121a.upper.processed.lef
export SC_LIB_BOTTOM ?= \
  $(PLATFORM_DIR)/lib_bottom/NangateOpenCellLibrary_typical.bottom.processed.lib
export SC_LIB_UPPER ?= \
  $(PLATFORM_DIR)/lib_upper/NLDM/asap7sc7p5t_AO_RVT_FF_nldm_211120.upper.processed.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/asap7sc7p5t_INVBUF_RVT_FF_nldm_220122.upper.processed.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/asap7sc7p5t_OA_RVT_FF_nldm_211120.upper.processed.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/asap7sc7p5t_SIMPLE_RVT_FF_nldm_211120.upper.processed.lib \
  $(PLATFORM_DIR)/lib_upper/NLDM/asap7sc7p5t_SEQ_RVT_FF_nldm_220123.upper.processed.lib
export SC_LIB ?= $(SC_LIB_BOTTOM) $(SC_LIB_UPPER)
export LEF_FILES = $(TECH_LEF) $(SC_LEF) $(ADDITIONAL_LEFS)
export LIB_FILES = $(SC_LIB) $(ADDITIONAL_LIBS)
export LIB_DIR ?= $(dir $(SC_LIB))
export LEF_DIR ?= $(dir $(TECH_LEF))

# Innovus selects the first buffer family automatically. The two libraries
# here have different footprints and the active family changes with the die.
export CDS_TIER_FOOTPRINT_FILE ?= $(PLATFORM_DIR)/util/innovus_buffers.footprint
export CDS_BUF_FOOTPRINT_UPPER ?= BUFx2_ASAP7_75t_R_upper
export CDS_INV_FOOTPRINT_UPPER ?= INVxp67_ASAP7_75t_R_upper
export CDS_BUF_FOOTPRINT_BOTTOM ?= BUF_X1_bottom
export CDS_INV_FOOTPRINT_BOTTOM ?= INV_X1_bottom
export CDS_PLACE_MODE_ARGS ?= -place_detail_check_route true

# File-based views for Cadence and legacy targets
export SC_LEF_UPPER_COVER ?= \
  $(PLATFORM_DIR)/lef_bottom/NangateOpenCellLibrary.macro.mod.bottom.processed.lef \
  $(PLATFORM_DIR)/lef_upper/asap7sc7p5t_28_R_1x_220121a.upper.cover.processed.lef
export SC_LEF_BOTTOM_COVER ?= \
  $(PLATFORM_DIR)/lef_bottom/NangateOpenCellLibrary.macro.mod.bottom.cover.processed.lef \
  $(PLATFORM_DIR)/lef_upper/asap7sc7p5t_28_R_1x_220121a.upper.processed.lef

# Synthesis and technology mapping
export RTL_SEARCH_DIRS ?= $(dir $(firstword $(VERILOG_FILES)))
export MAX_UNGROUP_SIZE ?= 10000
export BOTTOM_TIEHI_CELL_AND_PORT ?= LOGIC1_X1_bottom Z
export BOTTOM_TIELO_CELL_AND_PORT ?= LOGIC0_X1_bottom Z
export UPPER_TIEHI_CELL_AND_PORT ?= TIEHIx1_ASAP7_75t_R_upper H
export UPPER_TIELO_CELL_AND_PORT ?= TIELOx1_ASAP7_75t_R_upper L

# Placement sites, IO layers and padding
export PLACE_SITE ?= FreePDK45_38x28_10R_NP_162NW_34O
export BOTTOM_SITE ?= FreePDK45_38x28_10R_NP_162NW_34O
export UPPER_SITE ?= asap7sc7p5t
export IO_PLACER_H_BOTTOM ?= M5
export IO_PLACER_V_BOTTOM ?= M6
export IO_PLACER_H_UPPER ?= M4_m
export IO_PLACER_V_UPPER ?= M3_m
export IO_PLACER_H ?= M4_m
export IO_PLACER_V ?= M3_m
export PLACE_DENSITY ?= 0.60
export CELL_PAD_IN_SITES_GLOBAL_PLACEMENT ?= 0
export CELL_PAD_IN_SITES_DETAIL_PLACEMENT ?= 0

# The standalone 3D detailed placer limits candidate HBT utilization.
export HBT_MAX_CORE_UTILIZATION ?= 0.8

# Power grids and optional tap insertion
export PDN_TCL ?= $(PLATFORM_DIR)/openRoad/pdn/grid_strategy-3D.tcl
export PDN_TCL_BOTTOM ?= $(PLATFORM_DIR)/openRoad/pdn/grid_strategy-3D.bottom.tcl
export PDN_TCL_UPPER ?= $(PLATFORM_DIR)/openRoad/pdn/grid_strategy-3D.upper.tcl
# No bottom tap master in the processed library.
export TAPCELL_TCL ?=

# Cell restrictions and fillers
# The processed Nangate45 library omits the excluded cells and fillers.
export DONT_USE_CELLS_UPPER ?= *x1p*_ASAP7*_upper *xp*_ASAP7*_upper ICG*_upper
export DONT_USE_CELLS_BOTTOM ?=
export DONT_USE_CELLS ?= $(strip $(DONT_USE_CELLS_UPPER) $(DONT_USE_CELLS_BOTTOM))
export DNU_FOR_UPPER ?= $(DONT_USE_CELLS_UPPER) *_bottom
export DNU_FOR_BOTTOM ?= $(DONT_USE_CELLS_BOTTOM) *_upper
export FILL_CELLS_UPPER ?= FILLERxp5_ASAP7_75t_R_upper FILLER_ASAP7_75t_R_upper \
  DECAPx1_ASAP7_75t_R_upper   DECAPx2_ASAP7_75t_R_upper \
  DECAPx4_ASAP7_75t_R_upper   DECAPx6_ASAP7_75t_R_upper \
  DECAPx10_ASAP7_75t_R_upper
export FILL_CELLS_BOTTOM ?=
export FILL_CELLS ?= $(FILL_CELLS_BOTTOM)

# Native 3D CTS root. Standard ord-cts uses CTS_BUF_LIST or auto-selection.
export CTS_LAYER ?= upper
export CTS_BUF_CELL ?= $(if $(filter upper,$(CTS_LAYER)),BUFx4_ASAP7_75t_R_upper,BUF_X4_bottom)

# Routing layers and congestion controls
export MIN_CLK_ROUTING_LAYER ?= M2
export MIN_ROUTING_LAYER ?= M2
export FASTROUTE_TCL ?= $(PLATFORM_DIR)/fastroute.tcl

# Power analysis
export PWR_NETS_VOLTAGES ?= "VDD 0.77"
export GND_NETS_VOLTAGES ?= "VSS 0.0"
export IR_DROP_LAYER ?= M1

# Optional physical verification inputs
export GDS_FILES = $(sort $(wildcard $(PLATFORM_DIR)/gds/*.gds)) $(ADDITIONAL_GDS)
export GDS_ALLOW_EMPTY ?= fakeram.*
