"""Direct mixed HBT landings and the optional directional technology view."""
import argparse
import json
from pathlib import Path
import tempfile

if __package__:
    from .contract import require
    from .rdl import BASE, P, block, digest, replace_once
else:
    from contract import require
    from rdl import BASE, P, block, digest, replace_once


def directional_lef(src):
    # Recreate the historical directional experiment from the symmetric LEF.
    # VIARULE alone would affect generated arrays only.
    cut = block(src, "LAYER", "hb_layer")
    require("WIDTH 0.032 ;" in cut, "Unexpected bond width")
    new = replace_once(cut, "SPACING 0.968 ;", """SPACING 0.968 ;
  PROPERTY LEF58_CUTCLASS "CUTCLASS HB WIDTH 0.032 ;" ;
  PROPERTY LEF58_SPACINGTABLE "
    SPACINGTABLE DEFAULT 1.568 PRL 0
      EXACTALIGNEDSPACING VERTICAL HB 0.968
      CUTCLASS HB HB 1.568 1.568 ;
  " ;""")
    rule = block(src, "VIARULE", "hb_layerArray-0")
    array = replace_once(rule, "SPACING 1.0 BY 1.0 ;", "SPACING 1.6 BY 1.0 ;")
    src = replace_once(src, "SAMENET hb_layer hb_layer 0.968 ;", "SAMENET hb_layer hb_layer 1.6 ;")
    return replace_once(replace_once(src, cut, new), rule, array)


def prepare(out):
    """Write a separate LEF and matching profile. Never replace a prior view."""
    if out.exists():
        raise FileExistsError(out)
    out.parent.mkdir(parents=True, exist_ok=True)
    rel = Path("lef") / f"{P}.lef"
    profile = json.loads((BASE / "f3dgr.json").read_text())
    require(not profile.get("bottom_access_stack") and profile["hbt_access_vias"] == ["VIA56_m"],
            "Direct HBT routing requires independently routed via8 and via9")
    profile["direct_hbt_xy"] = True
    with tempfile.TemporaryDirectory(dir=out.parent) as temp:
        view = Path(temp) / "direct"
        (view / "lef").mkdir(parents=True)
        (view / rel).write_text(directional_lef((BASE / rel).read_text()))
        (view / "f3dgr.json").write_text(json.dumps(profile, indent=2) + "\n")
        manifest = dict(platform=P, experimental=True, cut_center_min_nm=[1600, 1000],
                        original_lef=digest(BASE / rel), lef=digest(view / rel),
                        profile=digest(view / "f3dgr.json"))
        (view / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
        view.rename(out)


def read_rules(tech, profile, dbu, via_boxes, spacings):
    """Validate the loaded cut rule and the independent M10 landing rule."""
    require(dbu == 1000 and profile["platform"] == P
            and profile["bottom_layers"][-1] == "M10" and profile["top_layers"][0] == "M6_m"
            and not profile.get("bottom_access_stack") and profile["hbt_access_vias"] == ["VIA56_m"]
            and profile["hbt_via"] == "hb_layer_0" and profile["hbt_cut_layer"] == "hb_layer",
            "Direct HBT mode needs the mixed M10/M6_m interface with movable via8/via9")
    layer = tech.findLayer("hb_layer")
    tables = list(layer.getTechLayerCutSpacingTableDefRules())
    require(layer.getWidth() == 32 and layer.getSpacing() == 968,
            "Expected 32 nm HBT cuts with 968 nm base spacing")
    require(("M10", [-400, 400, -400, 400]) in via_boxes and spacings["M10"] == 800
            and ("hb_layer", [-16, 16, -16, 16]) in via_boxes,
            "Unexpected direct HBT shape or M10 landing clearance")
    if not profile.get("direct_hbt_xy"):
        require(not tables, "Unexpected directional spacing table for symmetric HBTs")
        pitch = layer.getWidth() + layer.getSpacing()
        return pitch, pitch
    require(len(tables) == 1, "Missing or invalid directional HBT technology")
    t = tables[0]
    require(t.isVertical() and not t.isHorizontal() and t.getExactAlignedSpacing("HB") == 968
            and t.getDefault() == t.getSpacing("HB", False, "HB", False) == 1568,
            "OpenDB did not load the directional HBT spacing table")
    return layer.getWidth() + t.getDefault(), layer.getWidth() + t.getExactAlignedSpacing("HB")


def mask_column(column, min_y, reverse=False):
    """Choose non-overlapping M10 pads before GR, including sharing candidates.

    The GR engine consumes a static mask. Scan from opposite ends in alternate
    columns to stagger rows when possible. Obstacles must already be masked.
    """
    last = None
    for site in reversed(column) if reverse else column:
        if site["blocked"]:
            continue
        if last is not None and abs(site["y"] - last) < min_y:
            site.update(blocked=True, blocked_by="M10_landing")
        else:
            last = site["y"]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path, help="Fresh technology view directory")
    prepare(parser.parse_args().out)
