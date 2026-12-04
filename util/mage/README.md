# MAGE macro placement

Install the tool runtime once, using the same Python 3.9+ environment used to run OpenROAD.
The installer initializes the pinned MAGE submodule, installs its Python packages,
and installs the Codex runtime alongside the other EDA tools.

```sh
python3 util/install_mage.py
```

The agent uses the caller's existing Codex login. Tool paths and authentication
must be available inside the environment running OpenROAD, including containers.
`MAGE_HOME`, `MAGE_PYTHON`, and `MAGE_AGENT_COMMAND` may be set in the machine's
shared tool settings when using an existing installation. The agent command reads
its task from stdin and runs in the generated work directory.

Select MAGE in the design configuration.

```make
export PIN3D_MACRO_PLACER = mage
```

The upper and bottom macro stages export the currently loaded database, invoke
the MAGE core workflow, check the independent audit, rerun the pinned canonical
validator, and import the resulting data through native OpenROAD snapping.
The import checks the core boundary, macro overlap and configured channel width.
2D and pre-partition macro placement retain their native entry point.

Outputs are stored in `OBJECTS_DIR/mage/<tier>/`. Every invocation receives fresh
input and generation directories. They contain the source CSVs, fixed cross-tier
anchors, input/prompt hashes, generated MAIN.md, agent and canonical-validator
logs, audit files, generated.tsv and the native import's actual imported.tsv.
An unsuccessful generation returns an error without publishing generated.tsv.
`MAGE_TIMEOUT_SECONDS` defaults to 5400. `MAGE_CHANNEL_WIDTH` is measured in
microns and defaults to twice the larger configured macro halo for the tier.

Existing `MAGE_UPPER_PLACEMENT` and `MAGE_BOTTOM_PLACEMENT` inputs remain available
for replaying previously generated coordinates. They are optional.

Run the integration checks with the other tier-route fixtures.

```sh
OPENROAD=/path/to/openroad bash test/openroad/tier_route/run.sh
```

The automatic-generation regression uses a deterministic model and validator
stand-in. Database export, input conversion, subprocess handling, failure and
timeout propagation, atomic TSV publication and native placement execute normally.
Real MAGE generation requires the installed agent runtime and its authenticated
model connection.

Machine-specific agent arguments can be stored once with the installer's
`--agent-command` option. They are saved alongside the installed runtime and
apply to every case. `MAGE_AGENT_COMMAND` in the caller's environment takes
precedence. Console5's existing read-only container isolation uses this setting
because its kernel disables the nested namespace sandbox.
