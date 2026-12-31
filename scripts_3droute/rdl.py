"""Create a separate, experimental ASAP7-style two-RDL view of a hetero CTS."""
import argparse
from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
import re
import shutil
import tempfile

if __package__:
    from . import rdl_rcx
else:
    import rdl_rcx

P = "asap7_nangate45_3D"
PLATFORMS = Path(__file__).resolve().parents[1] / "platforms"
BASE = PLATFORMS / P
DONOR = PLATFORMS / "asap7_3D"
RDL = ("HBM_B", "HBM_T")
OFFSET = 16


@dataclass(frozen=True)
class RdlPitch:
    """Track periods in nm. The HBT cut and all original layers are unchanged."""
    bottom_nm: int = 800
    top_nm: int = 800

    def __post_init__(self):
        for period in (self.bottom_nm, self.top_nm):
            # 32 nm width + 32 nm space. A coarser period than the fixed
            # 1890 nm DRT grid would give some guide cells no usable track.
            if type(period) is not int or not 64 <= period <= 1890:
                raise ValueError("Use an integer RDL pitch of 64..1890 nm for this grid")

    def nm(self, layer):
        return {"HBM_B": self.bottom_nm, "HBM_T": self.top_nm}[layer]


DEFAULT_PITCH = RdlPitch()


def replace_once(text, old, new):
    if text.count(old) != 1:
        raise ValueError(f"Expected a single {old[:70]!r} in source")
    return text.replace(old, new, 1)


def block(text, kind, name):
    key = re.escape(name)
    found = re.findall(rf"^{kind} {key}(?=[ \n]).*?^END {key}$", text, re.M | re.S)
    if len(found) != 1:
        raise ValueError(f"Expected exactly one {kind} {name}")
    return found[0]


def build_lef(src, donor, align_m9=False, pitch=DEFAULT_PITCH):
    # Only the two bonding metals and their local contact views are imported.
    cut = block(src, "LAYER", "hb_layer")
    if "SPACING 1.568 ;" not in cut or "WIDTH 0.032 ;" not in cut:
        raise ValueError("Unexpected heterogeneous HBT geometry")
    def metal(name, old_z, z):
        obj = replace_once(block(donor, "LAYER", name), "PITCH 1.0 ;", f"PITCH {pitch.nm(name)/1000:.3f} ;")
        if align_m9 and name == "HBM_B":
            obj = replace_once(obj, "OFFSET 0.016 0.016 ;", "OFFSET 0.016 0.070 ;")
        return replace_once(obj, f"HEIGHT {old_z} ;", f"HEIGHT {z} ;")
    layers = [block(donor, "LAYER", "V_HB_B"), metal("HBM_B", "0.805", "12.218"),
              cut, metal("HBM_T", "1.573", "12.474"), block(donor, "LAYER", "V_HB_T")]
    src = replace_once(src, cut, "\n\n".join(layers))
    bv = block(donor, "VIA", "VIA7_HBM_B").replace("VIA7_HBM_B", "VIA10_HBM_B")
    bv = replace_once(bv, "M7 ; RECT -0.016 -0.027 0.016 0.027", "M10 ; RECT -0.4 -0.4 0.4 0.4")
    vias = [bv, block(donor, "VIA", "hb_layer_0"), block(donor, "VIA", "VIAHBM_T_6_m")]
    old = "\n\n".join(block(src, "VIA", f"hb_layer_{i}") for i in range(4))
    src = replace_once(src, old, "\n\n".join(vias))
    br = block(donor, "VIARULE", "HBM_B_M7").replace("HBM_B_M7", "HBM_B_M10")
    br = replace_once(br, "M7 ; ENCLOSURE 0.0 0.011", "M10 ; ENCLOSURE 0.384 0.384")
    br = replace_once(br, "0.078 BY 0.078", "1.6 BY 1.6")
    hr = replace_once(block(donor, "VIARULE", "hb_layerArray-0"), "1.0 BY 1.0", "1.6 BY 1.6")
    rules = [br, hr, block(donor, "VIARULE", "M6_m_HBM_T")]
    src = replace_once(src, block(src, "VIARULE", "hb_layerArray-0"), "\n\n".join(rules))
    if re.findall(r"^VIA (hb_layer_\S+)", src, re.M) != ["hb_layer_0"]:
        raise ValueError("Unexpected interface via")
    return src


def stage_def(src, align_m9=False, pitch=DEFAULT_PITCH):
    if "UNITS DISTANCE MICRONS 1000 ;" not in src or any(name in src for name in RDL):
        raise ValueError("Expected unmodified heterogeneous DEF in nm")
    area = re.search(r"^DIEAREA \( 0 0 \) \( (\d+) (\d+) \) ;$", src, re.M)
    if not area:
        raise ValueError("Expected a rectangular zero-origin die")
    lines = []
    for name in RDL:
        for axis, size in zip("XY", area.groups()):
            start = 70 if align_m9 and name == "HBM_B" and axis == "Y" else OFFSET
            count = (int(size)-start)//pitch.nm(name)+1
            lines.append(f"TRACKS {axis} {start} DO {count} STEP {pitch.nm(name)} LAYER {name} ;\n")
    a = re.search(r"^TRACKS X .* LAYER M6_m ;$", src, re.M)
    if not a:
        raise ValueError("Missing M6_m tracks")
    dst = src[:a.start()] + "".join(lines) + src[a.start():]
    # Match the existing ASAP7 CTS_NDR_0 on the two 32 nm metals.
    if re.search(r"^NONDEFAULTRULES [1-9]", src, re.M):
        if "NONDEFAULTRULES 1 ;" not in src or not re.search(r"^\s*- CTS_NDR_0\s*$", src, re.M):
            raise ValueError("Review custom NDRs before extending this CTS")
        ndr = [f"      + LAYER {name} WIDTH 32 SPACING 64\n" for name in RDL]
        key = "      + LAYER M6_m WIDTH 32 SPACING 64\n"
        dst = replace_once(dst, key, "".join(ndr) + key)
        lines.extend(ndr)
    check = dst
    for line in lines:
        check = replace_once(check, line, "")
    if check != src:
        raise ValueError("CTS changed outside RDL additions")
    return dst, lines


def digest(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()


def view_at(view, align_m9=False, pitch=DEFAULT_PITCH):
    view.mkdir()
    (view / "lef").mkdir()
    lef = f"lef/{P}.lef"
    (view / lef).write_text(build_lef((BASE / lef).read_text(), (DONOR / "lef/asap7_3D.lef").read_text(), align_m9, pitch))
    profile = json.loads((BASE / "f3dgr.json").read_text())
    if profile.get("bottom_access_stack") or profile.get("direct_hbt_xy"):
        raise ValueError("RDL generation needs the unmodified, direct mixed interface")
    # Stack GR/DRT use the smaller die grid. With M9/M10 now available to DRT,
    # 1.1 um leaves entire guide columns without a track (first M10 X is 1.695).
    # Seven 270 nm periods also keep all interior Y boundaries on M2_m tracks.
    profile["top_drt_gcell_pitch_um"] = 1.89
    if align_m9:
        profile["hbt_row_reference"] = "M9"
    profile["bottom_layers"].append("HBM_B")
    profile["top_layers"].insert(0, "HBM_T")
    profile["hbt_access_vias"] = ["VIA10_HBM_B", "VIAHBM_T_6_m"]
    (view / "f3dgr.json").write_text(json.dumps(profile, indent=2) + "\n")
    tracks = (BASE / "make_tracks.tcl").read_text()
    add = ""
    for name in RDL:
        step = pitch.nm(name) / 1000
        y_offset = 0.070 if align_m9 and name == "HBM_B" else OFFSET / 1000
        add += (f"make_tracks {name} -x_offset 0.016 -x_pitch {step:.3f}"
                f" -y_offset {y_offset:.3f} -y_pitch {step:.3f}\n")
    (view / "make_tracks.tcl").write_text(replace_once(tracks, "# Upper", add + "\n# Upper"))
    rc = (BASE / "setRC.tcl").read_text()
    extra = [s for s in (DONOR / "setRC.tcl").read_text().splitlines()
             if re.match(r"set_layer_rc -(layer HBM_[BT]|via V_HB_[BT])\s", s)]
    if len(extra) != 4:
        raise ValueError("Missing ASAP7 access RC")
    (view / "setRC.tcl").write_text(replace_once(rc, "set_wire_rc -signal",
        "# Experimental ASAP7 proxies\n" + "\n".join(extra) + "\nset_wire_rc -signal"))
    deck = P + ".rcx_patterns.rules"
    rdl_rcx.generate(BASE / deck, view / deck)


def prepare(cts, out, align_m9=False, pitch=DEFAULT_PITCH):
    if out.exists():
        raise FileExistsError(out)
    def_file = cts / "4_cts.def"
    transformed, additions = stage_def(def_file.read_text(), align_m9, pitch)
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out.parent) as temp:
        stage = Path(temp) / "stage"
        stage.mkdir()
        view_at(stage / "rdl", align_m9, pitch)
        files = ["4_cts." + ext for ext in ("def", "sdc", "v")]
        (stage / files[0]).write_text(transformed)
        for name in files[1:]:
            shutil.copyfile(cts / name, stage / name)
        data = {"platform": P, "base": str(cts.resolve()), "insertions": additions,
                "track_pitch_nm": {name: pitch.nm(name) for name in RDL},
                "align_m9": align_m9,
                "rc": "experimental ASAP7 proxy, uncalibrated",
                "original_sha256": {name: digest(cts / name) for name in files},
                "sha256": {str(f.relative_to(stage)): digest(f) for f in sorted(stage.rglob("*")) if f.is_file()}}
        (stage / "rdl/manifest.json").write_text(json.dumps(data, indent=2) + "\n")
        stage.rename(out)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cts", type=Path, help="Original directory containing 4_cts.def/v/sdc")
    parser.add_argument("out", type=Path, help="Fresh WORK_HOME/results/.../variant")
    parser.add_argument("--align-m9", action="store_true", help="Select RDL rows that coincide with M9 tracks")
    parser.add_argument("--bottom-pitch-nm", type=int, default=DEFAULT_PITCH.bottom_nm)
    parser.add_argument("--top-pitch-nm", type=int, default=DEFAULT_PITCH.top_nm)
    args = parser.parse_args()
    prepare(args.cts, args.out, args.align_m9, RdlPitch(args.bottom_pitch_nm, args.top_pitch_nm))
