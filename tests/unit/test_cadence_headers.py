"""Check the Cadence notice before launching commercial flow regressions."""

from pathlib import Path
import subprocess
import unittest


ROOT = Path(__file__).resolve().parents[2]
PATTERNS = (
    "scripts_cadence/**/*.tcl",
    "scripts_3dsyn/**/genus/**/*.tcl",
    "scripts_3dsyn/**/cds/**/*.tcl",
    "platforms/*/util/pdn_config*.tcl",
    "platforms/*/test/init_design.tcl",
    "platforms/rc_extract/script/*cds*.tcl",
)
NOTICE = """# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators."""


def cadence_scripts():
    # Include new scripts but skip ignored PDKs in developer checkouts.
    if (ROOT / ".git").exists():
        names = subprocess.check_output(
            ["git", "ls-files", "--cached", "--others", "--exclude-standard", "--",
             *(":(glob)" + pattern for pattern in PATTERNS)],
            cwd=ROOT, text=True,
        )
        return [Path(name) for name in names.splitlines() if (ROOT / name).is_file()]
    return sorted(p.relative_to(ROOT) for pattern in PATTERNS for p in ROOT.glob(pattern))


class CadenceHeaderTest(unittest.TestCase):
    def test_cadence_tcl_headers(self):
        paths = cadence_scripts()
        self.assertTrue(paths, "No Cadence Tcl scripts found")
        for path in paths:
            with self.subTest(script=str(path)):
                lines = (ROOT / path).read_text(encoding="utf-8").splitlines()
                # Older files start with a decorative rule above the notice.
                if lines and lines[0].startswith("#") and not lines[0].strip("# =-"):
                    lines = lines[1:]
                self.assertEqual(lines[:4], NOTICE.splitlines())


if __name__ == "__main__":
    unittest.main()
