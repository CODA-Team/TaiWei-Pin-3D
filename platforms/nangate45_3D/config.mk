# nangate45_3D  |  Nangate45 on both tiers, typical
export PROCESS ?= 45

ifneq (,$(filter openroad OpenROAD,$(USE_FLOW)))
  # The tech21 LEF and the tech RCX model both have 19 routing layers.
  export TECH_LEF ?= $(PLATFORM_DIR)/lef/NangateOpenCellLibrary.tech21.lef
  export SET_RC_TCL ?= $(PLATFORM_DIR)/setRC.tech21.tcl
  export MAKE_TRACKS ?= $(PLATFORM_DIR)/make_tracks.tech21.tcl
else
  export TECH_LEF ?= $(PLATFORM_DIR)/lef/NangateOpenCellLibrary.tech.lef
  export SET_RC_TCL ?= $(PLATFORM_DIR)/setRC.tech.tcl
  export MAKE_TRACKS ?= $(PLATFORM_DIR)/make_tracks.tcl
endif
export RCX_RULES ?= $(PLATFORM_DIR)/NangateOpenCellLibrary.tech.rcx_patterns.rules
export PIN3D_REQUIRE_RCX_LAYER_MATCH ?= 1

# Cadence RC. The bundled technology has no validated QRC file.
export QRC_FILE ?=
export CDS_RC_MODE ?= lef
export CDS_FINAL_RC_MODE ?= spef
export CDS_SI_AWARE ?= 1

# The generated upper M1 via enclosure can violate adjacent pin spacing.
# Use the fixed technology vias for Innovus signal routing on this stack.
export CDS_ROUTE_USE_AUTO_VIA ?= 0

# Standard cells. OpenROAD changes the inactive tier in memory.
export SC_LEF ?= \
  $(PLATFORM_DIR)/lef_bottom/NangateOpenCellLibrary.macro.mod.bottom.lef \
  $(PLATFORM_DIR)/lef_upper/NangateOpenCellLibrary.macro.mod.upper.lef
export SC_LIB_BOTTOM ?= \
  $(PLATFORM_DIR)/lib_bottom/NangateOpenCellLibrary_typical.bottom.lib
export SC_LIB_UPPER ?= \
  $(PLATFORM_DIR)/lib_upper/NangateOpenCellLibrary_typical.upper.lib
export SC_LIB ?= $(SC_LIB_BOTTOM) $(SC_LIB_UPPER)
export LEF_FILES = $(TECH_LEF) $(SC_LEF) $(ADDITIONAL_LEFS)
export LIB_FILES = $(SC_LIB) $(ADDITIONAL_LIBS)
export LIB_DIR ?= $(dir $(SC_LIB))
export LEF_DIR ?= $(dir $(TECH_LEF))

# File-based views for Cadence and legacy targets
export SC_LEF_UPPER_COVER ?= \
  $(PLATFORM_DIR)/lef_bottom/NangateOpenCellLibrary.macro.mod.bottom.lef \
  $(PLATFORM_DIR)/lef_upper/NangateOpenCellLibrary.macro.mod.upper.cover.lef
export SC_LEF_BOTTOM_COVER ?= \
  $(PLATFORM_DIR)/lef_bottom/NangateOpenCellLibrary.macro.mod.bottom.cover.lef \
  $(PLATFORM_DIR)/lef_upper/NangateOpenCellLibrary.macro.mod.upper.lef

# Synthesis and technology mapping
export RTL_SEARCH_DIRS ?= $(dir $(firstword $(VERILOG_FILES)))
export MAX_UNGROUP_SIZE ?= 10000
export BOTTOM_TIEHI_CELL_AND_PORT ?= LOGIC1_X1_bottom Z
export BOTTOM_TIELO_CELL_AND_PORT ?= LOGIC0_X1_bottom Z
export UPPER_TIEHI_CELL_AND_PORT ?= LOGIC1_X1_upper Z
export UPPER_TIELO_CELL_AND_PORT ?= LOGIC0_X1_upper Z
export MIN_BUF_CELL_AND_PORTS ?= BUF_X1_bottom A Z
export ABC_DRIVER_CELL ?= BUF_X1_bottom
export ABC_LOAD_IN_FF ?= 3.898
export LATCH_MAP_FILE ?= $(PLATFORM_DIR)/cells_latch.v
export CLKGATE_MAP_FILE ?= $(PLATFORM_DIR)/cells_clkgate.v
export ADDER_MAP_FILE ?= $(PLATFORM_DIR)/cells_adders.v

# Placement sites, IO layers and padding
export PLACE_SITE ?= FreePDK45_38x28_10R_NP_162NW_34O
export BOTTOM_SITE ?= FreePDK45_38x28_10R_NP_162NW_34O
export UPPER_SITE ?= FreePDK45_38x28_10R_NP_162NW_34O
export IO_PLACER_H_BOTTOM ?= M5
export IO_PLACER_V_BOTTOM ?= M6
export IO_PLACER_H_UPPER ?= M5_m
export IO_PLACER_V_UPPER ?= M6_m
export IO_PLACER_H ?= $(IO_PLACER_H_BOTTOM)
export IO_PLACER_V ?= $(IO_PLACER_V_BOTTOM)
export PLACE_DENSITY ?= 0.30
export CELL_PAD_IN_SITES_GLOBAL_PLACEMENT ?= 0
export CELL_PAD_IN_SITES_DETAIL_PLACEMENT ?= 0

# The standalone 3D detailed placer limits candidate HBT utilization.
export HBT_MAX_CORE_UTILIZATION ?= 0.8

# Power grids and optional tap insertion
export PDN_TCL ?= $(PLATFORM_DIR)/grid_strategy-M1-M4-M7.tcl
export PDN_TCL_BOTTOM ?= $(PLATFORM_DIR)/grid_strategy-M1-M4-M7.bottom.tcl
export PDN_TCL_UPPER ?= $(PLATFORM_DIR)/grid_strategy-M1-M4-M7.upper.tcl
export TAPCELL_TCL ?= $(PLATFORM_DIR)/tapcell.tcl
export TAP_CELL_NAME ?= TAPCELL_X1_bottom

# Cell restrictions and fillers
export DONT_USE_CELLS_UPPER ?= TAPCELL_X1_upper  FILLCELL_X1_upper  AOI211_X1_upper  OAI211_X1_upper
export DONT_USE_CELLS_BOTTOM ?= TAPCELL_X1_bottom FILLCELL_X1_bottom AOI211_X1_bottom OAI211_X1_bottom
export DONT_USE_CELLS ?= $(DONT_USE_CELLS_UPPER) $(DONT_USE_CELLS_BOTTOM)
export DNU_FOR_UPPER ?= $(DONT_USE_CELLS_UPPER) *_bottom
export DNU_FOR_BOTTOM ?= $(DONT_USE_CELLS_BOTTOM) *_upper
export FILL_CELLS_UPPER ?= FILLCELL_X1_upper  FILLCELL_X2_upper  FILLCELL_X4_upper \
  FILLCELL_X8_upper  FILLCELL_X16_upper  FILLCELL_X32_upper
export FILL_CELLS_BOTTOM ?= FILLCELL_X1_bottom FILLCELL_X2_bottom FILLCELL_X4_bottom \
  FILLCELL_X8_bottom FILLCELL_X16_bottom FILLCELL_X32_bottom
export FILL_CELLS ?= $(FILL_CELLS_BOTTOM)

export PIN3D_PORT_ROOT_MIN_FANOUT ?= 32

# Native 3D CTS root. Standard ord-cts uses CTS_BUF_LIST or auto-selection.
export CTS_BUF_CELL ?= $(if $(filter upper,$(CTS_LAYER)),BUF_X4_upper,BUF_X4_bottom)

# Routing layers and congestion controls
export MIN_CLK_ROUTING_LAYER ?= M2
export MIN_ROUTING_LAYER ?= M2
export MAX_ROUTING_LAYER ?= M2_m
# Restore M1_m pin access after reloading the global routing database.
export PIN3D_GRT_RELOAD_MAX_ROUTING_LAYER ?= M1_m
export FASTROUTE_TCL ?= $(PLATFORM_DIR)/fastroute.tcl

# Power analysis
export PWR_NETS_VOLTAGES ?= "VDD 1.1"
export GND_NETS_VOLTAGES ?= "VSS 0.0"
export IR_DROP_LAYER ?= M1

# Optional physical verification inputs
export GDS_FILES = $(sort $(wildcard $(PLATFORM_DIR)/gds/*.gds)) $(ADDITIONAL_GDS)
export GDS_ALLOW_EMPTY ?= fakeram.*
export CDL_FILE ?= $(PLATFORM_DIR)/cdl/NangateOpenCellLibrary.cdl
