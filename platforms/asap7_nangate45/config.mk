# asap7_nangate45  |  Nangate45 processed library for heterogeneous partitioning
export PROCESS ?= 45

# Technology and wire RC
export TECH_LEF ?= $(PLATFORM_DIR)/lef/NangateOpenCellLibrary.tech.lef
export SET_RC_TCL ?= $(PLATFORM_DIR)/setRC.tcl
export MAKE_TRACKS ?= $(PLATFORM_DIR)/make_tracks.tcl
# Supply a matching extraction model for standalone 2D RCX.
export RCX_RULES ?=

# Cadence RC. The bundled technology has no validated QRC file.
export QRC_FILE ?=
export CDS_RC_MODE ?= $(if $(strip $(QRC_FILE)),qrc,lef)

# Standard cells and design macros
export LIB_DIR ?= $(PLATFORM_DIR)/lib
export LEF_DIR ?= $(dir $(TECH_LEF))
export SC_LEF ?= $(PLATFORM_DIR)/lef/NangateOpenCellLibrary.macro.mod.processed.lef
export LEF_FILES ?= $(TECH_LEF) $(SC_LEF) $(ADDITIONAL_LEFS)
export LIB_FILES ?= $(PLATFORM_DIR)/lib/NangateOpenCellLibrary_typical.processed.lib $(ADDITIONAL_LIBS)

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
export SYN3D_DONT_USE_CELLS_UPPER ?= *x1p*_ASAP7*_upper *xp*_ASAP7*_upper SDF*_upper ICG*_upper
export SYN3D_DONT_USE_CELLS_BOTTOM ?= TAPCELL_X1_bottom FILLCELL_X1_bottom AOI211_X1_bottom OAI211_X1_bottom
export SYN3D_DNU_FOR_UPPER ?= $(SYN3D_DONT_USE_CELLS_UPPER) *_bottom
export SYN3D_DNU_FOR_BOTTOM ?= $(SYN3D_DONT_USE_CELLS_BOTTOM) *_upper
export SYN3D_GENUS_DONT_USE_EXCEPTIONS_UPPER ?= HAxp5_ASAP7_75t_R_upper ICGx1_ASAP7_75t_R_upper

# Placement sites, IO layers and padding
export PLACE_SITE ?= FreePDK45_38x28_10R_NP_162NW_34O
export IO_PLACER_H ?= M5
export IO_PLACER_V ?= M6
export PLACE_DENSITY ?= 0.30
export CELL_PAD_IN_SITES_GLOBAL_PLACEMENT ?= 0
export CELL_PAD_IN_SITES_DETAIL_PLACEMENT ?= 0
export MACRO_PLACE_HALO ?= 0.5 0.5
export MACRO_PLACE_CHANNEL ?= 0.5 0.5

# The processed library has no tap masters. Standalone 2D uses cut_rows.
export TAPCELL_TCL ?=
export PDN_TCL ?= $(PLATFORM_DIR)/../nangate45/grid_strategy-M1-M4-M7.tcl

# Cell restrictions and fillers
# The processed Nangate45 library omits the excluded cells and fillers.
export DONT_USE_CELLS ?=
export FILL_CELLS ?=

# Standalone 2D clock buffers
export CTS_BUF_CELL ?= BUF_X4

# Routing layers and congestion controls
export MIN_ROUTING_LAYER ?= M2
export MAX_ROUTING_LAYER ?= M10
# Reuse only the Nangate45 layer adjustments. Keep the processed LEF and tracks.
export FASTROUTE_TCL ?= $(PLATFORM_DIR)/../nangate45/fastroute.tcl
# Keep the standalone 2D router defaults.
export GLOBAL_ROUTE_ARGS ?=

# Power analysis
export PWR_NETS_VOLTAGES ?= "VDD 1.1"
export GND_NETS_VOLTAGES ?= "VSS 0.0"
export IR_DROP_LAYER ?= M1

# Optional physical verification inputs
export GDS_FILES = $(sort $(wildcard $(PLATFORM_DIR)/gds/*.gds)) $(ADDITIONAL_GDS)
export GDS_ALLOW_EMPTY ?= fakeram.*
