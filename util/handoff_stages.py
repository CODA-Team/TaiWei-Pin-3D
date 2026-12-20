"""Portable 3D stage inputs, outputs and the corresponding OpenROAD resume targets."""

from typing import NamedTuple


class Stage(NamedTuple):
    input_stem: str
    output_stem: str
    resume: str


# Only boundaries that can be continued from the text checkpoint belong here.
STAGES = {
    "io-place": Stage("2_3_floorplan_3d", "2_4_floorplan_io", "ord-place-macro-upper"),
    "macro-upper": Stage("2_4_floorplan_io", "2_5_place_macro_upper", "ord-place-macro-bottom"),
    "macro-bottom": Stage("2_5_place_macro_upper", "2_5_place_macro_bottom", "ord-3d-pdn-only"),
    "macro-place": Stage("2_4_floorplan_io", "2_5_place_macro_bottom", "ord-3d-pdn-only"),
    "pdn": Stage("2_5_place_macro_bottom", "2_floorplan", "ord-global-place"),
    "global-place": Stage("2_floorplan", "3_global_place", "ord-legalize"),
    "legalize": Stage("3_global_place", "3_legalize", "ord-design-opt"),
    "placement": Stage("2_floorplan", "3_legalize", "ord-design-opt"),
    "design-opt": Stage("3_legalize", "3_place", "ord-cts"),
    "cts-owner": Stage("3_place", "4_0_cts", "ord-cts-post"),
    "cts-post": Stage("4_0_cts", "4_cts", "ord-route-global"),
    "cts": Stage("3_place", "4_cts", "ord-route-global"),
    "route": Stage("4_cts", "5_route", "ord-final"),
}

# Insertion edits an existing boundary in a fresh variant, not a new native step.
INSERTABLE = ("global-place", "legalize", "design-opt", "cts-owner", "cts")
EDIT_MODES = ("geometry", "netlist")


def after_stage(name: str) -> Stage:
    if name not in INSERTABLE:
        raise ValueError(f"Unsupported insertion point: {name}")
    stage = STAGES[name]
    return stage._replace(input_stem=stage.output_stem)


MACRO = {"macro-upper", "macro-bottom", "macro-place"}
PRE_PDN = MACRO | {"io-place"}
FLOORPLAN = PRE_PDN | {"pdn"}
PLACEMENT = {"global-place", "legalize", "placement"}

# A router may also reuse the input netlist if its DEF still matches it.
# DesignOpt and every CTS step must return a new netlist alongside the DEF.
OPTIONAL_VERILOG = FLOORPLAN | PLACEMENT | {"route"}
