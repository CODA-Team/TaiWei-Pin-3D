# Pin3D F3DGR adapter

Use TaiWei-Pin-3D `Union` with [OpenROAD-Research `pesudo-3d`](https://github.com/ieee-ceda-datc/OpenROAD-Research/tree/pesudo-3d/src/3dgr).
The flow repository owns the CTS exchange, repair policy and physical checks.
OpenROAD-Research implements joint routing and the timing bridge in `src/3dgr`
and layer isolation in `src/drt`. One CMake build supplies the tools.

TaiWei defaults to `ROUTE_BACKEND=native`. When selecting `ROUTE_BACKEND=f3dgr`,
the defaults are `F3DGR_MODE=joint`, `F3DGR_METAL_SHARING=1`, `F3DGR_REPAIR=1`,
and `F3DGR_INCREMENTAL=0`. After two full joint solves, the mixed
`asap7_nangate45_3D` platform defaults to `F3DGR_DRT_MODE=split`. Both
homogeneous platforms default to `F3DGR_DRT_MODE=stack`.
An explicit `SKIP_GRT_REPAIR=1`
disables repair and the second solve. Combining it with an explicit
`F3DGR_REPAIR=1` is an error. Selecting `F3DGR_MODE=fixed` defaults to split
DRT with repair and metal sharing disabled. Use a **new variant**
for each experiment.

## Joint timing-driven routing

The integrated engine derives from [F3DGR main-new at 6be9f205](https://github.com/westerio/F3DGR/tree/6be9f205ab711cb3f595ba5d5d159e96c0664386).
The external input remains the portable CTS triple. One OpenROAD process loads
the full design, SDC and platform RC data. Real pins belong to the original
unsplit STA net. The two geometric HBT terminals have no Liberty buffers.
F3DGR sees both dies, explicitly paired subnets and a legal seed per cut net.
Its input HBT planner and timing-driven initial tree search can change the
seed, including a retry after timing refresh. Grouped pattern and sparse maze
routing and physical layer assignment run according to demand. A clean
pattern pass can leave no maze work. The adapter checks the resulting HBT
positions as a batch, then builds die-local guides from the routed trees.
TritonRoute owns exact pin access and track assignment.

Locality is determined from the selected pin access points in the joint
engine. If all pins of an unsplit net share one GCell on one die, they need
no inter-cell route. Pins on different physical layers retain their selected
layers. Each required adjacent-layer connection appears in `engine/joint.out`
and feeds the GR timing estimate. For example, `0 115 2 1 115 2` connects M1
and M2 at GCell (115, 2). Guide export checks that every pin reaches the
tree. TritonRoute chooses the actual tracks and via locations.

For same-layer local nets the engine sends the selected GCell in
`engine/joint.out.points`. The fields are the input subnet ID, zero-based
joint layer, X and Y. Guide export checks the record count against
`PIN3D_LOCAL_POINTS` and the point against every terminal. Choosing another
common cell could put the guide in a different cell from the RC tree.
The `joint.out.local` common-M1 file is only needed for older adapter outputs.
Each full pass repeats locality classification after selecting pin access.
A net that spans two cells following repair returns to global routing.

The engine tracks individual rectangular sites in database units, with
independent X and Y pitches, a blocked-site mask and unique ownership
even when multiple sites share one GCell. Routing groups use each die's
physical layers, wire RC and cut RC. A missing layer has zero supply.
The final timing callback binds the physical RC trees after layer assignment
and route changes. It must cover every parent net. Incomplete trees, stale
timing and missing parents stop the run.

A zero initial setup price is valid only for a constrained, violation-free
setup snapshot with zero TNS, nonnegative finite worst slack and positive
finite reference HPWL. The engine still updates timing and checks RC.
Final extracted STA is a separate check.

### Metal sharing in joint GR

Joint solves use `F3DGR_METAL_SHARING=1` by default. The upstream
timing3d optimizer decides which eligible same-die nets benefit. It can
choose zero. A borrowed parent uses two extra bonds and three routed parts.
For example, a Bottom driver can reach a Bottom sink through a Top bridge.

```text
Bottom SN0 -- HBT A -- Top SN1 -- HBT B -- Bottom SN2
```

The two home parts partition the original terminals. The driver stays on
SN0. SN1 has only the two HBT terminals. True mixed parents retain one
mandatory bond. The optimizer can choose one optional crossing per GCell,
using its first free physical site in (X,Y) order after mandatory moves.
A cell may already have mandatory bonds on other sites. This is a conservative
limit of the upstream portal graph. The access and obstruction checks still
apply, including the fixed M10 landing on the mixed stack. Ordinary DRT vias can move within
the die. DRT cannot move, create or remove a bond.

Set `F3DGR_METAL_SHARING=0` for a controlled no-borrow joint run. Fixed mode
defaults to 0 and rejects 1. Inspect `engine/f3dgr_summary.json` for the
policy (`metal_sharing`), selected parents (`sharing_nets`), mandatory and
extra counts (`mandatory_hbts`, `added_hbts`) and their sum (`hbt_count`).
`engine/hbt_sharing.json` maps selected parents to GCells and terminal IDs.
With repair enabled, check these files under `pre-repair/` separately.
Only the final solve determines the physical DRT input.

### Build on Linux

Place the matching OpenROAD-Research checkout at
`ORFS-Research/tools/OpenROAD` with its submodules initialized. Install the
usual OpenROAD build dependencies, including OpenMP and Python development
headers. Run the following from the TaiWei-Pin-3D root. Set `ORFS_DIR`
beforehand if the two trees are not siblings.

```bash
export ORFS_DIR="$(cd "${ORFS_DIR:-../ORFS-Research}" && pwd)"
source ./env.sh
ord="$ORFS_DIR/tools/OpenROAD"
cmake -S "$ord" -B "$ord/build" \
  -DCMAKE_BUILD_TYPE=Release -DBUILD_PYTHON=ON \
  -DCMAKE_INSTALL_PREFIX="$ORFS_DIR/tools/install/OpenROAD"
cmake --build "$ord/build" --parallel 4
cmake --install "$ord/build"
"$OPENROAD_EXE" -version
(cd "$ord" && python3 src/3dgr/test/check_joint.py)
```

The integrated sources and FLUTE tables ship with OpenROAD-Research.
The C++ regression lives under `src/3dgr/test`. The normal installation
provides `openroad` and the fixed-site CLI `pin3d_f3dgr`.
The runner resolves these defaults before it starts routing.

| Setting | Default | Purpose |
| --- | --- | --- |
| `OPENROAD_EXE` | `$ORFS_DIR/tools/install/OpenROAD/bin/openroad` after sourcing `env.sh` | Main tool and assembled checker |
| `F3DGR_JOINT_OPENROAD` | `OPENROAD_EXE` | Joint GR and repair |
| `F3DGR_STACK_OPENROAD` | `OPENROAD_EXE` | Stack DRT |
| `OPENROAD_PYTHON_EXE` | `OPENROAD_EXE` | OpenDB adapter |
| `F3DGR_EXE` | `$ORFS_DIR/tools/install/OpenROAD/bin/pin3d_f3dgr` | Fixed-site GR only |
| `F3DGR_FLUTE_DIR` | `$ORFS_DIR/tools/OpenROAD/src/3dgr/etc` | `POST9.dat` and `POWV9.dat` |

Each setting accepts an explicit override. Direct calls to
[`run_f3dgr.py`](../run_f3dgr.py) inherit `--openroad` for joint GR, stack DRT
and Python unless a role has its own override. The adapter, joint solves
and TritonRoute use separate processes, even with a single executable.

### Run from CTS

From the TaiWei-Pin-3D root, use a private variant containing the trusted
`4_cts.def`, `4_cts.v` and `4_cts.sdc` in
`results/nangate45_3D/gcd/joint_gcd/`. Keep the original variant intact.

```bash
source ./env.sh
export DESIGN_CONFIG=designs/nangate45_3D/gcd/config.mk FLOW_VARIANT=joint_gcd
export ROUTE_BACKEND=f3dgr
make ord-route && make ord-final
```

`make ord-check-f3dgr` checks dependencies alone. `make ord-route` runs the
same preflight before the route stage. Use `F3DGR_REPAIR=0` for one joint
solve without cell edits. With repair enabled and `F3DGR_INCREMENTAL=0`,
the first full solve supplies routed RC to OpenSTA. The
[repair script](../joint_repair.tcl) runs the following sequence on the
upper die and then the bottom die.

| Phase | Operation before the RC update |
| --- | --- |
| Design | Repair electrical limits and legalize the active tier. |
| Setup | Repair setup. If hold is disabled, legalize here. |
| Hold | Repair hold and legalize the active tier. |

Each enabled phase calls `pin3d_with_repair_rc` once. It compares connected
terminals, masters, placement and orientation before and after the edits.
New or changed multi-terminal signal nets receive placement RC. Unchanged
nets retain their existing RC models. OpenSTA updates timing before the
next phase. Look for six `PIN3D_JOINT_REPAIR_RC` lines in
`pre-repair/logs/f3dgr-joint.log` with all phases enabled. A skipped phase
has no update. These updates do not run the global router.

The native tier policy permits mixed-net edits and protects inactive cells
and explicit input locks. The design's `SKIP_GRT_REPAIR_*`, `SKIP_PIN_SWAP`,
`SKIP_GATE_CLONING`, `SKIP_BUFFER_REMOVAL`, timing margins and cell exclusions
apply. Requesting repair with all phases disabled is an error. After the
last legalization, the second full GR rebuilds routes, HBT assignments,
guides and routed RC on the repaired netlist. Only this final plan supplies
fixed HBTs to DRT.

The handoff checks DEF against Verilog, preserves the original SDC, and
checks placement, supply domains, and cell tiers. Its structural proof
contracts added and removed non-inverting buffers, matches combinational
clones to equivalent original drivers and checks input permutations against
each Liberty output function. Flip-flop resizing requires an identical
state model. Unsupported edits stop the flow at the corresponding handoff. No full-chip
formal equivalence engine runs here.

`make ord-f3dgr-guides` stops after generating the selected DRT inputs in a
new diagnostic directory. It leaves the published route alone. In a complete
run, inspect `run.json`, `logs/f3dgr-joint.log`, `engine/hbt_seed.json`,
`engine/hbt_moves.json`, and `engine/f3dgr_summary.json`. With repair enabled,
`pre-repair/` holds the first pass and `repaired/` the validated checkpoint.
Run `python3 scripts_3droute/f3dgr_engine/tests/check_joint_run.py RUN` to
check layer and cut RC mapping, the mask, moves, and final callback coverage.

### Incremental joint routing

`F3DGR_INCREMENTAL=1` selects an experimental alternative to the two full
solves. Use a new variant with its own CTS triple and the joint repair
settings above.

```bash
export F3DGR_INCREMENTAL=1
make ord-f3dgr-guides
python3 -B scripts_3droute/f3dgr_engine/tests/check_incremental_run.py /path/to/run
```

For an end-to-end run use `make ord-route && make ord-final` in place of
the guide diagnostic. The experimental sequence runs one full GR, then upper
design, upper setup/hold, bottom design and bottom setup/hold. Each enabled
phase ends with tier legalization, a checked DEF/Verilog/SDC checkpoint,
a joint route refresh and updated whole-design STA. Setup and hold share
one legalization and route refresh per tier. Each has its own RC update.
Each route refresh loads a new OpenROAD process. This has an export and reload cost even when no net changed.

* A net becomes active if it is new, its endpoints, cell masters, geometry
  or routing properties changed, it lost a bond site or it used a resource
  whose supply decreased. The old demand of deleted nets is removed.
  Retained routes reserve their wire and via landing demand. Pin identities
  survive OpenDB and subnet renumbering.
* The solver receives active nets. Existing active crossings start at their
  last legal site and can move. Active borrowing nets may drop or replace
  their excursions. A retained net keeps its terminals, HBTs, physical
  segments, guides and passive RC. A new mandatory crossing takes priority
  over an optional excursion when sites run out.
* After loading the legalized graph, replay retained RC trees by parent and
  real pin name. Invoke F3DGR for the active paths and inject the new trees
  into the same STA graph. The solver uses full-stack setup timing.
  Hold repair remains an OpenROAD operation. An empty update replays every
  retained tree without calling the route solver.
* New or worse overflow on an edge shared with retained wires releases the
  affected neighbors for one retry. If the new conflict persists, perform one
  full solve from the same input. Keep superseded attempts in `candidate-N`.
  Invalid checkpoints, missing RC, tool failures and physical violations
  stop the flow. This policy does not promise zero GR overflow.
* The initial stage is `pre-repair/`. Intermediate stages are named
  `before-<phase>/`. The last refresh lives at the run root. Inspect
  `run.json`, `engine/incremental.json` and `engine/hbt_moves.json`.
  `joint.out` is the raw solver output for active nets. `joint.routes`
  contains the merged routes. The independent audit checks input hashes,
  actual segments, all fixed sites, sharing pairs and per-parent RC trees.
  Its result covers global routing. Detailed routing, geometry, RCX and
  final timing still require the usual downstream checks.

### Union checkpoints

The full launcher replaces the native global and detail targets with
`ord-route-f3dgr`. The `ord-route` Make alias selects the same backend.
There is no native `5_1_grt` resume point in this path. The `5_route`
manifest names the restored DEF, Verilog and SDC. Neither a temporary
split-net ODB nor a stale native route ODB is published. When stage metrics
are enabled, they use a private SPEF from the restored DEF. Run `ord-final`
to get the normal `6_final` database, SPEF, timing reports and manifests.
Use the same backend and checker settings for both stages.

## Split DRT

After the last joint GR solve, the adapter writes separate DEF and guide
files under `dies/bottom` and `dies/top`. Each HBT becomes a pair of fixed
ports at the same physical coordinates. The mixed platform uses an 800 × 800 nm
M10 pad and a 70 × 32 nm M6_m pad. The top pad satisfies minimum area after
the temporary port is removed. Each die runs TritonRoute on its own subnets.
Both private views load the merged LEF. In mixed joint mode, both router
processes must confirm the M10/M6_m barrier to exclude cross-tier via access.
The adapter checks ownership, geometry, layers, signal types, NDRs and wire
connectivity before restoring the real HBT vias. Both runs must have zero
DRCs. Assembly, merged DRC, RCX and physical handoff checks still apply.

The shared GR grid on the mixed platform is 1.89 µm. The bottom DRT grid
uses 15 M2 pitches (2.85 µm). The top DRT grid uses four 270 nm M2_m
track periods (1.08 µm). The last full tile absorbs the remainder at the
die boundary. The adapter restores the intended grid after `read_guides`,
which can infer a larger pitch from multi-tile rectangles. Check the
`DRT-0176` and `DRT-0177` records in each routing log for the actual grid.

## Single-pass stack DRT

Set `F3DGR_DRT_MODE=stack` for a single multithreaded TritonRoute run.
The same installed OpenROAD binary runs the earlier joint solve and this
separate DRT invocation. The [CTS example](#run-from-cts) selects stack
mode. The launcher checks the routing barrier before GR and verifies its
activation during DRT.

1. After the final GR solve, Pin3D writes one `stack/input.def`, one
   `stack/route.guide` and a temporary `stack/hbt.lef`. Each HBT becomes a
   fixed instance with separate BOT and TOP pins. The two subnets have
   distinct names. The common DRT grid uses the finer of the two configured
   pitches. A Top pitch override can therefore change both sets of windows.
2. The routing barrier in OpenROAD's `src/drt` takes its boundary from
   the platform profile. The bounds are M10/M9_m for Nangate45, HBM_B/HBM_T
   for ASAP7 and M10/M6_m for the mixed stack. Pin access, guide processing,
   track assignment and maze routing cannot add a crossing at this boundary.
   M9 and M10 are available to bottom-die routing. The
   launcher requires the activation marker in `logs/route-stack.log` and
   checks the DEF again. Stock TritonRoute cannot substitute for this binary.
3. The assembler checks each subnet's pins, NDR, routing layers, fixed
   HBT positions and ownership. It restores parent nets, real technology
   vias and reserved landing metal in the original database. A minimum-area
   landing is reserved before GR when the via enclosure alone is too small.
   Wire ends flush with a pad edge can extend to its center within the pad.
   At straight junctions the DEF writer avoids re-encoding a fully covered
   metal shape as an overlapping branch. The final design contains no proxy cells.
4. `assembly.json` records the checked subnets, physical bonds and landing
   adjustments. The reloaded DEF must pass physical connectivity, DRC,
   RCX and the normal Make handoff before publication. `ord-final` extracts
   and evaluates the restored design. Timing closure is a separate result.

For the isolation controls, run the following from TaiWei-Pin-3D.
Each test needs a fresh work directory. The first test can also compare
a reference build with `--reference /path/to/reference/openroad`.

```bash
python3 scripts_3droute/f3dgr_engine/tests/stack_barrier_smoke.py \
  --openroad "$OPENROAD_EXE" --work /tmp/pin3d-stack-controls --bad-env
python3 scripts_3droute/f3dgr_engine/tests/stack_hetero_smoke.py \
  --openroad "$OPENROAD_EXE" --work /tmp/pin3d-stack-hetero
```

### Model limits

The common GR grid uses the finer DRT pitch. Guides snap outward onto
the grid of each DRT invocation. Top M1 pins project to M2_m in the routing
graph and regain actual pin rectangles in materialization. This omits
the final detailed access geometry from early RC. The mixed-die profile
includes M8, M9 and M10 as distinct levels. Only the HBT is fixed. Its
via8 and via9 access paths are routed as needed. The available RC data supplies no independent
HBT pad capacitance. Treat early STA as an estimate and use the final extracted
report for timing. This mode adds no RDL, permits one mandatory HBT per
mixed net and requires a rectangular lattice with both axes populated.
Detailed routing still has to find legal access to the selected sites.
The implementation does not enable contest-only guide refinement or a
separate legacy post-maze HBT relocation pass.

## Fixed-site routing

OpenROAD's normal CMake build installs the fixed-mode CLI alongside
`openroad`. The Python front end calls the CLI once per die. Its command
line has the following form with the default installation.

```bash
"$ORFS_DIR/tools/install/OpenROAD/bin/pin3d_f3dgr" \
  INPUT OUTPUT "$ORFS_DIR/tools/OpenROAD/src/3dgr/etc" THREADS
```

The embedded API supports a single invocation per process. Each invocation sees
one tier with no interface resources. This prevents borrowing metal on another
die. Pin3D assigns HBT sites and passes each fixed endpoint as one access point
on its local access layer. The router sees its GCell. The physical terminal
remains at the exact DBU location in the per-die design. This mode performs
congestion-driven routing with the caller's per-edge capacity estimates. It has
no live OpenSTA callbacks and does not run F3DGR HBT relocation or timing3d.

### Fixed-mode exchange format

Both files use whitespace-delimited tokens. All layer and GCell indices are
zero based. The first layer is M1, used for pin access. F3DGR routes horizontal
and vertical wires on subsequent layers. Layer order starts at the device side
on each die.

* The input header is `PIN3D_F3DGR_V1 DBU_PER_MICRON NX NY NLAYER NNET`.
* Supply NX−1 X and NY−1 Y distances between neighboring GCell centers in DBU.
* For each layer, supply `NAME DIR WIDTH_DBU SPACING_DBU MINLEN_UM R_PER_SQ C_PER_SQ`
  and NX × NY nonnegative capacities indexed by `x * NY + y`.
  Direction 0 uses the edge toward +X and direction 1 toward +Y.
  Set capacities on outward boundary edges to zero.
* For each net, supply `NAME NPIN` and one `NAP L X Y [L X Y ...]` per pin.
  Names must be unique and contain no spaces. Put the driver first and list
  the preferred access point first for each terminal.
* The output starts with `PIN3D_ROUTES_V1 NNET`. Each input net appears in
  order as `NAME NSEG`, followed by NSEG rows of `L1 X1 Y1 L2 X2 Y2`.
  The front end handles local zero-segment nets in the shared GCell.

### Run fixed-site routing from CTS

Use a different private variant containing the three CTS files described
[above](#run-from-cts). Select the fixed settings explicitly if this shell
was previously configured for joint routing.

```bash
source ./env.sh
export DESIGN_CONFIG=designs/nangate45_3D/gcd/config.mk FLOW_VARIANT=f3dgr_gcd
export ROUTE_BACKEND=f3dgr F3DGR_MODE=fixed F3DGR_DRT_MODE=split NUM_CORES=8
export F3DGR_REPAIR=0 F3DGR_INCREMENTAL=0 F3DGR_METAL_SHARING=0
make ord-route F3DGR_DRT_ITERATIONS=20 && make ord-final
```

`F3DGR_EXE` and `F3DGR_FLUTE_DIR` can point to an external executable and
lookup directory. The launcher accepts 1–32 threads. The daily flow uses
`ord-route-f3dgr` and leaves the native default intact.

To measure guide generation alone, call `scripts_3droute/run_f3dgr.py` with
`--guides-only`, a clean input containing just the three
CTS files, a separate empty output directory, `--platform`, `--design`,
`--rcx-rules`, `--threads`, and repeated `--lef` arguments
in technology-first order. Point `--work-dir` at a new private directory.
The driver records `guides_only` in `run.json` and leaves the output empty.
This diagnostic does not measure DRT, RCX or final extracted timing.

## Physical model and checks

Inputs are merged CTS nets. The allocator ranks the tightest HPWL-optimal
regions first and chooses the available site with least incremental
per-die HPWL, with deterministic tie breaks. This is a greedy geometric
heuristic. Each mixed parent receives exactly one mandatory HBT. In fixed
mode the result is final. Joint routing treats it as the initial assignment
and can add paired crossings to eligible same-die nets. Each resulting
subnet is confined to one die.

The shared platform file `platforms/<platform>/f3dgr.json` names the real
interface layers and vias. The exported track grid comes from DEF. A legal
site must fit the die and pass the metal, via and obstruction filters. Site
pitch is rounded up to available tracks after computing clearance for the
configured pad and access-via keepouts. This filter can reject positions that a
different access topology could use. The current profiles require orthogonal
interface directions. Supply and macro obstacles reduce estimated routing
capacity. Final checks use actual LEF rules and native DRC.

| Platform | HBT landing layers | Candidate X × Y spacing in the test DEFs | DRT GCell pitch, Bottom / Top |
| --- | --- | --- | --- |
| Nangate45 | M10 / M9_m | 3.2 × 3.2 µm | 2.85 / 2.85 µm |
| ASAP7 | HBM_B / HBM_T | 1 × 1 µm | 1.1 / 1.1 µm |
| ASAP7 on Nangate45 (split) | M10 / M6_m | 2.0 × 1.024 µm | 2.85 / 1.08 µm |

The stock mixed profile uses M10 landing pads on the bottom die and M6_m
on top. The X grid follows the vertical M10 tracks generated by
`make_tracks.tcl`. Split DRT checks the actual 2.0 µm X pitch in the CTS DEF.
Regenerate stale checkpoints after changing tracks. The 32 nm HBT cut
and 968 nm cut spacing give a minimum pitch of 1.0 µm on both axes.
In Y, the first legal step on M6_m is 16 × 0.064 µm = 1.024 µm.
M10 pad width and spacing remain 800 nm each. Before each GR solve the
adapter masks adjacent rows in each column, alternating the scan direction
between columns. Same-column pads need at least two row steps (2.048 µm).
The selected plan is checked again before assembly.
M6_m wide power stripes use the width-dependent spacing table for site
exclusion. TritonRoute chooses ordinary via8 and via9 positions. A via9
cut is 0.8 µm wide and requires 0.88 µm clearance, so two aligned cuts
need 1.68 µm between centers. Adjacent HBT sites can therefore require
offset access. Check the actual candidate steps and available capacity
in `export_summary.json`. The directional-spacing and RDL experiments
use separate technology views.

The mixed split profile keeps sites that pass the obstacle and landing
checks even when their nearest M9 tracks are adjacent. TritonRoute can
choose other tracks for ordinary vias. Final DRC checks the actual cuts.

Per-die GRT uses physical pin rectangles to construct candidate GCells.
A net with a common cell for every pin receives a local guide stack.
Every other subnet must have a connected, on-direction F3DGR route reaching
all pins. Actual pin access and track assignment take place in TritonRoute.
The original SDC and parent netlist are evaluated after assembly. The
output DEF is reloaded to check physical HBT coordinates, per-parent wire
connectivity and unchanged design identity. The independent full-stack
check runs DRC and RCX. An incomplete run cannot publish through Make.

The private work root defaults to `$(OBJECTS_DIR)/f3dgr`. Each invocation
keeps a separate run directory, with tool and input hashes, phase timings,
engine inputs and routes, guides, per-die DRT logs, and merged checks.
The per-die Tcl status reports `grt_executed=false` because GRT completed
in the earlier external processes. Use the `f3dgr-bottom` and `f3dgr-top`
step times in fixed mode or `f3dgr-joint` in joint mode for GRT and `die_routes.*.drt_seconds` for DRT.

To reproduce the ASAP7 AES Top grid experiment on a fresh CTS variant,
use `make ord-route ROUTE_BACKEND=f3dgr NUM_CORES=16 F3DGR_TOP_GCELL_UM=1.08`.
Use `F3DGR_BOTTOM_GCELL_UM` to override the bottom grid independently.
Each override changes the selected DRT guide grid and routing windows,
leaving joint GR and physical tracks unchanged. Stack DRT uses the finer
pitch for both tiers. Both values must resolve to positive integer DBU.
The CLI equivalents are `--f3dgr-bottom-gcell-um` and `--f3dgr-top-gcell-um`.

## Independent merged DRC check

By default `drt::check_drc` uses the normal OpenROAD reporting policy.
`PIN3D_DRC_TILES=1` explicitly enables an optional reporting check in
`src/drt`. Existing 7 × 7 GCell windows keep their overlapping context.
Each worker reports only markers intersecting its own DRC box. This limits
markers from wires clipped at an outer context boundary. The flag leaves
the technology rules and the zero-violation acceptance threshold unchanged.
Look for `PIN3D_DRC_TILES_ACTIVE` in the checker log. Leave the flag unset
to use the default policy.

Keep the same environment for `make ord-route` and `make ord-final`.
The checker uses `OPENROAD_EXE` unless `F3DGR_CHECK_OPENROAD` explicitly
selects another executable. The runner records executable hashes. Preserve
both reports when comparing policies on the same restored DEF. Inspect
differences by layer, source net and coordinates before drawing conclusions.
