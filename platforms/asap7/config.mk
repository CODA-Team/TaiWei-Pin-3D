# asap7  |  ASAP7 RVT, FF NLDM
export PROCESS ?= 7

# Technology and wire RC
export TECH_LEF ?= $(PLATFORM_DIR)/lef/asap7_tech_1x_201209.lef
export SET_RC_TCL ?= $(PLATFORM_DIR)/setRC.tcl
export MAKE_TRACKS ?= $(PLATFORM_DIR)/openRoad/make_tracks.tcl
# Supply a matching extraction model for standalone 2D RCX.
export RCX_RULES ?=

# Cadence RC
export QRC_FILE ?= $(PLATFORM_DIR)/qrc/ASAP7.tch

# Standard cells and design macros
export LIB_DIR ?= $(PLATFORM_DIR)/lib/NLDM
export LEF_DIR ?= $(dir $(TECH_LEF))
export SC_LEF ?= $(PLATFORM_DIR)/lef/asap7sc7p5t_28_R_1x_220121a.lef
export LEF_FILES ?= $(TECH_LEF) $(SC_LEF) $(ADDITIONAL_LEFS)
export LIB_FILES ?= \
  $(LIB_DIR)/asap7sc7p5t_AO_RVT_FF_nldm_211120.lib \
  $(LIB_DIR)/asap7sc7p5t_INVBUF_RVT_FF_nldm_220122.lib \
  $(LIB_DIR)/asap7sc7p5t_OA_RVT_FF_nldm_211120.lib \
  $(LIB_DIR)/asap7sc7p5t_SIMPLE_RVT_FF_nldm_211120.lib \
  $(LIB_DIR)/asap7sc7p5t_SEQ_RVT_FF_nldm_220123.lib \
  $(ADDITIONAL_LIBS)

# Synthesis and technology mapping
export RTL_SEARCH_DIRS ?= $(dir $(firstword $(VERILOG_FILES)))
export MAX_UNGROUP_SIZE ?= 10000
export TIEHI_CELL_AND_PORT ?= TIEHIx1_ASAP7_75t_R H
export TIELO_CELL_AND_PORT ?= TIELOx1_ASAP7_75t_R L
export MIN_BUF_CELL_AND_PORTS ?= BUFx2_ASAP7_75t_R A Y
export ABC_DRIVER_CELL ?= BUFx2_ASAP7_75t_R
export ABC_LOAD_IN_FF ?= 3.898
export LATCH_MAP_FILE ?= $(PLATFORM_DIR)/yoSys/cells_latch_R.v
export CLKGATE_MAP_FILE ?= $(PLATFORM_DIR)/yoSys/cells_clkgate_R.v
export ADDER_MAP_FILE ?= $(PLATFORM_DIR)/yoSys/cells_adders_R.v

# Per-tier synthesis uses separately mapped libraries.
export GENUS_DONT_USE_EXCEPTIONS ?= HAxp5_ASAP7_75t_R ICGx1_ASAP7_75t_R
export SYN3D_DONT_USE_CELLS_UPPER ?= *x1p*_ASAP7*_upper *xp*_ASAP7*_upper SDF*_upper ICG*_upper
export SYN3D_DONT_USE_CELLS_BOTTOM ?= *x1p*_ASAP7*_bottom *xp*_ASAP7*_bottom SDF*_bottom ICG*_bottom
export SYN3D_DNU_FOR_UPPER ?= $(SYN3D_DONT_USE_CELLS_UPPER) *_bottom
export SYN3D_DNU_FOR_BOTTOM ?= $(SYN3D_DONT_USE_CELLS_BOTTOM) *_upper
export SYN3D_GENUS_DONT_USE_EXCEPTIONS_UPPER ?= HAxp5_ASAP7_75t_R_upper ICGx1_ASAP7_75t_R_upper
export SYN3D_GENUS_DONT_USE_EXCEPTIONS_BOTTOM ?= HAxp5_ASAP7_75t_R_bottom ICGx1_ASAP7_75t_R_bottom

# Placement sites, IO layers and padding
export PLACE_SITE ?= asap7sc7p5t
export IO_PLACER_H ?= M4
export IO_PLACER_V ?= M5
export PLACE_DENSITY ?= 0.60
export CELL_PAD_IN_SITES_GLOBAL_PLACEMENT ?= 0
export CELL_PAD_IN_SITES_DETAIL_PLACEMENT ?= 0
export MACRO_PLACE_HALO ?= 10 10
export MACRO_ROWS_HALO_X ?= 2
export MACRO_ROWS_HALO_Y ?= 2

# Power grids and optional tap insertion
export PDN_TCL ?= $(PLATFORM_DIR)/openRoad/pdn/grid_strategy-M1-M2-M5-M6.tcl
export TAPCELL_TCL ?= $(PLATFORM_DIR)/openRoad/tapcell.tcl
export TAP_CELL_NAME ?= TAPCELL_ASAP7_75t_R

# Cell restrictions and fillers
export DONT_USE_CELLS ?= *x1p*_ASAP7* *xp*_ASAP7* SDF* ICG*
export FILL_CELLS ?= \
  FILLERxp5_ASAP7_75t_R \
  FILLER_ASAP7_75t_R \
  DECAPx1_ASAP7_75t_R \
  DECAPx2_ASAP7_75t_R \
  DECAPx4_ASAP7_75t_R \
  DECAPx6_ASAP7_75t_R \
  DECAPx10_ASAP7_75t_R

# Standalone 2D clock buffers
export CTS_BUF_CELL ?= BUFx8_ASAP7_75t_R

# Routing layers and congestion controls
export MIN_CLK_ROUTING_LAYER ?= M2
export MIN_ROUTING_LAYER ?= M2
export MAX_ROUTING_LAYER ?= M7
export FASTROUTE_TCL ?= $(PLATFORM_DIR)/fastroute.tcl

# Power analysis
export PWR_NETS_VOLTAGES ?= "VDD 0.77"
export GND_NETS_VOLTAGES ?= "VSS 0.0"
export IR_DROP_LAYER ?= M1

# Optional physical verification inputs
export GDS_FILES = $(wildcard $(PLATFORM_DIR)/gds/asap7sc7p5t_28_R_220121a.gds) $(ADDITIONAL_GDS)
export GDS_ALLOW_EMPTY ?= fakeram.*
export KLAYOUT_TECH_FILE ?= $(PLATFORM_DIR)/KLayout/asap7.lyt
export KLAYOUT_DRC_FILE ?= $(PLATFORM_DIR)/drc/asap7.lydrc
export CDL_FILE ?=

# Optional multibit flop libraries
ifeq ($(CLUSTER_FLOPS),1)
  export ADDITIONAL_LIBS        += \
    $(LIB_DIR)/asap7sc7p5t_DFFHQNH2V2X_RVT_TT_nldm_FAKE.lib \
    $(LIB_DIR)/asap7sc7p5t_DFFHQNV2X_RVT_TT_nldm_FAKE.lib
  export ADDITIONAL_LEFS        += \
    $(PLATFORM_DIR)/lef/asap7sc7p5t_DFFHQNH2V2X.lef \
    $(PLATFORM_DIR)/lef/asap7sc7p5t_DFFHQNV2X.lef
  export ADDITIONAL_SITES       += asap7sc7p5t_pg
  export GDS_ALLOW_EMPTY        += DFFHQN[VH][24].*
endif
