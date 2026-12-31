# =========================================
# Unified Pin3D Flow Makefile (ord-* / cds-* / external-*)
# - All targets are .PHONY and non-file, supports FLOW_VARIANT=hybrid
# - Logs are always written to a temporary file first, then atomically moved
#   to the final log path to avoid unbounded append growth
# =========================================

-include settings.mk

# ---------------- Common paths ----------------
export FLOW_HOME     ?= $(shell pwd)
export DESIGN_HOME   ?= $(FLOW_HOME)/designs
export PLATFORM_HOME ?= $(FLOW_HOME)/platforms
export WORK_HOME     ?= .

# Script directories
export OPENROAD_SCRIPTS_DIR ?= $(FLOW_HOME)/scripts_openroad
export CADENCE_SCRIPTS_DIR  ?= $(FLOW_HOME)/scripts_cadence
export SCRIPTS_3DSYN_DIR    ?= $(FLOW_HOME)/scripts_3dsyn
export SCRIPTS_3DCTS_DIR    ?= $(FLOW_HOME)/scripts_3dcts
export SCRIPTS_3DDP_DIR     ?= $(FLOW_HOME)/scripts_3ddp
export SCRIPTS_3DROUTE_DIR  ?= $(FLOW_HOME)/scripts_3droute
export UTILS_DIR            ?= $(FLOW_HOME)/util

# ---------------- Configuration precedence ----------------
# Use export NAME ?= value for tuning. Command line > environment > design >
# platform > common defaults. Keep identity and input paths in the design.
# Require an explicit destination before FLOW_VARIANT can default to base.
external_goals := $(filter external-%,$(MAKECMDGOALS))
ifneq (,$(external_goals))
  $(foreach key,DESIGN_CONFIG SOURCE_VARIANT FLOW_VARIANT EXTERNAL_TOOL,\
    $(if $(strip $($(key))),,$(error Set $(key) for $(external_goals). See DOC/stage_exchange.md)))
endif

ifneq (,$(filter ord-% external-%,$(MAKECMDGOALS)))
  ifneq (,$(filter cds-%,$(MAKECMDGOALS)))
    ifeq (,$(strip $(USE_FLOW)))
      $(error Set USE_FLOW explicitly for a mix of ord-* and cds-* targets)
    endif
  endif
  export USE_FLOW ?= openroad
else ifneq (,$(filter cds-%,$(MAKECMDGOALS)))
  export USE_FLOW ?= cadence
endif

ifneq (,$(filter ord-show-config cds-show-config,$(MAKECMDGOALS)))
  ifeq (,$(strip $(DESIGN_CONFIG)))
    $(error Set DESIGN_CONFIG=designs/<platform>/<case>/config.mk or config2d.mk)
  endif
  config_before_design := $(.VARIABLES)
endif

# Joint GR has its own repair pass. Set the default before designs such as
# GCD opt out of native incremental repair. Explicit caller settings win.
f3dgr_selected = $(filter f3dgr ord-check-f3dgr ord-f3dgr-guides ord-route-f3dgr,$(ROUTE_BACKEND) $(MAKECMDGOALS))
ifneq (,$(f3dgr_selected))
  ifeq ($(strip $(SKIP_INCREMENTAL_REPAIR)),)
    export SKIP_GRT_REPAIR ?= 0
  endif
endif

include $(DESIGN_CONFIG)

ifneq (,$(filter ord-show-config cds-show-config,$(MAKECMDGOALS)))
  # Automatic variables include %D and %F. Treat their names literally,
  # otherwise filter-out also drops settings like TECH_LEF and PAR_BAL_REF.
  export CONFIG_DESIGN_KEYS := $(filter-out $(subst %,\%,$(config_before_design)),$(.VARIABLES))
endif

# Explicit legacy experiments may replace a case default. Leave the canonical
# switch empty for Tcl to parse the legacy boolean. A caller's SKIP_GRT_REPAIR
# always wins. Keep the native 3D-CTS override local to its route target.
export CTS3D_SKIP_INCREMENTAL_REPAIR ?= $(SKIP_INCREMENTAL_REPAIR)
ifeq ($(origin SKIP_GRT_REPAIR),file)
  ifneq (,$(strip $(SKIP_INCREMENTAL_REPAIR)))
    SKIP_GRT_REPAIR :=
  endif
  ifneq (,$(strip $(CTS3D_SKIP_INCREMENTAL_REPAIR)))
    ord-route-3d-cts: export SKIP_GRT_REPAIR :=
  endif
endif

# ---------------- Platform names ----------------
export 2D_PLATFORM ?= $(patsubst %_3D,%,$(PLATFORM))
export 3D_PLATFORM ?= $(2D_PLATFORM)_3D
export 2D_PLATFORM_DIR ?= $(PLATFORM_HOME)/$(2D_PLATFORM)
export 3D_PLATFORM_DIR ?= $(PLATFORM_HOME)/$(3D_PLATFORM)

# ---------------- Platform resolve ----------------
# Resolve $(PLATFORM_DIR) from:
# (1) PLATFORM_HOME
# (2) local public platforms
# (3) ../../ fallback
PUBLIC_PLATFORMS = nangate45 nangate45_3D asap7 asap7_3D asap7_nangate45 asap7_nangate45_3D
ifneq ($(wildcard $(PLATFORM_HOME)/$(PLATFORM)),)
  export PLATFORM_DIR = $(PLATFORM_HOME)/$(PLATFORM)
else ifneq ($(findstring $(PLATFORM),$(PUBLIC_PLATFORMS)),)
  export PLATFORM_DIR = ./platforms/$(PLATFORM)
else ifneq ($(wildcard ../../$(PLATFORM)),)
  export PLATFORM_DIR = ../../$(PLATFORM)
else
  $(error [ERROR][FLOW] Platform '$(PLATFORM)' not found.)
endif

ifeq ($(MAKELEVEL),0)
$(info [INFO][FLOW] Using platform directory $(PLATFORM_DIR))
endif

ifneq (,$(filter ord-show-config cds-show-config,$(MAKECMDGOALS)))
  config_before_platform := $(.VARIABLES)
endif
include $(PLATFORM_DIR)/config.mk
# Partition the 2D database with the destination stack's bond geometry.
# Never include the other dimension's full config.mk in this Make process.
PARTITION_TECH_FILE := $(wildcard $(3D_PLATFORM_DIR)/partition.mk)
ifneq ($(PARTITION_TECH_FILE),)
  include $(PARTITION_TECH_FILE)
endif
export PARTITION_TECH_FILE

ifneq (,$(filter ord-show-config cds-show-config,$(MAKECMDGOALS)))
  export CONFIG_PLATFORM_KEYS := $(filter-out $(subst %,\%,$(config_before_platform)),$(.VARIABLES))
  # Capture caller overrides before adding any platform route options.
  export CONFIG_COMMAND_KEYS := $(foreach v,$(.VARIABLES),$(if $(filter command,$(origin $(v))),$(v)))
  export CONFIG_ENV_KEYS := $(foreach v,$(.VARIABLES),$(if $(filter environment,$(origin $(v))),$(v)))
endif

# ---------------- Shared flow defaults ----------------
# Explicit NUM_CORES and case settings precede the launcher fallback.
# Direct Make runs without env.sh retain their historical 32 threads.
export NUM_CORES ?= $(or $(FLOW_DEFAULT_NUM_CORES),32)
export GEN_EFF ?= medium
export MAP_EFF ?= high
# The physical node stays in PROCESS. A LEF-only RC corner uses the
# legacy Innovus process setting for extraction, never for verification.
export CDS_RC_MODE ?= qrc
export CDS_PROCESS_NODE ?= $(if $(filter lef,$(CDS_RC_MODE)),45,$(PROCESS))
export CDS_DRC_NODE ?= $(if $(filter 7,$(PROCESS)),N7,unspecified)
export CDS_GENERATE_VIAS ?= 1
# Retry only DPL-0036 from the original 2D placement, once, before DPO.
# Distances are microns. An empty value disables the recovery attempt.
export ORD_2D_DPL_RETRY_MAX_DISPLACEMENT ?= 300 300
export CORE_ASPECT_RATIO ?= $(or $(ASPECT_RATIO),1.0)
export DETAILED_ROUTE_END_ITERATION ?= 20
ifneq (,$(filter %_3D,$(PLATFORM)))
  export PIN3D_INACTIVE_TIER_DONT_TOUCH ?= 1
  export TNS_END_PERCENT ?= 100
  export SKIP_GATE_CLONING ?= 0
  # Preserve the physical synthesis netlist during both tier passes.
  export PIN3D_GP_TIMING_DRIVEN ?= 1
  export PIN3D_GP_PENALTY       ?= auto
  # Pre-CTS DesignOpt. The initial margins only apply with power recovery.
  export DESIGN_OPT_REMOVE_BUFFERS        ?= 0
  export DESIGN_OPT_CAP_MARGIN            ?= 25
  export DESIGN_OPT_SLEW_MARGIN           ?= 25
  export DESIGN_OPT_SETUP_MARGIN_PCT      ?= 4.0
  export DESIGN_OPT_RECOVER_POWER         ?= 0
  export DESIGN_OPT_RECOVER_POWER_ITERS   ?= 2
  export DESIGN_OPT_INIT_CAP_MARGIN       ?= 10
  export DESIGN_OPT_INIT_SLEW_MARGIN      ?= 10
  export DESIGN_OPT_POST_SETUP_MARGIN_PCT ?= 0.8
  export CAP_MARGIN SLEW_MARGIN SETUP_SLACK_MARGIN

  # DesignOpt groups high-fanout port loads separately on each tier.
  export PIN3D_LOCAL_TREE_ENABLE ?= 1
  export PIN3D_LOCAL_TREE_MIN_FANOUT ?= 32
  export PIN3D_PORT_ROOT_MIN_FANOUT ?= $(PIN3D_LOCAL_TREE_MIN_FANOUT)
  export PIN3D_LOCAL_TREE_BRANCH_FACTOR ?= 32
  export PIN3D_LOCAL_TREE_FANOUT_PER_DRIVE ?= 24
endif

# Tier partition. The default sweep varies imbalance. PAR_SCALE_FACTOR
# selects a sweep of target area ratios using the BB parameters instead.
export PAR_BAL_ITERATION ?= 11
export PAR_BAL_LO ?= 1.0
export PAR_BAL_HI ?= 6.0
export PAR_SCALE_FACTOR
export PAR_BB_DELTA_LO ?= 0.01
export PAR_BB_DELTA_HI ?= 0.06
export PAR_BB_UB ?= 1.0
export PIN_PARTITION_MODE_B ?= 0
export TIER_PARTITION_ARGS ?=
# One solve per balance point. PAR_JOBS includes the coordinator.
export PAR_JOBS ?= 2
export PAR_SEED
# Only the dedicated ord-test-partition experiment repeats seeds.
export PAR_FIXED_SEED PAR_SEEDS_PER_POINT PAR_BAL_REF PAR_BAL_HALFSPAN PAR_LOG_ONLY
export HB_CUT_LAYER ?= hb_layer
# Compatibility defaults for external platforms without partition.mk.
export HB_LAYER_WIDTH_UM ?= 0.5
export HB_LAYER_SPACING_UM ?= 0.5
export HB_VIA_DENSITY ?= 0.5
export CUTS_PER_NET ?= 1
export CUT_TOL ?= 0

# Resistance-aware OpenROAD GRT or timing-driven Innovus routing.
export TIMING_DRIVEN_ROUTING ?= 1

# GLOBAL_ROUTE_ARGS replaces the flow defaults. A platform grid still applies
# to command-line overrides unless the caller selected a grid explicitly.
export GLOBAL_ROUTE_ARGS ?= -verbose -congestion_iterations 30
ifneq (,$(strip $(PLATFORM_GCELL_SIZE_UM)))
  ifeq (,$(filter -gcell_size,$(GLOBAL_ROUTE_ARGS)))
    override export GLOBAL_ROUTE_ARGS := $(GLOBAL_ROUTE_ARGS) -gcell_size $(PLATFORM_GCELL_SIZE_UM)
    ord-show-config: private export CONFIG_GRID_FROM_PLATFORM := 1
  endif
endif

# ---------------- Work dirs ----------------
export DESIGN_NICKNAME ?= $(DESIGN_NAME)
# can be openroad / cadence / hybrid
export FLOW_VARIANT    ?= base
export PIN3D_VIEW_IMPL ?= tcl
# The partitioner and both mapping implementations must use the same netlist.
# Both standard flows partition the post-optimization checkpoint.
export ORD_PARTITION_INPUT ?= 2_3_physical_synth
export PIN3D_PARTITION_IO_POLICY ?= legacy
export PIN3D_IO_FEEDBACK ?= 0
export PIN3D_PARTITION_ESTIMATE_RC ?= 0
# Batch OpenROAD stage snapshots; use 1 to skip all new stage images.
export SKIP_STAGE_IMAGES ?= 0
# Native OpenROAD 3D checkpoints. SKIP_REPORT_METRICS also disables stage JSON.
export WRITE_CHECKPOINT_MANIFEST ?= 1
export WRITE_STAGE_METRICS ?= 1
ifneq (,$(filter ord-% external-%,$(MAKECMDGOALS)))
  $(foreach key,WRITE_CHECKPOINT_MANIFEST WRITE_STAGE_METRICS,\
    $(if $(and $(filter 1,$(words $($(key)))),$(filter 0 1,$($(key)))),,$(error $(key) must be 0 or 1)))
endif
# 3D frontend targets load config2d.mk but publish into the 3D experiment tree.
export WORK_PLATFORM   ?= $(if $(filter cds-coarse-synth cds-coarse-partition ord-coarse-partition cds-per-tier-synth cds-3dsyn-handoff ord-3dsyn-handoff,$(MAKECMDGOALS)),$(3D_PLATFORM),$(PLATFORM))

export LOG_DIR     ?= $(WORK_HOME)/logs/$(WORK_PLATFORM)/$(DESIGN_NICKNAME)/$(FLOW_VARIANT)
export OBJECTS_DIR ?= $(WORK_HOME)/objects/$(WORK_PLATFORM)/$(DESIGN_NICKNAME)/$(FLOW_VARIANT)
export REPORTS_DIR ?= $(WORK_HOME)/reports/$(WORK_PLATFORM)/$(DESIGN_NICKNAME)/$(FLOW_VARIANT)
export RESULTS_DIR ?= $(WORK_HOME)/results/$(WORK_PLATFORM)/$(DESIGN_NICKNAME)/$(FLOW_VARIANT)
export CTS3D_WORK_DIR ?= $(OBJECTS_DIR)/3dcts
export ROUTE_BACKEND ?= native
export F3DGR_MODE ?= $(if $(f3dgr_selected),joint,fixed)
export F3DGR_METAL_SHARING ?= $(if $(filter joint,$(F3DGR_MODE)),1,0)
export F3DGR_DRT_MODE ?= $(if $(filter joint,$(F3DGR_MODE)),stack,split)
export F3DGR_STACK_OPENROAD ?= $(OPENROAD_EXE)
export F3DGR_JOINT_OPENROAD ?= $(OPENROAD_EXE)
export F3DGR_REPAIR ?= $(if $(filter joint,$(F3DGR_MODE)),$(if $(filter 1,$(SKIP_GRT_REPAIR)),0,1),0)
export F3DGR_INCREMENTAL ?= 0
export ORFS_DIR ?= ../ORFS-Research
# Keep spaces in tool paths intact. The runner resolves overrides and '..'.
f3dgr_orfs_root = $(if $(filter /%,$(firstword $(ORFS_DIR))),,$(CURDIR)/)$(ORFS_DIR)
export F3DGR_EXE ?= $(f3dgr_orfs_root)/tools/install/OpenROAD/bin/pin3d_f3dgr
export F3DGR_FLUTE_DIR ?= $(f3dgr_orfs_root)/tools/OpenROAD/src/3dgr/etc
export F3DGR_WORK_ROOT ?= $(OBJECTS_DIR)/f3dgr
export OPENROAD_PYTHON_EXE ?= $(OPENROAD_EXE)
export F3DGR_PROFILE ?= $(PLATFORM_DIR)/f3dgr.json

# ---------------- Shell / time ----------------
SHELL       := /usr/bin/env bash
.SHELLFLAGS := -o pipefail -c
TIME_CMD    = /usr/bin/time -f 'Elapsed: %E  CPU: user %U sys %S (%P)  Peak: %M KB'
TIME_TEST   = $(shell $(TIME_CMD) echo foo 2>/dev/null)
ifeq (, $(strip $(TIME_TEST)))
  TIME_CMD = /usr/bin/time
endif

# ---------------- Tools ----------------
# OpenROAD toolchain
export OPENROAD_EXE ?= $(shell command -v openroad)
export YOSYS_EXE    ?= $(shell command -v yosys)
export STA_EXE      ?= $(shell command -v sta)
export PYTHON_EXE   ?= $(shell command -v python3)
export EXTRACT_EVAL_METRICS_PY ?= $(UTILS_DIR)/extract_eval_metrics.py

OPENROAD_ARGS = -no_init -threads ${NUM_CORES} -exit
override OPENROAD_CMD = $(OPENROAD_EXE) $(OPENROAD_ARGS)
YOSYS_FLAGS  += -v 3
export YOSYS_FLAGS

# Cadence toolchain
export GENUS_EXE   ?= $(shell command -v genus)
export INNOVUS_EXE ?= $(shell command -v innovus)

GENUS_CMD   = $(GENUS_EXE)
INNOVUS_CMD = $(INNOVUS_EXE) -64 -abort_on_error
export OPEN_GUI ?= 0

# ---------------- Helpers ----------------
define _mkstdirs
	mkdir -p -- "$(RESULTS_DIR)" "$(LOG_DIR)" "$(REPORTS_DIR)" "$(OBJECTS_DIR)"
endef

# Placement and CTS export portable checkpoints. Block consumers while
# a producer runs, including any older downstream checkpoint from this variant.
define _require_checkpoint
	@test ! -e "$(RESULTS_DIR)/$(1).incomplete" || { echo "[ERROR] $@ needs a complete $(1) checkpoint" >&2; exit 1; }
endef

define _start_checkpoint
	$(call _require_checkpoint,$(1))
	@touch "$(RESULTS_DIR)/$(2).incomplete"
	@rm -f -- $(foreach stem,$(filter $(record_stems),$(2) $(3)),\
	  "$(RESULTS_DIR)/$(stem).manifest.json" "$(REPORTS_DIR)/$(stem).metrics.json" "$(OBJECTS_DIR)/.$(stem).record")
	@for stem in $(3); do \
	  if [[ -e "$(RESULTS_DIR)/$$stem.def" || -e "$(RESULTS_DIR)/$$stem.odb" ]]; then \
	    touch "$(RESULTS_DIR)/$$stem.incomplete" || exit 1; \
	  fi; \
	done
endef

# List the native checkpoint order once. Updating an upstream stage
# invalidates existing descendants, including results left by failed retries.
ord_checkpoints := 2_3_floorplan_3d 2_4_floorplan_io 2_5_place_macro_upper \
                   2_5_place_macro_bottom 2_floorplan 3_global_place 3_legalize \
                   3_place 4_0_cts 4_cts 5_1_grt 5_route 6_final
_ord_tail = $(wordlist 2,$(words $(1)),$(1))
_ord_after = $(if $(strip $(1)),\
  $(if $(filter $(2),$(firstword $(1))),$(call _ord_tail,$(1)),\
    $(call _ord_after,$(call _ord_tail,$(1)),$(2))))
define _start_ord_checkpoint
	$(call _start_checkpoint,$(1),$(2),$(call _ord_after,$(ord_checkpoints),$(2)))
endef

# The marker guards both JSON files, including retries with reporting disabled.
# Only these Make targets own the Tcl capture and its completion barrier.
record_stems := 3_global_place 3_legalize 3_place 4_0_cts 4_cts 5_1_grt 5_route 6_final
record_targets := ord-global-place ord-legalize ord-design-opt ord-cts ord-cts-post \
                  ord-route-global ord-route-detail ord-route-f3dgr ord-final
$(record_targets): private export PIN3D_RECORD_TARGET = $@
$(record_targets): private export PIN3D_DESIGN_CONFIG = $(abspath $(DESIGN_CONFIG))
stage_metrics_enabled = $(if $(filter 1,$(SKIP_REPORT_METRICS)),0,$(WRITE_STAGE_METRICS))
define _finish_ord_checkpoint
	$(if $(filter 1,$(WRITE_CHECKPOINT_MANIFEST) $(stage_metrics_enabled)),\
	  @"$(PYTHON_EXE)" "$(UTILS_DIR)/checkpoint_manifest.py" "$(1)")
	@rm -f -- "$(RESULTS_DIR)/$(1).incomplete"
endef

# The Tcl completion line also catches an early exit with a zero process status.
define _finish_cds_checkpoint
	@grep -Fxq '$(3) $(1)' "$(LOG_DIR)/$(2).log" || { echo "[ERROR][CDS] $@ did not publish $(1)" >&2; exit 1; }
	@rm -f -- "$(RESULTS_DIR)/$(1).incomplete"
endef

# Unified log runner:
# - write to a temporary log first
# - atomically replace the final log with mv
# - preserve the real command exit status under pipefail + tee
# Innovus can print **ERROR and still exit successfully (e.g. an off-grid DEF).
# A publisher can clear its marker before the final process status or log
# is known. Keep a failed checkpoint blocked on a later START_FROM retry.
cds-synth:     private cds_checkpoint := 1_synth
cds-floorplan: private cds_checkpoint := 2_1_floorplan
cds-io:        private cds_checkpoint := 2_2_floorplan_io
cds-2d-opt:    private cds_checkpoint := 2_3_physical_synth
cds-route:     private cds_checkpoint := 5_route

define _run_with_tmp_log
	@tmp_log="$(1).tmp"; \
	rm -f "$$tmp_log"; \
	{ $(2); } 2>&1 | tee "$$tmp_log"; \
	statuses=("$${PIPESTATUS[@]}"); \
	cmd_status=$${statuses[0]}; \
	if (( cmd_status == 0 )); then cmd_status=$${statuses[1]}; fi; \
	mv -f "$$tmp_log" "$(1)" || cmd_status=1; \
	if [[ "$@" == cds-* && "$$cmd_status" == 0 ]] && grep -Eq '^\*\*ERROR(:|[[:space:]])' "$(1)"; then \
	  echo "[ERROR][CDS] $@ logged a tool error. See $(1)" >&2; cmd_status=1; \
	fi; \
	if [[ "$$cmd_status" != 0 && -n "$(cds_checkpoint)" ]]; then \
	  touch "$(RESULTS_DIR)/$(cds_checkpoint).incomplete"; \
	fi; \
	exit $$cmd_status
endef

# Unified OpenROAD runner
define _or
$(call _run_with_tmp_log,$(2),$(TIME_CMD) $(OPENROAD_CMD) $(1))
endef

# Unified Cadence runner
define _cad
$(call _run_with_tmp_log,$(2),$(TIME_CMD) $(1))
endef

# ---------------- Library preprocessing ----------------
# Create temporary Liberty files with proper dont_use for Yosys/ABC.
# NOTE: ensure plain ASCII spaces here to avoid NBSP breaking variables.
override DONT_USE_LIBS := $(patsubst %.lib.gz, %.lib, $(addprefix $(OBJECTS_DIR)/lib/, $(notdir $(LIB_FILES))))
export DONT_USE_SC_LIB ?= $(firstword $(DONT_USE_LIBS))

# Fallbacks: if LIB_DIR / LEF_DIR are not provided by platform config, infer them safely.
export LIB_DIR ?= $(firstword $(sort $(dir $(LIB_FILES))))
export LEF_DIR ?= $(dir $(TECH_LEF))

.SECONDEXPANSION:
$(DONT_USE_LIBS): $$(filter %$$(@F) %$$(@F).gz,$(LIB_FILES))
	@mkdir -p $(OBJECTS_DIR)/lib
	$(UTILS_DIR)/preprocessLib.py -i $^ -o $@

$(OBJECTS_DIR)/lib/merged.lib:
	$(UTILS_DIR)/mergeLib.pl $(PLATFORM)_merged $(DONT_USE_LIBS) > $@

# ---------------- Design Flow Settings ----------------
export GALLERY_REPORT ?= 0

# Hierarchical Yosys
export SYNTH_HIERARCHICAL ?= 0
export SYNTH_STOP_MODULE_SCRIPT = $(OBJECTS_DIR)/mark_hier_stop_modules.tcl
ifeq ($(SYNTH_HIERARCHICAL), 1)
export HIER_REPORT_SCRIPT = $(OPENROAD_SCRIPTS_DIR)/synth_hier_report.tcl
export MAX_UNGROUP_SIZE ?= 0
endif

# Re-synthesis toggles
export RESYNTH_AREA_RECOVER ?= 0
export RESYNTH_TIMING_RECOVER ?= 0
export ABC_AREA ?= 0

# Optional argument lists. Leave unset to use each stage's native defaults.
export SYNTH_ARGS PLACE_PINS_ARGS RTLMP_ARGS CTS_ARGS DETAILED_ROUTE_ARGS

# Displacement defaults for the standalone native 3D detailed placer.
export DPO_MAX_DISPLACEMENT ?= 5 1
export DP_3D_MAX_DISPLACEMENT ?= $(DPO_MAX_DISPLACEMENT)
export DP_3D_MARGIN ?= $(CORE_MARGIN)

# Public CTS knobs. Keep this list short and documented.
export CTS_LAYER ?= bottom
export F2F_CTS_MODE ?= single_trunk_handoff
export F2F_CTS_HANDOFFS_PER_DOMAIN ?= 1
ifeq ($(CTS_LAYER),upper)
  export COVER_LAYER ?= bottom
else ifeq ($(CTS_LAYER),bottom)
  export COVER_LAYER ?= upper
endif

# Both tools follow the active tier by default. TIER_ALLOW_NET overrides
# the net class per experiment. PIN3D_ALLOW_NET_FLOW=off forces all.
export OUTER_ITERATIONS ?= 1
export PIN3D_ALLOW_NET_FLOW TIER_ALLOW_NET PIN3D_METRIC_REPORT_MODE

# Tcl lists of extra options for the default OpenROAD stages.
export PDN_ARGS                ?=
export GLOBAL_PLACE_ARGS       ?=
export LEGALIZE_ARGS           ?=
export DESIGN_OPT_IMPROVE_ARGS ?=
export DESIGN_OPT_DPL_ARGS     ?=
export REPAIR_DESIGN_ARGS      ?=
export CTS_DPL_ARGS            ?=
export CTS_POST_DPL_ARGS       ?=
export RCX_ARGS                ?=

# Stage-local repair switches. Leave unset for the existing design defaults.
# Tcl checks 0/1 and logs the effective setting before running each stage.
export SKIP_FLOORPLAN_REPAIR SKIP_FLOORPLAN_REPAIR_DESIGN SKIP_FLOORPLAN_REPAIR_TIMING
export SKIP_2D_OPT_REPAIR SKIP_2D_OPT_REPAIR_DESIGN SKIP_2D_OPT_REPAIR_TIMING SKIP_2D_OPT_REPAIR_TIE_FANOUT
export SKIP_2D_OPT_REPAIR_POST_DP
# ord-2d-opt only. Keep any tighter design constraint. Zero uses the SDC alone.
export MAX_FANOUT_2D ?= 32
export SKIP_DESIGN_OPT_REPAIR SKIP_DESIGN_OPT_REPAIR_DESIGN SKIP_DESIGN_OPT_REPAIR_TIMING SKIP_DESIGN_OPT_REPAIR_TIE_FANOUT
export SKIP_CTS_OWNER_REPAIR SKIP_CTS_OWNER_REPAIR_CLOCK_INVERTERS SKIP_CTS_OWNER_REPAIR_CLOCK_NETS SKIP_CTS_OWNER_REPAIR_TIMING
export SKIP_CTS_POST_REPAIR SKIP_CTS_POST_REPAIR_CLOCK_NETS SKIP_CTS_POST_REPAIR_TIMING
export SKIP_GRT_REPAIR SKIP_GRT_REPAIR_DESIGN SKIP_GRT_REPAIR_TIMING SKIP_GRT_REPAIR_SETUP SKIP_GRT_REPAIR_HOLD
export SKIP_DRT_REPAIR SKIP_DRT_REPAIR_PDN_VIAS SKIP_DRT_REPAIR_ANTENNAS

# Native and legacy placement / clock targets.
export SKIP_3D_DP_REPAIR SKIP_3D_DP_REPAIR_TIMING SKIP_3D_DP_REPAIR_TIE_FANOUT
export SKIP_CTS_3D_REPAIR SKIP_CTS_3D_REPAIR_CLOCK_INVERTERS SKIP_CTS_3D_REPAIR_CLOCK_NETS
export SKIP_CTS_3D_REPAIR_TIMING SKIP_CTS_3D_REPAIR_HOLD
export SKIP_2D_PART ?= 0
SC_LEF_UPPER_COVER ?= $(SC_LEF)
SC_LEF_BOTTOM_COVER ?= $(SC_LEF)
ADDITIONAL_LEFS_DEFAULT ?= $(ADDITIONAL_LEFS)
# Preserve order and opposite-tier files. A design with a different naming
# scheme can provide either list explicitly. OpenROAD switches views in memory.
ifneq (,$(filter %_3D,$(PLATFORM)))
  cover_path = $(subst /fakeram_block/,/fakeram_cover/,$(patsubst %.$(2).lef,%.$(2).cover.lef,$(1)))
  cover_lef = $(if $(filter %.$(2).lef,$(1)),$(call cover_path,$(1),$(2)),$(1))
  export ADDITIONAL_LEFS_UPPER_COVER ?= $(foreach lef,$(ADDITIONAL_LEFS),$(call cover_lef,$(lef),upper))
  export ADDITIONAL_LEFS_BOTTOM_COVER ?= $(foreach lef,$(ADDITIONAL_LEFS),$(call cover_lef,$(lef),bottom))
endif
ADDITIONAL_LEFS_CTS ?=

LEF_FILES_UPPER_COVER ?= $(TECH_LEF) $(SC_LEF_UPPER_COVER) $(ADDITIONAL_LEFS_UPPER_COVER)
LEF_FILES_BOTTOM_COVER ?= $(TECH_LEF) $(SC_LEF_BOTTOM_COVER) $(ADDITIONAL_LEFS_BOTTOM_COVER)

ifeq ($(CTS_LAYER),upper)
	SC_LEF_CTS ?= $(SC_LEF_BOTTOM_COVER)
	LEF_FILES_CTS ?= $(TECH_LEF) $(SC_LEF_CTS) $(ADDITIONAL_LEFS_CTS) $(ADDITIONAL_LEFS_BOTTOM_COVER)
	LEF_FILES_NONE_CTS ?= $(LEF_FILES_UPPER_COVER)
else ifeq ($(CTS_LAYER),bottom)
	SC_LEF_CTS ?= $(SC_LEF_UPPER_COVER)
	LEF_FILES_CTS ?= $(TECH_LEF) $(SC_LEF_CTS) $(ADDITIONAL_LEFS_CTS) $(ADDITIONAL_LEFS_UPPER_COVER)
	LEF_FILES_NONE_CTS ?= $(LEF_FILES_BOTTOM_COVER)
else
	SC_LEF_CTS ?= $(SC_LEF)
	LEF_FILES_CTS ?= $(TECH_LEF) $(SC_LEF_CTS) $(ADDITIONAL_LEFS_CTS)
	LEF_FILES_NONE_CTS ?= $(LEF_FILES_UPPER_COVER)
endif

LEF_FILES_CTS_OWNER ?= $(LEF_FILES_CTS)
LEF_FILES_CTS_RECEIVE ?= $(LEF_FILES_NONE_CTS)
LEF_FILES_CTS_FINALIZE ?= $(LEF_FILES_NONE_CTS)
LEF_FILES_ROUTE_ONLY ?= $(LEF_FILES)
LEF_FILES_ROUTE ?= $(LEF_FILES)
LEF_FILES_POSTROUTE_RECEIVE ?= $(LEF_FILES_NONE_CTS)
LEF_FILES_POSTROUTE_OWNER ?= $(LEF_FILES_CTS)

# =========================================
# ============ OpenROAD (ord-*) ===========
# =========================================
.PHONY: ord-versions
ord-versions:
	@echo "[ORD] Tool versions"
	@$(call _mkstdirs)
	@{ $(YOSYS_EXE) -V; echo openroad $$($(OPENROAD_CMD) -version); } > $(LOG_DIR)/versions.txt 2>&1 || true

# Print this Make invocation's effective options without creating run directories.
.PHONY: ord-show-config
ord-show-config: private export CONFIG_FILE := $(DESIGN_CONFIG)
ord-show-config:
	@tclsh "$(OPENROAD_SCRIPTS_DIR)/show_config.tcl"

.PHONY: ord-2d_flow
ord-2d_flow:
	@echo "[ORD] 2D flow"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/openroad_2d_flow.log,$(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/openroad_2d_flow.tcl)

# ---- Generate preprocessed Liberty explicitly ----
.PHONY: prep-libs
prep-libs:
	@echo "[ORD] Preprocess liberty -> $(OBJECTS_DIR)/lib/"
	@$(call _mkstdirs)
	@$(MAKE) --no-print-directory $(DONT_USE_LIBS)
	@# Explicitly build firstword as well (robustness against path aliasing)
	@$(MAKE) --no-print-directory $(DONT_USE_SC_LIB)

# ----- Synthesis (Yosys) with explicit environment passing -----
.PHONY: ord-synth
ord-synth: prep-libs
	@echo "[ORD] Synthesis (Yosys)"
	@$(call _mkstdirs)
	@echo "[ORD] Using libs: $(DONT_USE_LIBS)" > $(LOG_DIR)/1_0_synth_env.log
	$(call _run_with_tmp_log,$(LOG_DIR)/1_1_yosys.log,/usr/bin/env \
	  DONT_USE_LIBS="$(DONT_USE_LIBS)" \
	  DONT_USE_SC_LIB="$(DONT_USE_SC_LIB)" \
	  LIB_SYNTH="$(DONT_USE_LIBS)" \
	  LIB_FILES="$(LIB_FILES)" \
	  LIB_DIR="$(LIB_DIR)" \
	  LEF_DIR="$(LEF_DIR)" \
	  TECH_LEF="$(TECH_LEF)" \
	  SC_LEF="$(SC_LEF)" \
	  ADDITIONAL_LEFS="$(ADDITIONAL_LEFS)" \
	  VERILOG_FILES="$(VERILOG_FILES)" \
	  SDC_FILE="$(SDC_FILE)" \
	  DESIGN_NAME="$(DESIGN_NAME)" \
	  SYNTH_ARGS="$(SYNTH_ARGS)" \
	  SYNTH_HIERARCHICAL="$(SYNTH_HIERARCHICAL)" \
	  ABC_AREA="$(ABC_AREA)" \
	  ADDER_MAP_FILE="$(ADDER_MAP_FILE)" \
	  LATCH_MAP_FILE="$(LATCH_MAP_FILE)" \
	  CLKGATE_MAP_FILE="$(CLKGATE_MAP_FILE)" \
	  MAX_UNGROUP_SIZE="$(MAX_UNGROUP_SIZE)" \
	  $(TIME_CMD) $(YOSYS_EXE) $(YOSYS_FLAGS) -c $(OPENROAD_SCRIPTS_DIR)/synth.tcl)
	@test -s "$(RESULTS_DIR)/1_synth.sdc"

# ----- Floorplan / IO -----
.PHONY: ord-floorplan
ord-floorplan:
	@echo "[ORD] Floorplan"
	@$(call _mkstdirs)
	$(call _or,$(OPENROAD_SCRIPTS_DIR)/floorplan.tcl,$(LOG_DIR)/2_1_floorplan.log)

.PHONY: ord-io
ord-io:
	@echo "[ORD] IO placement"
	@$(call _mkstdirs)
	$(call _or,$(OPENROAD_SCRIPTS_DIR)/io_placement_random.tcl,$(LOG_DIR)/2_2_floorplan_io.log)

.PHONY: ord-2d-opt
ord-2d-opt:
	@echo "[ORD] Technology-dependent 2D optimization"
	@$(call _mkstdirs)
	@mkdir -p "$(LOG_DIR)/2_3_physical_synth"
	$(call _run_with_tmp_log,$(LOG_DIR)/2_3_physical_synth/1_synthesis_input.log,TECH_OPT_MODE=baseline $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/technology_dependent_optimization.tcl)
	$(call _run_with_tmp_log,$(LOG_DIR)/2_3_physical_synth/2_optimize.log,TECH_OPT_MODE=optimize $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/technology_dependent_optimization.tcl)

# ----- 2Dpre: floorplan + IO + technology-dependent optimization -----
.PHONY: ord-preplace
ord-preplace:
	@echo "[ORD] Pre-place wrapper"
	@$(MAKE) --no-print-directory ord-floorplan
	@$(MAKE) --no-print-directory ord-io
	@$(MAKE) --no-print-directory ord-2d-opt

# Most variants keep the 2D and 3D artifacts together. A separate 2D
# results tree needs a handoff only when a partition was actually published.
define _copy_partition_results
	@if [[ "$(abspath $(RESULTS_DIR))" != "$(abspath $(WORK_HOME)/results/$(3D_PLATFORM)/$(DESIGN_NICKNAME)/$(FLOW_VARIANT))" ]]; then \
	  echo "[ORD] Copy 2D artifacts to $(3D_PLATFORM)"; \
	  dest="$(WORK_HOME)/results/$(3D_PLATFORM)/$(DESIGN_NICKNAME)/$(FLOW_VARIANT)"; \
	  mkdir -p "$$dest" && cp -R "$(RESULTS_DIR)/." "$$dest/"; \
	fi
endef

# Read the destination case in isolation. Inheriting 2D TECH_LEF, SC_LEF or
# ADDITIONAL_LEFS here would silently select the wrong masters. No tool runs.
.PHONY: _mapping-inputs
_mapping-inputs:
	@printf '{%s} {%s} {%s} {%s} {%s}\n' "$(LEF_FILES)" \
	  "$(UPPER_TIEHI_CELL_AND_PORT)" "$(BOTTOM_TIEHI_CELL_AND_PORT)" \
	  "$(UPPER_TIELO_CELL_AND_PORT)" "$(BOTTOM_TIELO_CELL_AND_PORT)"

mapping_inputs = $(shell env -i PATH="$(PATH)" HOME="$$HOME" MAKELEVEL=1 \
  $(MAKE) --no-print-directory -s _mapping-inputs USE_FLOW="$(USE_FLOW)" \
  DESIGN_CONFIG="$(dir $(DESIGN_CONFIG))$(1)" DESIGN_NICKNAME="$(DESIGN_NICKNAME)" \
  FLOW_HOME="$(FLOW_HOME)" PLATFORM_HOME="$(PLATFORM_HOME)" DESIGN_HOME="$(DESIGN_HOME)")

ifneq (,$(filter ord-tier-partition ord-test-partition,$(MAKECMDGOALS)))
ifneq ($(MAKECMDGOALS):$(PAR_LOG_ONLY),ord-test-partition:1)
export MAPPING_INPUTS := $(call mapping_inputs,config.mk)
export MAPPING_PLATFORM_DIR := $(3D_PLATFORM_DIR)
endif
endif

.PHONY: ord-tier-partition
ord-tier-partition:
	@echo "[ORD] Tier partition"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/2_tritonpart.log,$(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/tier_partition.tcl)
	$(call _copy_partition_results)

.PHONY: ord-test-partition
ord-test-partition:
	@echo "[ORD] Tier partition experiment"
	@$(call _mkstdirs)
ifeq ($(strip $(PAR_LOG_ONLY)),1)
	@log=$$(mktemp "$(LOG_DIR)/2_tritonpart_experiment.XXXXXXXX.log") || exit 1; \
	  echo "[ORD] Experiment log $$log"; \
	  set -o pipefail; $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/tier_partition_experiment.tcl 2>&1 | tee "$$log"
else
	$(call _run_with_tmp_log,$(LOG_DIR)/2_tritonpart_experiment.log,$(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/tier_partition_experiment.tcl)
	$(call _copy_partition_results)
endif

# ----- 3D init -----
# A failed sweep can share a directory with a previous partition.txt.
.PHONY: check-partition-ready
check-partition-ready:
	@if [[ -e "$(RESULTS_DIR)/partition.incomplete" || -e "$(RESULTS_DIR)/$(ORD_PARTITION_INPUT).incomplete" ]]; then \
	  echo "[ERROR][ORD] Incomplete partition in $(RESULTS_DIR). Rerun ord-tier-partition." >&2; exit 1; \
	fi

ord-pre-tcl ord-pre-python ord-3d-floorplan cds-3d-floorplan ord-3d-io: check-partition-ready

.PHONY: ord-pre-tcl
ord-pre-tcl:
	@echo "[ORD] Generate 3D views (Tcl/ODB)"
	@$(call _mkstdirs)
	$(call _or,$(OPENROAD_SCRIPTS_DIR)/generate_3d_views.tcl,$(LOG_DIR)/2_3d_views.log)

.PHONY: ord-pre-python
ord-pre-python:
	@echo "[ORD] Generate 3D views (Python baseline)"
	@$(call _mkstdirs)
	@python3 "$(OPENROAD_SCRIPTS_DIR)/generate_3d_views.py" \
		--def-in    "$(RESULTS_DIR)/$(ORD_PARTITION_INPUT).def" \
		--v-in      "$(RESULTS_DIR)/$(ORD_PARTITION_INPUT).v" \
		--def-out   "$(RESULTS_DIR)/$(DESIGN_NAME)_3D.fp.def" \
		--v-out     "$(RESULTS_DIR)/$(DESIGN_NAME)_3D.fp.v" \
		--partition "$(RESULTS_DIR)/partition.txt" \
		--cell-map  "$(PLATFORM_DIR)/map.json"

.PHONY: ord-pre
ord-pre:
	@echo "[ORD] Generate 3D views"
	@case "$(PIN3D_VIEW_IMPL)" in \
		python) $(MAKE) --no-print-directory ord-pre-python ;; \
		tcl|"") $(MAKE) --no-print-directory ord-pre-tcl ;; \
		*) echo "[ERROR][ORD] Unsupported PIN3D_VIEW_IMPL='$(PIN3D_VIEW_IMPL)'"; exit 1 ;; \
	esac

# ----- 3D floorplan, IO and macro placement -----
.PHONY: ord-3d-floorplan
ord-3d-floorplan:
	@echo "[ORD] 3D floorplan"
	@$(call _mkstdirs)
	$(call _start_ord_checkpoint,$(DESIGN_NAME)_3D.fp,2_3_floorplan_3d)
	$(call _run_with_tmp_log,$(LOG_DIR)/2_3_floorplan_3d.log,LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/floorplan_3d.tcl)
	@rm -f -- "$(RESULTS_DIR)/2_3_floorplan_3d.incomplete"

.PHONY: ord-3d-io
ord-3d-io:
	@echo "[ORD] 3D IO placement"
	@$(call _mkstdirs)
	$(call _start_ord_checkpoint,2_3_floorplan_3d,2_4_floorplan_io)
	$(call _run_with_tmp_log,$(LOG_DIR)/2_4_floorplan_io.log,LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/io_place_3d.tcl)
	@rm -f -- "$(RESULTS_DIR)/2_4_floorplan_io.incomplete"

.PHONY: ord-place-macro-upper
ord-place-macro-upper:
	@echo "[ORD] Macro placement upper"
	@$(call _mkstdirs)
	$(call _start_ord_checkpoint,2_4_floorplan_io,2_5_place_macro_upper)
	$(call _run_with_tmp_log,$(LOG_DIR)/2_5_place_macro_upper.log,LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/place_macro_upper.tcl)
	@rm -f -- "$(RESULTS_DIR)/2_5_place_macro_upper.incomplete"

.PHONY: ord-place-macro-bottom
ord-place-macro-bottom:
	@echo "[ORD] Macro placement bottom"
	@$(call _mkstdirs)
	$(call _start_ord_checkpoint,2_5_place_macro_upper,2_5_place_macro_bottom)
	$(call _run_with_tmp_log,$(LOG_DIR)/2_5_place_macro_bottom.log,LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/place_macro_bottom.tcl)
	@rm -f -- "$(RESULTS_DIR)/2_5_place_macro_bottom.incomplete"

# Default PDN is one process; single-die targets are explicit debug entries.
.PHONY: ord-3d-pdn-only ord-3d-pdn-only-bottom ord-3d-pdn-only-upper
ord-3d-pdn-only:
	@echo "[ORD] 3D PDN (bottom then upper)"
	@$(call _mkstdirs)
	$(call _start_ord_checkpoint,2_5_place_macro_bottom,2_floorplan)
	$(call _run_with_tmp_log,$(LOG_DIR)/2_6_floorplan_pdn.log,PDN_ONLY_TIER=both LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/pdn_3d.tcl)
	@rm -f -- "$(RESULTS_DIR)/2_floorplan.incomplete"

ord-3d-pdn-only-bottom:
	@echo "[ORD] 3D PDN only bottom"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/2_6_floorplan_pdn_bottom.log,PDN_ONLY_TIER=bottom LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/pdn_3d.tcl)

ord-3d-pdn-only-upper:
	@echo "[ORD] 3D PDN only upper"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/2_6_floorplan_pdn_upper.log,PDN_ONLY_TIER=upper LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/pdn_3d.tcl)

# ----- External 3D stages -----
# Standalone, offline Yosys checks resolve libraries through this target.
.PHONY: ord-handoff-libs
ord-handoff-libs:
	@test -n "$(strip $(LIB_FILES))" || { echo "Set TAIWEI_LEC_LIBS for an explicit Liberty corner" >&2; exit 1; }
	@printf 'HANDOFF_LIB %s\n' $(LIB_FILES)

# Run one tool at the boundary defined in util/handoff_stages.py.
# Reuse the case's Liberty files unless the user selected another LEC corner.
ifneq (,$(external_goals))
ifneq (,$(filter external-after,$(external_goals)))
  ifeq (,$(strip $(AFTER)))
    $(error Set AFTER for external-after. See DOC/stage_exchange.md)
  endif
  export AFTER
  export EDIT_MODE ?= geometry
endif
export SOURCE_VARIANT EXTERNAL_TOOL EQUIVALENCE_SCRIPT
export TAIWEI_LEC_LIBS ?= $(LIB_FILES)
.PHONY: $(external_goals)
$(external_goals): external-%:
	@"$(PYTHON_EXE)" "$(UTILS_DIR)/stage_exchange.py" --repo-root "$$WORK_HOME" run \
	  --platform "$$PLATFORM" --design "$$DESIGN_NICKNAME" \
	  $(if $(filter after,$*),--after "$$AFTER" --edit-mode "$$EDIT_MODE",--stage "$*") \
	  --source "$$SOURCE_VARIANT" --variant "$$FLOW_VARIANT" \
	  --physical $(if $(strip $(EQUIVALENCE_SCRIPT)),--equivalence-script "$$EQUIVALENCE_SCRIPT") \
	  -- "$$EXTERNAL_TOOL"
endif

# Read-only technology checks for an isolated portable checkpoint.
.PHONY: ord-check-handoff
ord-check-handoff:
	@LEF_FILES="$(LEF_FILES)" $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/check_handoff.tcl

# ----- Pre-CTS 3D placement (full LEF, in-memory die switching) -----
# Validate the resolved 3D configuration before invalidating a checkpoint.
.PHONY: ord-check-design-opt ord-check-placement ord-check-global-place
ord-check-placement:
	@tclsh "$(OPENROAD_SCRIPTS_DIR)/show_config.tcl" --check-placement

ord-check-global-place:
	@tclsh "$(OPENROAD_SCRIPTS_DIR)/show_config.tcl" --check-global-place

ord-check-design-opt:
	@tclsh "$(OPENROAD_SCRIPTS_DIR)/show_config.tcl" --check-design-opt

ord-design-opt: ord-check-design-opt
ord-placement ord-3d-flow: ord-check-placement

.PHONY: ord-global-place ord-legalize ord-design-opt ord-placement
# A reused partition can carry a placed DEF without an ODB. Resolve the
# original LEFs in the 2D configuration, isolated from tier-suffixed masters.
gp_seed = $(RESULTS_DIR)/$(ORD_PARTITION_INPUT)
ord-global-place: private export GP_SEED_INPUTS = $(if $(wildcard $(gp_seed).odb),,\
  $(if $(wildcard $(gp_seed).def),$(call mapping_inputs,config2d.mk)))
ord-global-place: ord-check-global-place
	@echo "[ORD] 3D global placement"
	@$(call _mkstdirs)
	$(call _start_ord_checkpoint,2_floorplan,3_global_place)
	$(call _run_with_tmp_log,$(LOG_DIR)/3_global_place.log,LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/global_place_3d.tcl)
	$(call _finish_ord_checkpoint,3_global_place)

ord-legalize:
	@echo "[ORD] 3D legalization"
	@$(call _mkstdirs)
	$(call _start_ord_checkpoint,3_global_place,3_legalize)
	$(call _run_with_tmp_log,$(LOG_DIR)/3_legalize.log,LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/legalize_3d.tcl)
	$(call _finish_ord_checkpoint,3_legalize)

ord-design-opt:
	@echo "[ORD] 3D design optimization and legalization"
	@$(call _mkstdirs)
	$(call _start_ord_checkpoint,3_legalize,3_place)
	$(call _run_with_tmp_log,$(LOG_DIR)/3_design_opt.log,LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/design_opt_3d.tcl)
	$(call _finish_ord_checkpoint,3_place)

# Aggregate the independent placement stages in checkpoint order.
ord-placement:
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) ord-global-place
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) ord-legalize
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) ord-design-opt

# ----- CTS / Route / Finish -----
.PHONY: ord-cts
ord-cts:
	@echo "[ORD] CTS owner-tree"
	@$(call _mkstdirs)
	$(call _start_ord_checkpoint,3_place,4_0_cts)
	$(call _run_with_tmp_log,$(LOG_DIR)/4_0_cts.log,LEF_FILES="$(LEF_FILES)" COVER_LAYER="$(COVER_LAYER)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/cts.tcl)
	$(call _finish_ord_checkpoint,4_0_cts)

.PHONY: ord-cts-post
ord-cts-post:
	@echo "[ORD] CTS receive-opt"
	@$(call _mkstdirs)
	$(call _start_ord_checkpoint,4_0_cts,4_cts)
	$(call _run_with_tmp_log,$(LOG_DIR)/4_1_cts_post.log,LEF_FILES="$(LEF_FILES)" COVER_LAYER="$(COVER_LAYER)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/cts_post.tcl)
	$(call _finish_ord_checkpoint,4_cts)

.PHONY: ord-cts-3d
ord-cts-3d:
	@echo "[ORD] True 3D CTS"
	@$(call _mkstdirs)
	$(call _start_ord_checkpoint,3_place,4_cts)
	@mkdir -p "$(CTS3D_WORK_DIR)"
	$(call _run_with_tmp_log,$(LOG_DIR)/4_cts_3d.log,. "$(SCRIPTS_3DCTS_DIR)/cts_params.env"; LEF_FILES="$(LEF_FILES)" COVER_LAYER="$(COVER_LAYER)" $(TIME_CMD) $(OPENROAD_CMD) $(SCRIPTS_3DCTS_DIR)/cts_3d.tcl)
	$(call _run_with_tmp_log,$(LOG_DIR)/4_cts_3d_owner_legalize.log,LEF_FILES="$(LEF_FILES)" COVER_LAYER="$(COVER_LAYER)" CTS3D_ACTIVE_TIER="$(CTS_LAYER)" CTS3D_LEGALIZE_INPUT_DEF="$(RESULTS_DIR)/4_cts_3d_raw.def" CTS3D_LEGALIZE_OUTPUT_DEF="$(RESULTS_DIR)/4_cts_3d_owner_legal.def" CTS3D_LEGALIZE_DIRTY_FILE="$(CTS3D_WORK_DIR)/dirty_$(CTS_LAYER).tcl" CTS3D_WRITE_CANONICAL=0 $(TIME_CMD) $(OPENROAD_CMD) $(SCRIPTS_3DCTS_DIR)/cts_3d_finalize_tier.tcl)
	$(call _run_with_tmp_log,$(LOG_DIR)/4_cts_3d_receive_legalize.log,LEF_FILES="$(LEF_FILES)" COVER_LAYER="$(COVER_LAYER)" CTS3D_ACTIVE_TIER="$(COVER_LAYER)" CTS3D_LEGALIZE_INPUT_DEF="$(RESULTS_DIR)/4_cts_3d_owner_legal.def" CTS3D_LEGALIZE_OUTPUT_DEF="$(RESULTS_DIR)/4_cts.def" CTS3D_LEGALIZE_DIRTY_FILE="$(CTS3D_WORK_DIR)/dirty_$(COVER_LAYER).tcl" CTS3D_WRITE_CANONICAL=1 $(TIME_CMD) $(OPENROAD_CMD) $(SCRIPTS_3DCTS_DIR)/cts_3d_finalize_tier.tcl)
	@rm -f -- "$(RESULTS_DIR)/4_cts.incomplete"

.PHONY: ord-route-global
ord-route-global:
	@echo "[ORD] Global route"
	@$(call _mkstdirs)
	$(call _start_ord_checkpoint,4_cts,5_1_grt)
	$(call _run_with_tmp_log,$(LOG_DIR)/5_1_grt.log,LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/global_route.tcl)
	$(call _finish_ord_checkpoint,5_1_grt)

.PHONY: ord-route-detail
ord-route-detail:
	@echo "[ORD] Detailed route"
	@$(call _mkstdirs)
	$(call _start_ord_checkpoint,5_1_grt,5_route)
	$(call _run_with_tmp_log,$(LOG_DIR)/5_2_route.log,LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/detail_route.tcl)
	$(call _finish_ord_checkpoint,5_route)

.PHONY: ord-route
ifeq ($(ROUTE_BACKEND),native)
ord-route:
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) SKIP_INCREMENTAL_REPAIR="$(SKIP_INCREMENTAL_REPAIR)" ord-route-global
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) ord-route-detail
else ifeq ($(ROUTE_BACKEND),f3dgr)
ord-route: ord-route-f3dgr
else
ord-route:
	@echo "[ERROR] ROUTE_BACKEND must be native or f3dgr, got '$(ROUTE_BACKEND)'" >&2; exit 1
endif

# Diagnostic only. Keep CTS and any existing 5_route intact.
.PHONY: ord-f3dgr-guides
ord-f3dgr-guides:
	@mkdir -p "$(F3DGR_WORK_ROOT)"
	@set -e; diag=$$(mktemp -d "$(F3DGR_WORK_ROOT)/guides-XXXXXXXX"); \
	  test ! -e "$(RESULTS_DIR)/4_cts.incomplete"; \
	  mkdir "$$diag/input"; \
	  cp "$(RESULTS_DIR)"/4_cts.{def,v,sdc} "$$diag/input/"; \
	  $(PYTHON_EXE) "$(SCRIPTS_3DROUTE_DIR)/run_f3dgr.py" --guides-only --physical \
	    --input "$$diag/input" --output "$$diag/output" --work-dir "$$diag/run" \
	    --platform "$(PLATFORM)" --design "$(DESIGN_NICKNAME)"

# The launcher uses the same resolved dependencies before cleaning a variant.
.PHONY: ord-check-f3dgr
ord-check-f3dgr:
	@$(PYTHON_EXE) "$(SCRIPTS_3DROUTE_DIR)/run_f3dgr.py" --check-tools --platform "$(PLATFORM)"

# GR policy and the number of detailed-routing passes are independent.
.PHONY: ord-route-f3dgr
ord-route-f3dgr: ord-check-f3dgr
	@echo "[ORD] F3DGR mode=$(F3DGR_MODE) metal_sharing=$(F3DGR_METAL_SHARING) repair=$(F3DGR_REPAIR) incremental=$(F3DGR_INCREMENTAL) TritonRoute=$(F3DGR_DRT_MODE)"
	@$(call _mkstdirs)
	$(call _start_checkpoint,4_cts,5_route,5_1_grt $(call _ord_after,$(ord_checkpoints),5_route))
	$(call _run_with_tmp_log,$(LOG_DIR)/5_route_f3dgr.log,$(TIME_CMD) $(PYTHON_EXE) "$(SCRIPTS_3DROUTE_DIR)/run_f3dgr.py" --input "$(RESULTS_DIR)" --output "$(RESULTS_DIR)" --platform "$(PLATFORM)" --design "$(DESIGN_NICKNAME)" --work-root "$(F3DGR_WORK_ROOT)" --drc-report "$(REPORTS_DIR)/5_route_drc.rpt" --in-place --physical)
	$(call _finish_ord_checkpoint,5_route)

.PHONY: ord-route-3d-cts
ord-route-3d-cts: export SKIP_INCREMENTAL_REPAIR := $(CTS3D_SKIP_INCREMENTAL_REPAIR)
ord-route-3d-cts: ord-route

.PHONY: ord-final
# The DEF-only final stage repeats the assembled DRC. Use the same explicit
# checker for both passes, leaving the two detailed routers unchanged.
ifeq ($(ROUTE_BACKEND),f3dgr)
ifneq ($(strip $(F3DGR_CHECK_OPENROAD)),)
ord-final: override OPENROAD_EXE := $(F3DGR_CHECK_OPENROAD)
endif
endif
ord-final:
	@echo "[ORD] final_report ..."
	@$(call _mkstdirs)
	$(call _start_ord_checkpoint,5_route,6_final)
	$(call _run_with_tmp_log,$(LOG_DIR)/6_report.log,LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/final_report.tcl)
ifneq ($(SKIP_REPORT_METRICS),1)
	@echo "[ORD] Extract eval JSON"
	@$(PYTHON_EXE) "$(EXTRACT_EVAL_METRICS_PY)" \
		--openroad-log-dir "$(LOG_DIR)" \
		--openroad-report-dir "$(REPORTS_DIR)" \
		--openroad-result-dir "$(RESULTS_DIR)" \
		--openroad-output "$(REPORTS_DIR)/openroad_eval.json"
endif
	$(call _finish_ord_checkpoint,6_final)

.PHONY: ord-3d-flow-2dpart
ord-3d-flow-2dpart:
	@echo "[ORD] 3D flow bootstrap (2D partition)"
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) ord-synth
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) ord-preplace
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) ord-tier-partition

.PHONY: ord-3d-flow
ord-3d-flow:
	@echo "[ORD] Full 3D flow from the mapped partition"
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) ord-3d-floorplan
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) ord-3d-io
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) ord-place-macro-upper
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) ord-place-macro-bottom
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) ord-3d-pdn-only
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) ord-global-place
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) ord-legalize
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) ord-design-opt
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) ord-cts
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) ord-cts-post
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) ord-route
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) ord-final

# ----- Legacy per-die placement (native 3D DP / mixed-flow experiments) -----
.PHONY: ord-place-init
ord-place-init:
	@echo "[ORD] Place init"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/3_place_init.log,LEGACY_PLACE_STAGE=$(@:ord-%=%) LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/legacy_place.tcl)

.PHONY: ord-place-init-upper
ord-place-init-upper:
	@echo "[ORD] Place init upper"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/3_place_init_upper.log,LEGACY_PLACE_STAGE=$(@:ord-%=%) LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/legacy_place.tcl)

.PHONY: ord-place-init-bottom
ord-place-init-bottom:
	@echo "[ORD] Place init bottom"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/3_place_init_bottom.log,LEGACY_PLACE_STAGE=$(@:ord-%=%) LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/legacy_place.tcl)

.PHONY: ord-place-upper
ord-place-upper:
	@echo "[ORD] Place upper"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/3_place_upper.log,LEGACY_PLACE_STAGE=$(@:ord-%=%) LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/legacy_place.tcl)

.PHONY: ord-place-bottom
ord-place-bottom:
	@echo "[ORD] Place bottom"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/3_place_bottom.log,LEGACY_PLACE_STAGE=$(@:ord-%=%) LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/legacy_place.tcl)

.PHONY: ord-3d-pdn
ord-3d-pdn:
	@echo "[ORD] 3D PDN"
	@$(call _mkstdirs)
	$(call _or,$(OPENROAD_SCRIPTS_DIR)/pdn.tcl,$(LOG_DIR)/2_6_floorplan_pdn.log)
	@cp -f $(RESULTS_DIR)/1_synth.sdc $(RESULTS_DIR)/2_floorplan.sdc
	@cp -f $(RESULTS_DIR)/2_6_floorplan_pdn.def $(RESULTS_DIR)/2_floorplan.def
	@cp -f $(RESULTS_DIR)/2_6_floorplan_pdn.v   $(RESULTS_DIR)/2_floorplan.v

.PHONY: ord-gp2lg
ord-gp2lg:
	@echo "[ORD] GP2LG handoff copy"
	@$(call _mkstdirs)
	@set -eu; prefix="$$RESULTS_DIR/$${DESIGN_NAME}_3D"; \
	test -s "$$prefix.tmp.def" && test -s "$$prefix.tmp.v" || \
	  { echo "Missing $$prefix.tmp.def or .v" >&2; exit 1; }; \
	cp -- "$$prefix.tmp.def" "$$prefix.lg.def"; \
	cp -- "$$prefix.tmp.v" "$$prefix.lg.v"

.PHONY: ord-detail-place-3d
ord-detail-place-3d:
	@echo "[ORD] True 3D detailed placement"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/3_detail_place_3d_repair.log,LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(SCRIPTS_3DDP_DIR)/detail_place_3d_repair_stage.tcl)
	$(call _run_with_tmp_log,$(LOG_DIR)/3_detail_place_3d.log,LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(SCRIPTS_3DDP_DIR)/detail_place_3d.tcl)

.PHONY: ord-legalize-upper
ifneq (,$(PIN3D_DPL_MAX_DISPLACEMENT_UPPER))
ord-legalize-upper: private export PIN3D_DPL_MAX_DISPLACEMENT := $(PIN3D_DPL_MAX_DISPLACEMENT_UPPER)
endif
ord-legalize-upper:
	@echo "[ORD] Legalize upper"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/3_5_lg_upper.log,LEGACY_LEGALIZE_TIER=upper LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/legacy_legalize.tcl)

.PHONY: ord-legalize-bottom
ifneq (,$(PIN3D_DPL_MAX_DISPLACEMENT_BOTTOM))
ord-legalize-bottom: private export PIN3D_DPL_MAX_DISPLACEMENT := $(PIN3D_DPL_MAX_DISPLACEMENT_BOTTOM)
endif
ord-legalize-bottom:
	@echo "[ORD] Legalize bottom"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/3_4_lg_bottom.log,LEGACY_LEGALIZE_TIER=bottom LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/legacy_legalize.tcl)

# ----- HotSpot -----
export FINAL_DEF ?= $(RESULTS_DIR)/6_final.def
export FINAL_V   ?= $(RESULTS_DIR)/6_final.v
export FINAL_SDC ?= $(RESULTS_DIR)/6_final.sdc
export FINAL_SPEF ?= $(RESULTS_DIR)/6_final.spef
export HOTSPOT_SCRIPTS_DIR ?= $(FLOW_HOME)/HotSpot
export MAX_T_PY         := $(HOTSPOT_SCRIPTS_DIR)/scripts/max_t.py
export DIVIDE_GRID_PY   := $(HOTSPOT_SCRIPTS_DIR)/scripts/divide_grid.py
export DIVIDE_DEF_PY    := $(HOTSPOT_SCRIPTS_DIR)/scripts/divide_def.py
export REPORT_POWER_TCL := $(HOTSPOT_SCRIPTS_DIR)/scripts/run_report_power.tcl
export MERGE_PTRACE_PY  := $(HOTSPOT_SCRIPTS_DIR)/scripts/merge_ptrace.py
export HOTSPOT_OUTPUT   := $(HOTSPOT_SCRIPTS_DIR)/scripts/output

.PHONY: ord-hotspot
ord-hotspot:
	@echo "[ORD] HotSpot"
	@echo "Starting HotSpot Thermal Analysis for design: $(DESIGN_NAME)"
	python3 $(DIVIDE_DEF_PY) -i $(FINAL_DEF) -o $(RESULTS_DIR)

	@echo "[1/8] Dividing upper DEF into grids..."
	python3 $(DIVIDE_GRID_PY) \
		-i "$(RESULTS_DIR)/6_final_upper.def" \
		-o "$(HOTSPOT_OUTPUT)" \
		-g 10 \
		--flp "floorplan1.flp" \
		--prefix "upper"

	@echo "[2/8] Running power analysis with STA for upper die..."
	LIB_FILES="$(SC_LIB_UPPER)" $(STA_EXE) $(REPORT_POWER_TCL)

	@mv "$(HOTSPOT_OUTPUT)/$(DESIGN_NAME).ptrace" "$(HOTSPOT_OUTPUT)/upper.ptrace"

	@echo "[3/8] Dividing bottom DEF into grids..."
	python3 $(DIVIDE_GRID_PY) \
		-i "$(RESULTS_DIR)/6_final_bottom.def" \
		-o "$(HOTSPOT_OUTPUT)" \
		-g 10 \
		--flp "floorplan2.flp" \
		--prefix "bottom"

	@echo "[4/8] Running power analysis with STA for bottom die..."
	LIB_FILES="$(SC_LIB_BOTTOM)" $(STA_EXE) $(REPORT_POWER_TCL)

	@mv "$(HOTSPOT_OUTPUT)/$(DESIGN_NAME).ptrace" "$(HOTSPOT_OUTPUT)/bottom.ptrace"

	python3 $(MERGE_PTRACE_PY) \
		-u "$(HOTSPOT_OUTPUT)/upper.ptrace" \
		-b "$(HOTSPOT_OUTPUT)/bottom.ptrace" \
		-o "$(HOTSPOT_OUTPUT)/test.ptrace"

	rm -f "$(HOTSPOT_OUTPUT)/upper.ptrace" "$(HOTSPOT_OUTPUT)/bottom.ptrace"

	@echo "[6/8] Creating version directory..."
	@mkdir -p "$(HOTSPOT_SCRIPTS_DIR)/examples/$(DESIGN_DIMENSION)_$(DESIGN_NAME)"
	@mkdir -p "$(HOTSPOT_SCRIPTS_DIR)/examples/thermal/"
	@chown -R $(USER):$(USER) "$(HOTSPOT_SCRIPTS_DIR)/examples/$(DESIGN_DIMENSION)_$(DESIGN_NAME)"

	@rsync -a --exclude='*/' \
		"$(HOTSPOT_SCRIPTS_DIR)/examples/thermal/" \
		"$(HOTSPOT_SCRIPTS_DIR)/examples/$(DESIGN_DIMENSION)_$(DESIGN_NAME)/"

	@cp -f "$(HOTSPOT_SCRIPTS_DIR)/scripts/output/"* \
		"$(HOTSPOT_SCRIPTS_DIR)/examples/$(DESIGN_DIMENSION)_$(DESIGN_NAME)/" 2>/dev/null || true

	@echo "Running HotSpot analysis..."
	@cd "$(HOTSPOT_SCRIPTS_DIR)/examples/$(DESIGN_DIMENSION)_$(DESIGN_NAME)/" && \
		chown -R $(USER):$(USER) ./ && \
		chmod +x run.sh && \
		./run.sh

	@mkdir -p "$(RESULTS_DIR)/hotspot_outputs"
	@rsync -a --delete \
		"$(HOTSPOT_SCRIPTS_DIR)/examples/$(DESIGN_DIMENSION)_$(DESIGN_NAME)/outputs/" \
		"$(RESULTS_DIR)/hotspot_outputs/" 2>/dev/null || true
	@chown -R $(USER):$(USER) "$(RESULTS_DIR)/hotspot_outputs"

	@rm -r "$(HOTSPOT_SCRIPTS_DIR)/examples/thermal/outputs" || true
	@mkdir -p "$(HOTSPOT_SCRIPTS_DIR)/examples/thermal/outputs"
	@chown -R $(USER):$(USER) "$(HOTSPOT_SCRIPTS_DIR)/examples/thermal/outputs"

	@echo "[8/8] Analysis completed. Results: $(RESULTS_DIR)/hotspot_outputs"

# =========================================
# ============== Cadence (cds-*) ==========
# =========================================
export GENUS_SYNTHESIS_TIMING_MARGIN_ENABLE ?= 1
export GENUS_SYNTHESIS_MAX_FANOUT ?= 64
# Empty keeps the native Genus mapping policy; 0/1 overrides it for this case.
export GENUS_USE_SCAN_SEQS_FOR_NON_DFT ?=
export GENUS_GENERIC_ARGS GENUS_MAP_ARGS GENUS_OPT_ARGS
export GENUS_SETUP_UNCERTAINTY_RATIO ?= 0.50
export GENUS_TNS_CRITICAL_RANGE_RATIO ?= 0.10
export CDS_PREPLACE_FLOORPLAN_ARGS CDS_2D_OPT_ARGS
# Accept existing preplace case settings at the Make boundary.
export CDS_2D_OPT_PLACE_ARGS ?= $(CDS_PREPLACE_ARGS)
export SKIP_CDS_2D_OPT_REPAIR ?= $(or $(SKIP_CDS_PREPLACE_REPAIR),$(SKIP_2D_OPT_REPAIR),0)

# Inspect the actual config without starting an EDA tool.
.PHONY: cds-show-config
cds-show-config: private export CONFIG_FILE := $(DESIGN_CONFIG)
cds-show-config:
	@tclsh "$(CADENCE_SCRIPTS_DIR)/show_config.tcl"

.PHONY: cds-synth
cds-synth:
	@echo "[CDS] Genus synthesis"
	@$(call _mkstdirs)
	@touch "$(RESULTS_DIR)"/{1_synth,2_1_floorplan,2_2_floorplan_io,2_3_physical_synth,partition}.incomplete
	$(call _run_with_tmp_log,$(LOG_DIR)/1_genus.log,$(TIME_CMD) $(GENUS_CMD) -overwrite -log $(LOG_DIR)/cadence_1_genus.log -f $(CADENCE_SCRIPTS_DIR)/run_genus.tcl </dev/null)
	@[[ ! -e "$(RESULTS_DIR)/1_synth.incomplete" && -s "$(RESULTS_DIR)/1_synth.v" && -s "$(RESULTS_DIR)/1_synth.sdc" ]] || { \
	  echo "[ERROR][CDS] Genus did not publish a complete netlist and SDC. See $(LOG_DIR)/1_genus.log" >&2; exit 1; \
	}

# ----- 3D-Syn coarse-grained synthesis -----
export SYN3D_COARSE_UNIT_KEEP_MODE ?= all
export SYN3D_COARSE_SYNTH_DIR ?= $(OBJECTS_DIR)/3dsyn/coarse_synth
export SYN3D_PLATFORM ?= $(3D_PLATFORM)
export SYN3D_PLATFORM_DIR ?= $(3D_PLATFORM_DIR)
export SYN3D_PER_TIER_SYNTH_DIR ?= $(OBJECTS_DIR)/3dsyn/per_tier_synth
export SYN3D_HANDOFF_DIR ?= $(OBJECTS_DIR)/3dsyn/handoff
export SYN3D_GENUS_OPT_MODE ?= normal
export SYN3D_HBT_MODEL_MODE ?= direct
export SYN3D_HBT_R_SCALE ?= 0
export SYN3D_HBT_C_SCALE ?= 0.25
# Cross-tier interconnect resistance in ohms.
export SYN3D_HBT_R_OHM ?= $(if $(filter direct,$(SYN3D_HBT_MODEL_MODE)),1.0,)
# Cross-tier interconnect capacitance in fF.
export SYN3D_HBT_C_FF ?= $(if $(filter direct,$(SYN3D_HBT_MODEL_MODE)),0.5,)
export SYN3D_BACKEND_PREPLACE_OPT ?= 1

.PHONY: cds-coarse-synth
cds-coarse-synth: prep-libs
	@echo "[CDS][3D-Syn] Coarse-grained synthesis"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/1_3dsyn_coarse_synth.log,/usr/bin/env \
	  DONT_USE_LIBS="$(DONT_USE_LIBS)" \
	  DONT_USE_SC_LIB="$(DONT_USE_SC_LIB)" \
	  LIB_SYNTH="$(DONT_USE_LIBS)" \
	  LIB_FILES="$(LIB_FILES)" \
	  LIB_DIR="$(LIB_DIR)" \
	  LEF_DIR="$(LEF_DIR)" \
	  TECH_LEF="$(TECH_LEF)" \
	  SC_LEF="$(SC_LEF)" \
	  ADDITIONAL_LEFS="$(ADDITIONAL_LEFS)" \
	  VERILOG_FILES="$(VERILOG_FILES)" \
	  SDC_FILE="$(SDC_FILE)" \
	  DESIGN_NAME="$(DESIGN_NAME)" \
	  SYNTH_ARGS="$(SYNTH_ARGS)" \
	  SYNTH_HIERARCHICAL="$(SYNTH_HIERARCHICAL)" \
	  ABC_AREA="$(ABC_AREA)" \
	  ADDER_MAP_FILE="$(ADDER_MAP_FILE)" \
	  LATCH_MAP_FILE="$(LATCH_MAP_FILE)" \
	  CLKGATE_MAP_FILE="$(CLKGATE_MAP_FILE)" \
	  MAX_UNGROUP_SIZE="$(MAX_UNGROUP_SIZE)" \
	  $(TIME_CMD) bash $(SCRIPTS_3DSYN_DIR)/coarse_synth/run_coarse_synth.sh)

.PHONY: cds-coarse-partition
cds-coarse-partition:
	@echo "[CDS][3D-Syn] Coarse-grained tier partitioning"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/2_3dsyn_coarse_partition.log,/usr/bin/env \
	  DESIGN_CONFIG="$(DESIGN_CONFIG)" \
	  ADDITIONAL_LEFS="$(ADDITIONAL_LEFS)" \
	  ADDITIONAL_LIBS="$(ADDITIONAL_LIBS)" \
	  $(TIME_CMD) bash $(SCRIPTS_3DSYN_DIR)/coarse_partition/run_cds_coarse_partition.sh)

.PHONY: ord-coarse-partition
ord-coarse-partition:
	@echo "[ORD][3D-Syn] Coarse-grained tier partitioning"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/2_3dsyn_coarse_partition.log,/usr/bin/env \
	  DESIGN_CONFIG="$(DESIGN_CONFIG)" \
	  ADDITIONAL_LEFS="$(ADDITIONAL_LEFS)" \
	  ADDITIONAL_LIBS="$(ADDITIONAL_LIBS)" \
	  $(TIME_CMD) bash $(SCRIPTS_3DSYN_DIR)/coarse_partition/run_ord_coarse_partition.sh)

.PHONY: cds-per-tier-synth
cds-per-tier-synth:
	@echo "[CDS][3D-Syn] HBT-aware per-tier synthesis"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/3_3dsyn_per_tier_synth.log,/usr/bin/env \
	  DESIGN_NAME="$(DESIGN_NAME)" \
	  SDC_FILE="$(SDC_FILE)" \
	  $(TIME_CMD) bash $(SCRIPTS_3DSYN_DIR)/per_tier_synth/run_per_tier_synth.sh)

.PHONY: cds-3dsyn-handoff
cds-3dsyn-handoff:
	@echo "[CDS][3D-Syn] Backend handoff"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/4_3dsyn_handoff.log,/usr/bin/env \
	  DESIGN_CONFIG="$(DESIGN_CONFIG)" \
	  DESIGN_NAME="$(DESIGN_NAME)" \
	  SDC_FILE="$(SDC_FILE)" \
	  SYN3D_BACKEND_PREPLACE_OPT="$(SYN3D_BACKEND_PREPLACE_OPT)" \
	  $(TIME_CMD) bash $(SCRIPTS_3DSYN_DIR)/handoff/run_cds_handoff.sh)

.PHONY: ord-3dsyn-handoff
ord-3dsyn-handoff: prep-libs
	@echo "[ORD][3D-Syn] Backend handoff"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/4_3dsyn_handoff.log,/usr/bin/env \
	  DESIGN_NAME="$(DESIGN_NAME)" \
	  SDC_FILE="$(SDC_FILE)" \
	  SYN3D_BACKEND_PREPLACE_OPT="$(SYN3D_BACKEND_PREPLACE_OPT)" \
	  $(TIME_CMD) bash $(SCRIPTS_3DSYN_DIR)/handoff/run_ord_handoff.sh)

# Each 2D target owns its checkpoint. An interrupted retry invalidates
# every downstream result, even when a previous run used the same variant.
.PHONY: cds-floorplan cds-io cds-2d-opt cds-preplace
cds-floorplan:
	@echo "[CDS] 2D floorplan"
	@$(call _mkstdirs)
	@touch "$(RESULTS_DIR)"/{2_1_floorplan,2_2_floorplan_io,2_3_physical_synth,partition}.incomplete
	@test ! -e "$(RESULTS_DIR)/1_synth.incomplete" || { echo "[ERROR][CDS] Rerun cds-synth" >&2; exit 1; }
	$(call _run_with_tmp_log,$(LOG_DIR)/2_1_floorplan.log,DESIGN_DIMENSION=2D $(TIME_CMD) $(INNOVUS_CMD) -overwrite -log $(LOG_DIR)/cadence_2_1_floorplan.log -files $(CADENCE_SCRIPTS_DIR)/innovus_2d_floorplan.tcl)
	@test ! -e "$(RESULTS_DIR)/2_1_floorplan.incomplete" || { echo "[ERROR][CDS] Incomplete pre-placement at cds-floorplan" >&2; exit 1; }

cds-io:
	@echo "[CDS] 2D IO placement"
	@$(call _mkstdirs)
	@touch "$(RESULTS_DIR)"/{2_2_floorplan_io,2_3_physical_synth,partition}.incomplete
	@test ! -e "$(RESULTS_DIR)/2_1_floorplan.incomplete" || { echo "[ERROR][CDS] Rerun cds-floorplan" >&2; exit 1; }
	$(call _run_with_tmp_log,$(LOG_DIR)/2_2_floorplan_io.log,DESIGN_DIMENSION=2D $(TIME_CMD) $(INNOVUS_CMD) -overwrite -log $(LOG_DIR)/cadence_2_2_floorplan_io.log -files $(CADENCE_SCRIPTS_DIR)/innovus_2d_io_place.tcl)
	@test ! -e "$(RESULTS_DIR)/2_2_floorplan_io.incomplete" || { echo "[ERROR][CDS] Incomplete IO placement" >&2; exit 1; }

cds-2d-opt:
	@echo "[CDS] 2D physical synthesis through preCTS"
	@$(call _mkstdirs)
	@touch "$(RESULTS_DIR)"/{2_3_physical_synth,partition}.incomplete
	@test ! -e "$(RESULTS_DIR)/2_2_floorplan_io.incomplete" || { echo "[ERROR][CDS] Rerun cds-io" >&2; exit 1; }
	$(call _run_with_tmp_log,$(LOG_DIR)/2_3_physical_synth.log,DESIGN_DIMENSION=2D $(TIME_CMD) $(INNOVUS_CMD) -overwrite -log $(LOG_DIR)/cadence_2_3_physical_synth.log -files $(CADENCE_SCRIPTS_DIR)/innovus_2d_opt.tcl)
	@grep -Fxq 'CDS_2D_OPT_COMPLETE' "$(LOG_DIR)/2_3_physical_synth.log" || { echo "[ERROR][CDS] Incomplete 2D physical synthesis" >&2; exit 1; }
	@rm -f -- "$(RESULTS_DIR)/2_3_physical_synth.incomplete"

cds-preplace:
	@$(MAKE) --no-print-directory cds-floorplan
	@$(MAKE) --no-print-directory cds-io
	@$(MAKE) --no-print-directory cds-2d-opt

.PHONY: cds-2d_flow
cds-2d_flow: private export DESIGN_DIMENSION := 2D
cds-2d_flow:
	@echo "[CDS] Innovus 2D flow"
	@$(call _mkstdirs)
	@test ! -e "$(RESULTS_DIR)/2_2_floorplan_io.incomplete" || { echo "[ERROR][CDS] Rerun cds-io" >&2; exit 1; }
	@touch "$(RESULTS_DIR)/5_route.incomplete"
	$(call _run_with_tmp_log,$(LOG_DIR)/innovus_2d_flow.log,$(TIME_CMD) $(INNOVUS_CMD) -overwrite -log $(LOG_DIR)/cadence_innovus_2d_flow.log -files $(CADENCE_SCRIPTS_DIR)/innovus_2d_flow.tcl)
	$(call _finish_cds_checkpoint,5_route,innovus_2d_flow,CDS_2D_COMPLETE)

.PHONY: cds-3d-flow-2dpart
cds-3d-flow-2dpart:
	@echo "[CDS] 3D flow bootstrap (2D partition)"
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) cds-synth
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) cds-preplace
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) cds-tier-partition

.PHONY: cds-tier-partition
cds-tier-partition:
	@echo "[CDS] Build OpenDB handoff for TritonPart"
	@$(call _mkstdirs)
	@[[ ! -e "$(RESULTS_DIR)/$(ORD_PARTITION_INPUT).incomplete" ]] || { echo "[ERROR][CDS] Rerun cds-preplace before partitioning" >&2; exit 1; }
	@touch "$(RESULTS_DIR)/partition.incomplete"
	$(call _run_with_tmp_log,$(LOG_DIR)/2_3_cds_partition_handoff.log,$(TIME_CMD) $(OPENROAD_CMD) $(OPENROAD_SCRIPTS_DIR)/cds_partition_handoff.tcl)
	@echo "[CDS] Tier partition via OpenROAD/TritonPart"
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) ord-tier-partition

.PHONY: cds-pre
cds-pre:
	@echo "[CDS] Generate 3D views via OpenROAD ord-pre"
	@[[ ! -e "$(RESULTS_DIR)/$(ORD_PARTITION_INPUT).incomplete" ]] || { echo "[ERROR][CDS] Rerun cds-preplace and cds-tier-partition before 3D mapping" >&2; exit 1; }
	@$(MAKE) --no-print-directory DESIGN_CONFIG=$(DESIGN_CONFIG) ord-pre

.PHONY: cds-3d-floorplan
cds-3d-floorplan:
	@echo "[CDS] 3D floorplan"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/2_3_floorplan_3d.log,$(TIME_CMD) $(INNOVUS_CMD) -overwrite -log $(LOG_DIR)/cadence_2_3_floorplan_3d.log -files $(CADENCE_SCRIPTS_DIR)/innovus_3d_floorplan.tcl)

.PHONY: cds-3d-io
cds-3d-io:
	@echo "[CDS] 3D IO placement"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/2_4_floorplan_io.log,$(TIME_CMD) $(INNOVUS_CMD) -overwrite -log $(LOG_DIR)/cadence_2_4_floorplan_io.log -files $(CADENCE_SCRIPTS_DIR)/innovus_3d_io_place.tcl)

.PHONY: cds-place-macro-upper
cds-place-macro-upper:
	@echo "[CDS] Macro placement upper"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/2_5_place_macro_upper.log,LEF_FILES="$(LEF_FILES_BOTTOM_COVER)" $(TIME_CMD) $(INNOVUS_CMD) -overwrite -log $(LOG_DIR)/cadence_2_5_place_macro_upper.log -files $(CADENCE_SCRIPTS_DIR)/innovus_placeMacro_upper.tcl)

.PHONY: cds-place-macro-bottom
cds-place-macro-bottom:
	@echo "[CDS] Macro placement bottom"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/2_5_place_macro_bottom.log,LEF_FILES="$(LEF_FILES_UPPER_COVER)" $(TIME_CMD) $(INNOVUS_CMD) -overwrite -log $(LOG_DIR)/cadence_2_5_place_macro_bottom.log -files $(CADENCE_SCRIPTS_DIR)/innovus_placeMacro_bottom.tcl)

# Cadence-native options. Case settings and environment values are optional.
export CDS_FLOORPLAN_ARGS CDS_MACRO_PLACE_ARGS
export CDS_PDN_UPPER_TCL ?= $(PLATFORM_DIR)/util/pdn_config_upper.tcl
export CDS_PDN_BOTTOM_TCL ?= $(PLATFORM_DIR)/util/pdn_config_bottom.tcl
export CDS_INITIAL_PLACE_ARGS CDS_GLOBAL_PLACE_ARGS CDS_GLOBAL_PLACE_NO_REPAIR_ARGS
export CDS_DESIGN_OPT_ARGS
export CDS_CTS_RECEIVE_ROOTS
export CDS_CTS_SPEC_ARGS CDS_CTS_ARGS CDS_CTS_OWNER_OPT_ARGS CDS_CTS_RECEIVE_OPT_ARGS
export CDS_ROUTE_ARGS CDS_POSTROUTE_OPT_ARGS
export CDS_TIER_FOOTPRINT_FILE CDS_PLACE_MODE_ARGS
export CDS_BUF_FOOTPRINT_UPPER CDS_INV_FOOTPRINT_UPPER
export CDS_BUF_FOOTPRINT_BOTTOM CDS_INV_FOOTPRINT_BOTTOM
export SKIP_CDS_INITIAL_PLACE_REPAIR ?= 0
export SKIP_CDS_GLOBAL_PLACE_REPAIR ?= 0
export SKIP_CDS_DESIGN_OPT_REPAIR ?= 0
export SKIP_CDS_DESIGN_OPT_REPAIR_DESIGN ?= 0
export SKIP_CDS_CTS_OWNER_REPAIR ?= 0
export SKIP_CDS_CTS_OWNER_REPAIR_POSTCTS ?= 0
export SKIP_CDS_CTS_RECEIVE_REPAIR ?= 0
export SKIP_CDS_POSTROUTE_REPAIR ?= 0

.PHONY: cds-3d-pdn-only
cds-3d-pdn-only:
	@echo "[CDS] 3D PDN (bottom then upper)"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/2_6_floorplan_pdn.log,LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(INNOVUS_CMD) -overwrite -log $(LOG_DIR)/cadence_2_6_floorplan_pdn.log -files $(CADENCE_SCRIPTS_DIR)/innovus_3d_pdn.tcl)

# Each stage uses one Innovus session. The grouped target also serves hybrid runs.
.PHONY: cds-global-place cds-place-init cds-global-place-rounds
cds-global-place:
	@$(MAKE) --no-print-directory DESIGN_CONFIG="$(DESIGN_CONFIG)" cds-place-init
	@$(MAKE) --no-print-directory DESIGN_CONFIG="$(DESIGN_CONFIG)" cds-global-place-rounds

cds-place-init:
	@echo "[CDS] Initial placement (bottom, upper, bottom)"
	@$(call _mkstdirs)
	$(call _start_checkpoint,2_floorplan,3_place_init,3_legalize 3_place)
	$(call _run_with_tmp_log,$(LOG_DIR)/3_place_init.log,LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(INNOVUS_CMD) -overwrite -log $(LOG_DIR)/cadence_innovus_place_init.log -files $(CADENCE_SCRIPTS_DIR)/innovus_3d_initial_place.tcl)
	$(call _finish_cds_checkpoint,3_place_init,3_place_init,CDS_PLACEMENT_COMPLETE)

cds-global-place-rounds:
	@echo "[CDS] Global placement ($(OUTER_ITERATIONS) upper/bottom rounds)"
	@$(call _mkstdirs)
	$(call _start_checkpoint,3_place_init,3_legalize,3_place)
	$(call _run_with_tmp_log,$(LOG_DIR)/3_global_place.log,LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(INNOVUS_CMD) -overwrite -log $(LOG_DIR)/cadence_innovus_global_place.log -files $(CADENCE_SCRIPTS_DIR)/innovus_3d_global_place.tcl)
	$(call _finish_cds_checkpoint,3_legalize,3_global_place,CDS_PLACEMENT_COMPLETE)

# Either tool can run DesignOpt from the same legalized placement.
.PHONY: cds-design-opt
cds-design-opt:
	@echo "[CDS] Design optimization (upper then bottom)"
	@$(call _mkstdirs)
	$(call _start_checkpoint,3_legalize,3_place)
	$(call _run_with_tmp_log,$(LOG_DIR)/3_design_opt.log,LEF_FILES="$(LEF_FILES)" $(TIME_CMD) $(INNOVUS_CMD) -overwrite -log $(LOG_DIR)/cadence_innovus_3d_design_opt.log -files $(CADENCE_SCRIPTS_DIR)/innovus_3d_design_opt.tcl)
	$(call _finish_cds_checkpoint,3_place,3_design_opt,CDS_PLACEMENT_COMPLETE)

.PHONY: cds-cts
cds-cts:
	@echo "[CDS] CTS (owner-tree -> receive-opt -> finalize)"
	@$(call _mkstdirs)
	@$(MAKE) --no-print-directory DESIGN_CONFIG="$(DESIGN_CONFIG)" cds-cts-owner-tree
	@$(MAKE) --no-print-directory DESIGN_CONFIG="$(DESIGN_CONFIG)" cds-cts-receive-opt
	@$(MAKE) --no-print-directory DESIGN_CONFIG="$(DESIGN_CONFIG)" cds-cts-finalize
	@$(MAKE) --no-print-directory DESIGN_CONFIG="$(DESIGN_CONFIG)" cds-cts-logs

.PHONY: cds-cts-logs
cds-cts-logs:
	@set -e; cd "$(LOG_DIR)"; \
	for log in 4_0_cts_owner_tree.log 4_1_cts_receive_opt.log 4_3_cts_finalize.log; do \
		if [[ -f "$$log" ]]; then cat "$$log"; fi; \
	done > 4_1_cts.log
	@set -e; cd "$(LOG_DIR)"; \
	for stage in owner_tree receive_opt finalize; do \
		log="cadence_innovus_3d_cts_$$stage.log"; \
		if [[ -f "$$log" ]]; then cat "$$log"; fi; \
	done > cadence_innovus_3d_cts.log

# Internal staged CTS targets. The public interface should stay cds-cts.
.PHONY: cds-cts-owner-tree
cds-cts-owner-tree:
	@echo "[CDS] CTS owner-tree (LEF/COVER: LEF_FILES_CTS_OWNER)"
	@$(call _mkstdirs)
	$(call _start_checkpoint,3_place,4_0_cts_owner_tree,4_1_cts_receive_opt 4_cts)
	$(call _run_with_tmp_log,$(LOG_DIR)/4_0_cts_owner_tree.log,LEF_FILES="$(LEF_FILES_CTS_OWNER)" COVER_LAYER="$(COVER_LAYER)" $(TIME_CMD) $(INNOVUS_CMD) -overwrite -log $(LOG_DIR)/cadence_innovus_3d_cts_owner_tree.log -files $(CADENCE_SCRIPTS_DIR)/innovus_3d_cts_owner_tree.tcl)
	$(call _finish_cds_checkpoint,4_0_cts_owner_tree,4_0_cts_owner_tree,CDS_CTS_COMPLETE)

.PHONY: cds-cts-receive-opt
cds-cts-receive-opt:
	@echo "[CDS] CTS receive-opt (LEF/COVER: LEF_FILES_CTS_RECEIVE)"
	@$(call _mkstdirs)
	$(call _start_checkpoint,4_0_cts_owner_tree,4_1_cts_receive_opt,4_cts)
	$(call _run_with_tmp_log,$(LOG_DIR)/4_1_cts_receive_opt.log,LEF_FILES="$(LEF_FILES_CTS_RECEIVE)" COVER_LAYER="$(COVER_LAYER)" $(TIME_CMD) $(INNOVUS_CMD) -overwrite -log $(LOG_DIR)/cadence_innovus_3d_cts_receive_opt.log -files $(CADENCE_SCRIPTS_DIR)/innovus_3d_cts_receive_opt.tcl)
	$(call _finish_cds_checkpoint,4_1_cts_receive_opt,4_1_cts_receive_opt,CDS_CTS_COMPLETE)

.PHONY: cds-cts-finalize
cds-cts-finalize:
	@echo "[CDS] CTS finalize (LEF/COVER: LEF_FILES_CTS_FINALIZE)"
	@$(call _mkstdirs)
	$(call _start_checkpoint,4_1_cts_receive_opt,4_cts)
	$(call _run_with_tmp_log,$(LOG_DIR)/4_3_cts_finalize.log,LEF_FILES="$(LEF_FILES_CTS_FINALIZE)" COVER_LAYER="$(COVER_LAYER)" $(TIME_CMD) $(INNOVUS_CMD) -overwrite -log $(LOG_DIR)/cadence_innovus_3d_cts_finalize.log -files $(CADENCE_SCRIPTS_DIR)/innovus_3d_cts_finalize.tcl)
	$(call _finish_cds_checkpoint,4_cts,4_3_cts_finalize,CDS_CTS_COMPLETE)

.PHONY: cds-tiered-postroute-eco
cds-tiered-postroute-eco:
	@echo "[CDS] Route and tiered postRoute ECO (receive -> owner -> full-stack ENC)"
	@$(call _mkstdirs)
	@$(MAKE) --no-print-directory DESIGN_CONFIG="$(DESIGN_CONFIG)" cds-route-only
	@$(MAKE) --no-print-directory DESIGN_CONFIG="$(DESIGN_CONFIG)" cds-postroute-receive
	@$(MAKE) --no-print-directory DESIGN_CONFIG="$(DESIGN_CONFIG)" cds-postroute-owner
	@cat $(LOG_DIR)/5_0_route.log $(LOG_DIR)/5_1_postroute_receive.log $(LOG_DIR)/5_2_postroute_owner.log $(LOG_DIR)/5_3_postroute_finalize.log > $(LOG_DIR)/5_route.log
	@cat $(LOG_DIR)/cadence_innovus_3d_route_only.log $(LOG_DIR)/cadence_innovus_3d_postroute_receive.log $(LOG_DIR)/cadence_innovus_3d_postroute_owner.log > $(LOG_DIR)/cadence_innovus_3d_route.log

# A profile names the upper pin and cut layers. Staged ECO cannot retain access anchors.
export CDS_PIN_ACCESS_PROFILE ?= $(PLATFORM_DIR)/pin_access/profile.json
ifneq (,$(filter cds-route-only cds-tiered-postroute-eco,$(MAKECMDGOALS)))
  export CDS_PIN_ACCESS ?= 0
else
  export CDS_PIN_ACCESS ?= 1
endif
export CDS_ROUTE_USE_AUTO_VIA ?= 1
export CDS_ROUTE_SI_DRIVEN ?= 1
export CDS_PIN_ACCESS_ITERATIONS ?= 1
export CDS_PIN_ACCESS_REROUTE_CLOCKS ?= 0
export CDS_PIN_ACCESS_ROUTE_ARGS
export SKIP_CDS_ROUTE_REPAIR ?= 0
export CDS_ROUTE_DRC_ECO ?= 1
.PHONY: cds-route
cds-route:
	$(call _require_checkpoint,4_cts)
ifeq ($(CDS_PIN_ACCESS),1)
	@echo "[CDS] Upper-tier pin access, anchor mapping and full routing"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/5_route.log,LEF_FILES="$(LEF_FILES_ROUTE)" $(TIME_CMD) bash "$(CADENCE_SCRIPTS_DIR)/pin_access/run.sh")
else ifeq ($(CDS_PIN_ACCESS),0)
	@echo "[CDS] Single-pass route"
	@$(call _mkstdirs)
	@touch "$(RESULTS_DIR)/5_route.incomplete"
	$(call _run_with_tmp_log,$(LOG_DIR)/5_route.log,CDS_ROUTE_OUTPUT=final LEF_FILES="$(LEF_FILES_ROUTE)" $(TIME_CMD) $(INNOVUS_CMD) -overwrite -log $(LOG_DIR)/cadence_innovus_3d_route.log -files $(CADENCE_SCRIPTS_DIR)/innovus_3d_route.tcl)
	$(call _finish_cds_checkpoint,5_route,5_route,CDS_ROUTE_COMPLETE)
else
	@echo "[ERROR][CDS] CDS_PIN_ACCESS must be 0 or 1" >&2; exit 1
endif

# Staged routing starts from 4_cts. It cannot preserve the Layer-Flip anchors.
.PHONY: cds-route-only
cds-route-only:
ifneq ($(CDS_PIN_ACCESS),0)
	@echo "[ERROR][CDS] Tiered postRoute ECO requires CDS_PIN_ACCESS=0. Use cds-route for Layer-Flip." >&2; exit 1
endif
	@echo "[CDS] Route only (LEF/COVER: LEF_FILES_ROUTE_ONLY)"
	@$(call _mkstdirs)
	$(call _start_checkpoint,4_cts,5_0_route,5_1_postroute_receive)
	@touch "$(RESULTS_DIR)/5_route.incomplete" "$(RESULTS_DIR)/5_2_postroute_owner.incomplete"
	$(call _run_with_tmp_log,$(LOG_DIR)/5_0_route.log,CDS_ROUTE_OUTPUT=staged LEF_FILES="$(LEF_FILES_ROUTE_ONLY)" $(TIME_CMD) $(INNOVUS_CMD) -overwrite -log $(LOG_DIR)/cadence_innovus_3d_route_only.log -files $(CADENCE_SCRIPTS_DIR)/innovus_3d_route.tcl)
	$(call _finish_cds_checkpoint,5_0_route,5_0_route,CDS_ROUTE_COMPLETE)

.PHONY: cds-postroute-receive
cds-postroute-receive:
	@echo "[CDS] PostRoute receive (LEF/COVER: LEF_FILES_POSTROUTE_RECEIVE)"
	@$(call _mkstdirs)
	$(call _start_checkpoint,5_0_route,5_1_postroute_receive)
	@touch "$(RESULTS_DIR)/5_route.incomplete" "$(RESULTS_DIR)/5_2_postroute_owner.incomplete"
	$(call _run_with_tmp_log,$(LOG_DIR)/5_1_postroute_receive.log,CDS_POSTROUTE_ROLE=receive LEF_FILES="$(LEF_FILES_POSTROUTE_RECEIVE)" $(TIME_CMD) $(INNOVUS_CMD) -overwrite -log $(LOG_DIR)/cadence_innovus_3d_postroute_receive.log -files $(CADENCE_SCRIPTS_DIR)/innovus_3d_postroute.tcl)
	$(call _finish_cds_checkpoint,5_1_postroute_receive,5_1_postroute_receive,CDS_ROUTE_COMPLETE)

.PHONY: cds-postroute-owner
cds-postroute-owner:
	@echo "[CDS] PostRoute owner (LEF/COVER: LEF_FILES_POSTROUTE_OWNER)"
	@$(call _mkstdirs)
	$(call _start_checkpoint,5_1_postroute_receive,5_2_postroute_owner)
	@touch "$(RESULTS_DIR)/5_route.incomplete"
	$(call _run_with_tmp_log,$(LOG_DIR)/5_2_postroute_owner.log,CDS_POSTROUTE_ROLE=owner LEF_FILES="$(LEF_FILES_POSTROUTE_OWNER)" $(TIME_CMD) $(INNOVUS_CMD) -overwrite -log $(LOG_DIR)/cadence_innovus_3d_postroute_owner.log -files $(CADENCE_SCRIPTS_DIR)/innovus_3d_postroute.tcl)
	$(call _finish_cds_checkpoint,5_2_postroute_owner,5_2_postroute_owner,CDS_ROUTE_COMPLETE)
	@$(MAKE) --no-print-directory DESIGN_CONFIG="$(DESIGN_CONFIG)" cds-postroute-finalize

.PHONY: cds-postroute-finalize
cds-postroute-finalize:
	@echo "[CDS] Publish the post-route ENC with both tiers visible"
	@$(call _mkstdirs)
	$(call _require_checkpoint,5_2_postroute_owner)
	@touch "$(RESULTS_DIR)/5_route.incomplete"
	$(call _run_with_tmp_log,$(LOG_DIR)/5_3_postroute_finalize.log,LEF_FILES="$(LEF_FILES_ROUTE)" $(TIME_CMD) $(INNOVUS_CMD) -overwrite -log $(LOG_DIR)/cadence_innovus_3d_postroute_finalize.log -files $(CADENCE_SCRIPTS_DIR)/innovus_3d_postroute_finalize.tcl)
	$(call _finish_cds_checkpoint,5_route,5_3_postroute_finalize,CDS_ROUTE_COMPLETE)

.PHONY: cds-final
cds-final:
	@echo "[CDS] Final"
	@$(call _mkstdirs)
	@if [[ "$(DESIGN_DIMENSION)" == "2D" && ! -f "$(RESULTS_DIR)/5_route.sdc" ]]; then \
		echo "[CDS] Publish 2D final SDC: 1_synth.sdc -> 5_route.sdc"; \
		cp -f "$(RESULTS_DIR)/1_synth.sdc" "$(RESULTS_DIR)/5_route.sdc"; \
	fi
	$(call _run_with_tmp_log,$(LOG_DIR)/6_final.log,$(TIME_CMD) $(INNOVUS_CMD) -overwrite -log $(LOG_DIR)/cadence_innovus_3d_final.log -files $(CADENCE_SCRIPTS_DIR)/innovus_3d_final.tcl)
	@echo "[CDS] Extract eval JSON"
	@$(PYTHON_EXE) "$(EXTRACT_EVAL_METRICS_PY)" \
		--innovus-summary "$(LOG_DIR)/innovus_final_summary.txt" \
		--innovus-output "$(REPORTS_DIR)/innovus_eval.json"

# cds-final can evaluate an external SPEF. cds-restore uses the native RC corners.
export CDS_FINAL_SPEF
export CDS_SI_AWARE ?= 1
export CDS_FINAL_RC_MODE ?= native
# Never consume a previous 5_route checkpoint after a failed retry.
.PHONY: cds-check-route
cds-check-route:
	@[[ ! -e "$(RESULTS_DIR)/5_route.incomplete" ]] || { echo "[ERROR][CDS] Rerun cds-route before evaluating the route" >&2; exit 1; }

cds-restore cds-final: cds-check-route
.PHONY: cds-restore
cds-restore:
	@echo "[CDS] Restore"
	@$(call _mkstdirs)
	$(call _run_with_tmp_log,$(LOG_DIR)/6_final-re.log,$(TIME_CMD) $(INNOVUS_CMD) -overwrite -log $(LOG_DIR)/cadence_innovus_3d_restore.log -files $(CADENCE_SCRIPTS_DIR)/innovus_3d_restore.tcl)
	@echo "[CDS] Extract eval JSON"
	@$(PYTHON_EXE) "$(EXTRACT_EVAL_METRICS_PY)" \
		--innovus-summary "$(LOG_DIR)/innovus_final_summary.txt" \
		--innovus-output "$(REPORTS_DIR)/innovus_eval.json"

.PHONY: clean_all
clean_all:
	@set -eu; \
	for component in "$$WORK_PLATFORM" "$$DESIGN_NICKNAME" "$$FLOW_VARIANT"; do \
	  [[ "$$component" =~ ^[[:alnum:]_][[:alnum:]_.+-]*$$ ]] || \
	    { echo "Invalid clean_all path component '$$component'" >&2; exit 1; }; \
	done; \
	check_dir() { \
	  local base="$$WORK_HOME/$$1" expected; \
	  expected="$$base/$$WORK_PLATFORM/$$DESIGN_NICKNAME/$$FLOW_VARIANT"; \
	  [[ "$$2" == "$$expected" && ! -L "$$base/$$WORK_PLATFORM" && ! -L "$${expected%/*}" ]] || \
	    { echo "Refusing clean_all outside $$expected ($$2)" >&2; exit 1; }; \
	}; \
	check_dir results "$$RESULTS_DIR"; check_dir logs "$$LOG_DIR"; \
	check_dir objects "$$OBJECTS_DIR"; check_dir reports "$$REPORTS_DIR"; \
	echo "[flow] Cleaning $$WORK_PLATFORM/$$DESIGN_NICKNAME/$$FLOW_VARIANT"; \
	rm -rf -- "$$RESULTS_DIR" "$$LOG_DIR" "$$OBJECTS_DIR" "$$REPORTS_DIR"

# -------- HotSpot (reuse the OpenROAD variables) --------
.PHONY: cds-hotspot
cds-hotspot: ord-hotspot

# Default target
.DEFAULT_GOAL := ord-versions
