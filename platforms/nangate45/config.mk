# nangate45  |  Nangate45, typical
export PROCESS ?= 45

# Technology and wire RC
export TECH_LEF ?= $(PLATFORM_DIR)/lef/NangateOpenCellLibrary.tech.lef
# Match the destination stack during physical synthesis for 3D runs.
ifeq ($(USE_FLOW)/$(WORK_PLATFORM),openroad/nangate45_3D)
  ifneq (,$(filter ord-show-config ord-floorplan ord-io ord-2d-opt ord-preplace ord-tier-partition ord-test-partition ord-3d-flow-2dpart,$(MAKECMDGOALS)))
    export SET_RC_TCL ?= $(PLATFORM_DIR)/stack_rc.tcl
  endif
endif
export SET_RC_TCL ?= $(PLATFORM_DIR)/setRC.tcl
export MAKE_TRACKS ?= $(PLATFORM_DIR)/make_tracks.tcl
export RCX_RULES ?= $(PLATFORM_DIR)/rcx_patterns.rules

# Cadence RC
export QRC_FILE ?= $(PLATFORM_DIR)/qrc/NG45.tch

# Standard cells and design macros
export LIB_DIR ?= $(PLATFORM_DIR)/lib
export LEF_DIR ?= $(dir $(TECH_LEF))
export SC_LEF ?= $(PLATFORM_DIR)/lef/NangateOpenCellLibrary.macro.mod.lef
export LEF_FILES ?= $(TECH_LEF) $(SC_LEF) $(ADDITIONAL_LEFS)
export LIB_FILES ?= $(PLATFORM_DIR)/lib/NangateOpenCellLibrary_typical.lib $(ADDITIONAL_LIBS)

# Synthesis and technology mapping
export RTL_SEARCH_DIRS ?= $(dir $(firstword $(VERILOG_FILES)))
export MAX_UNGROUP_SIZE ?= 10000
export TIEHI_CELL_AND_PORT ?= LOGIC1_X1 Z
export TIELO_CELL_AND_PORT ?= LOGIC0_X1 Z
export MIN_BUF_CELL_AND_PORTS ?= BUF_X1 A Z
export ABC_DRIVER_CELL ?= BUF_X1
export ABC_LOAD_IN_FF ?= 3.898
export LATCH_MAP_FILE ?= $(PLATFORM_DIR)/cells_latch.v
export CLKGATE_MAP_FILE ?= $(PLATFORM_DIR)/cells_clkgate.v
export ADDER_MAP_FILE ?= $(PLATFORM_DIR)/cells_adders.v

# Per-tier synthesis uses separately mapped libraries.
export SYN3D_DONT_USE_CELLS_UPPER ?= TAPCELL_X1_upper FILLCELL_X1_upper AOI211_X1_upper OAI211_X1_upper
export SYN3D_DONT_USE_CELLS_BOTTOM ?= TAPCELL_X1_bottom FILLCELL_X1_bottom AOI211_X1_bottom OAI211_X1_bottom
export SYN3D_DNU_FOR_UPPER ?= $(SYN3D_DONT_USE_CELLS_UPPER) *_bottom
export SYN3D_DNU_FOR_BOTTOM ?= $(SYN3D_DONT_USE_CELLS_BOTTOM) *_upper

# Placement sites, IO layers and padding
export PLACE_SITE ?= FreePDK45_38x28_10R_NP_162NW_34O
export IO_PLACER_H ?= M5
export IO_PLACER_V ?= M6
export PLACE_DENSITY ?= 0.30
export CELL_PAD_IN_SITES_GLOBAL_PLACEMENT ?= 0
export CELL_PAD_IN_SITES_DETAIL_PLACEMENT ?= 0
export MACRO_PLACE_HALO ?= 10 10

# Power grids and optional tap insertion
export PDN_TCL ?= $(PLATFORM_DIR)/grid_strategy-M1-M4-M7.tcl
export TAPCELL_TCL ?= $(PLATFORM_DIR)/tapcell.tcl

# Cell restrictions and fillers
export DONT_USE_CELLS ?= TAPCELL_X1 FILLCELL_X1 AOI211_X1 OAI211_X1
export FILL_CELLS ?= FILLCELL_X1 FILLCELL_X2 FILLCELL_X4 FILLCELL_X8 FILLCELL_X16 FILLCELL_X32

# Standalone 2D clock buffers
export CTS_BUF_CELL ?= BUF_X4

# Routing layers and congestion controls
export MIN_ROUTING_LAYER ?= M2
export MAX_ROUTING_LAYER ?= M10
export FASTROUTE_TCL ?= $(PLATFORM_DIR)/fastroute.tcl

# Power analysis
export PWR_NETS_VOLTAGES ?= "VDD 1.1"
export GND_NETS_VOLTAGES ?= "VSS 0.0"
export IR_DROP_LAYER ?= M1

# Optional physical verification inputs
export GDS_FILES = $(sort $(wildcard $(PLATFORM_DIR)/gds/*.gds)) $(ADDITIONAL_GDS)
export GDS_ALLOW_EMPTY ?= fakeram.*
export KLAYOUT_TECH_FILE ?= $(PLATFORM_DIR)/FreePDK45.lyt
export KLAYOUT_DRC_FILE ?= $(PLATFORM_DIR)/drc/FreePDK45.lydrc
export CDL_FILE ?= $(PLATFORM_DIR)/cdl/NangateOpenCellLibrary.cdl
export TEMPLATE_PGA_CFG ?= $(PLATFORM_DIR)/template_pga.cfg
