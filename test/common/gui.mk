# Loaded only by open_gui.sh. No dependency may build or clean a checkpoint.
.PHONY: open-gui
open-gui:
ifeq ($(USE_FLOW),openroad)
	@test -n "$(OPENROAD_EXE)" || { echo "Set OPENROAD_EXE or load OpenROAD" >&2; exit 1; }
	@LEF_FILES="$(LEF_FILES)" "$(OPENROAD_EXE)" -no_init -threads "$(NUM_CORES)" "$(OPENROAD_SCRIPTS_DIR)/open_gui.tcl"
else ifeq ($(USE_FLOW),cadence)
	@test -n "$(INNOVUS_EXE)" || { echo "Set INNOVUS_EXE or load Innovus" >&2; exit 1; }
	@LEF_FILES="$($(GUI_LEF_VIEW))" "$(INNOVUS_EXE)" -64 -log "$(GUI_LOG)" -files "$(CADENCE_SCRIPTS_DIR)/open_gui.tcl"
else
	$(error Unknown GUI tool $(USE_FLOW))
endif
