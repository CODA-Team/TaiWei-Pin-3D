"""Exercise automatic macro-stage dispatch with a deterministic model stand-in."""
import csv
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
from unittest.mock import patch


scripts = Path(os.environ["SCRIPTS"])
fixture = Path(__file__).parent
openroad = os.environ.get("OPENROAD", "openroad")
with tempfile.TemporaryDirectory(prefix="mage-auto-") as temporary:
    scratch = Path(temporary)
    mage = scratch / "mage"
    (mage / "prompts").mkdir(parents=True)
    fields = ["Design", "Design Dir", "Output Dir", "Prompt Dir", "Corpus Dir",
              "Channel Width", "Input Context"]
    (mage / "prompts/MAIN.md").write_text("\n".join(key + ": value" for key in fields))
    audit_code = '''import json
from pathlib import Path
audit = dict(all_pass=True, passed=26, failed=0, checks={str(i): {} for i in range(26)},
             coverage_audit=dict(expected_checks=26, actual_checks=26, missing_keys=[]))
'''
    (mage / "prompts/validate_placement.py").write_text(audit_code + '''
import sys
run = Path(sys.argv[2])
(run/'macro_place').mkdir(exist_ok=True)
(run/'macro_place/validation_audit.json').write_text(json.dumps(audit))
''')
    agent = scratch / "agent.py"
    agent.write_text(audit_code + '''
import csv,os,re,time
if os.environ.get('TEST_MAGE_TIMEOUT'):
    time.sleep(60)
if os.environ.get('TEST_MAGE_FAILURE'):
    raise SystemExit(7)
text=Path('MAIN.md').read_text()
data=Path(re.search(r'^Design Dir: (.*)$',text,re.M)[1])
design=re.search(r'^Design: (.*)$',text,re.M)[1]
with (data/(design+'_macro.csv')).open() as stream:
    rows=list(csv.DictReader(stream))
with Path('macro_placement.tcl').open('w') as stream:
    for row in rows:
        stream.write('place_macro {%s} %s %s R0\\n' % (row['Name'], row['X'], row['Y']))
if os.environ.get('TEST_MAGE_AUDIT_FAIL'):
    audit['all_pass']=False
if os.environ.get('TEST_MAGE_INVALID'):
    Path('macro_placement.tcl').write_text('exec forbidden_command\\n')
if os.environ.get('TEST_MAGE_MUTATE'):
    with (data/'openroad_metadata.json').open('a') as stream:
        stream.write(' ')
Path('validation_audit.json').write_text(json.dumps(audit))
''')
    # Only the model and its validator are stand-ins. Export, input conversion,
    # subprocess handling, TSV publication and native OpenROAD placement are real.
    (scratch / "numpy.py").write_text("")
    (scratch / "matplotlib.py").write_text("")
    env = dict(os.environ, MAGE_HOME=str(mage),
               MAGE_AGENT_COMMAND=" ".join(shlex.quote(arg) for arg in [sys.executable, str(agent)]),
               MAGE_PYTHON=sys.executable, PYTHONPATH=str(scratch),
               PYTHON_EXE=sys.executable, DESIGN_NAME="fixture", MAGE_TIMEOUT_SECONDS="10",
               OPENROAD_SCRIPTS_DIR=str(scripts), PIN3D_MACRO_PLACER="mage")
    env.pop("MAGE_BOTTOM_PLACEMENT", None)
    env.pop("MAGE_UPPER_PLACEMENT", None)
    program = scratch / "stage.tcl"
    program.write_text('''read_lef {%s}
read_def {%s}
proc pin3d_macro_place_halo_for_tier {tier} {return {1 1}}
set stage_name macro-bottom
set before [[[ord::get_db_block] findInst memory2] getLocation]
source {%s}
if {[[[ord::get_db_block] findInst memory2] getPlacementStatus] ne "FIRM"} {
  error "automatic placement did not finish"
}
puts AUTOMATIC_MAGE_STAGE_PASS
''' % (fixture / "tier_pg.lef", fixture / "tier_pg.def", scripts / "place_macro_util.tcl"))
    for label in ["success", "failure", "timeout", "audit_fail", "invalid", "mutate"]:
        directory = scratch / label
        env["OBJECTS_DIR"] = str(directory)
        case = dict(env)
        if label == "failure":
            case["TEST_MAGE_FAILURE"] = "1"
        if label == "timeout":
            case.update(TEST_MAGE_TIMEOUT="1", MAGE_TIMEOUT_SECONDS="1")
        if label in ["audit_fail", "invalid", "mutate"]:
            case["TEST_MAGE_" + label.upper()] = "1"
        result = subprocess.run([openroad, "-no_init", "-exit", str(program)],
                                env=case, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                text=True, timeout=40)
        states = [json.loads(path.read_text()) for path in directory.glob("mage/bottom/generate-*/run.json")]
        assert len(states) == 1, result.stdout
        published = list(directory.glob("mage/bottom/input-*/generated.tsv"))
        if label == "success":
            assert result.returncode == 0 and states[0]["state"] == "passed", result.stdout
            assert len(published) == 1, result.stdout
            data = published[0].parent
            metadata = json.loads((data / "openroad_metadata.json").read_text())
            assert metadata["active_macros"] == 1 and metadata["tier"] == "bottom"
            with (data / "fixture_bottom_macro.csv").open() as stream:
                rows = list(csv.DictReader(stream))
            assert [row["Name"] for row in rows] == ["memory2"]
            assert (data / "imported.tsv").is_file(), result.stdout
        else:
            assert result.returncode != 0 and states[0]["state"] == "failed", result.stdout
            assert not published, result.stdout
        print("MAGE_AUTO_%s_PASS" % label.upper())

    # A tier with no macros must not require an agent runtime or model call.
    empty_program = scratch / "empty.tcl"
    empty_program.write_text(program.read_text().replace(
        "set before [[[ord::get_db_block] findInst memory2] getLocation]",
        "[[[ord::get_db_block] findInst memory2] getMaster] setType COVER").replace(
        'if {[[[ord::get_db_block] findInst memory2] getPlacementStatus] ne "FIRM"}',
        'if {[[[[ord::get_db_block] findInst memory2] getMaster] getType] ne "COVER"}'))
    empty_env = dict(env, OBJECTS_DIR=str(scratch / "empty"), MAGE_AGENT_COMMAND="missing-agent")
    empty = subprocess.run([openroad, "-no_init", "-exit", str(empty_program)], env=empty_env,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30)
    assert empty.returncode == 0, empty.stdout
    assert not list((scratch / "empty").glob("mage/bottom/generate-*"))
    print("MAGE_AUTO_EMPTY_TIER_PASS")

    # Keep real IO pins distinct from connectivity-only endpoints on the other tier.
    lef = scratch / "signals.lef"
    lef.write_text((fixture / "tier_pg.lef").read_text().replace(
        '  PIN VDD DIRECTION INOUT',
        '  PIN A DIRECTION INPUT ; USE SIGNAL ; PORT LAYER M1 ; RECT 0 0.4 0.1 0.5 ; END END A\n  PIN VDD DIRECTION INOUT'))
    definition = scratch / "signals.def"
    text = (fixture / "tier_pg.def").read_text().replace('PINS 4 ;', 'PINS 5 ;')
    text = text.replace('END PINS', '- data_in + NET crossing + DIRECTION INPUT + USE SIGNAL + LAYER M1 ( -50 -50 ) ( 50 50 ) + FIXED ( 100 2500 ) N ;\nEND PINS')
    text = text.replace('END DESIGN', 'NETS 1 ;\n- crossing ( memory2 A ) ( old_buffer A ) ( buffer_upper A ) ( PIN data_in ) ;\nEND NETS\nEND DESIGN')
    definition.write_text(text)
    graph = scratch / "graph.tcl"
    graph_dir = scratch / "graph"
    graph.write_text('read_lef {%s}\nread_def {%s}\nsource {%s}\npin3d_mage_export {%s} fixture_bottom bottom\n' % (
        lef, definition, scripts / 'mage_export.tcl', graph_dir))
    result = subprocess.run([openroad, '-no_init', '-exit', str(graph)],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30)
    assert result.returncode == 0, result.stdout
    with (graph_dir / 'fixture_bottom_io.csv').open() as stream:
        ios = list(csv.DictReader(stream))
    with (graph_dir / 'fixed_anchors.csv').open() as stream:
        anchors = list(csv.DictReader(stream))
    with (graph_dir / 'fixture_bottom_net.csv').open() as stream:
        nets = list(csv.reader(stream))
    assert [row['Name'] for row in ios] == ['data_in'], ios
    assert len(anchors) == 1 and float(anchors[0]['X']) == 2.5 and float(anchors[0]['Y']) == 6.5, anchors
    assert len(nets) == 1 and len(nets[0]) == 5, nets
    assert any(endpoint.endswith(' __MAGE_FIXED_ANCHOR__') for endpoint in nets[0][1:]), nets
    print('MAGE_AUTO_CONNECTIVITY_EXPORT_PASS')

    sys.path.insert(0, str(scripts.parent / 'util/mage'))
    from run_mage import agent_command
    installation = scratch / 'installation'
    installation.mkdir()
    config = installation / 'agent-config.json'
    expected = [sys.executable, str(agent)]
    config.write_text(json.dumps({'agent_command': expected}))
    with patch.dict(os.environ):
        os.environ.pop('MAGE_AGENT_COMMAND', None)
        assert agent_command(installation) == expected
        os.environ['MAGE_AGENT_COMMAND'] = 'alternate-agent --mode test'
        assert agent_command(installation) == ['alternate-agent', '--mode', 'test']
        os.environ.pop('MAGE_AGENT_COMMAND')
        config.write_text(json.dumps({'agent_command': 'invalid string'}))
        try:
            agent_command(installation)
        except ValueError:
            pass
        else:
            raise AssertionError('Invalid installed command was accepted')
    print('MAGE_INSTALLED_AGENT_CONFIG_PASS')
