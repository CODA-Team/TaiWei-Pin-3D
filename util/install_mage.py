"""Install the MAGE Python and agent runtime once, alongside the EDA tools."""
import argparse
import base64
import hashlib
import json
from pathlib import Path, PurePosixPath
import platform
import shutil
import shlex
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
import venv


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--prefix", type=Path)
    parser.add_argument("--agent-command", help="Machine-wide agent command, reading its task from stdin")
    args = parser.parse_args()
    if sys.version_info < (3, 9):
        parser.error("Use Python 3.9 or newer in the environment running OpenROAD")
    root = Path(__file__).resolve().parents[1]
    if not (root / "third_party/MAGE/prompts/MAIN.md").is_file():
        subprocess.run(["git", "submodule", "update", "--init", "third_party/MAGE"],
                       cwd=root, check=True)
    prefix = args.prefix or root.parent / "ORFS-Research/tools/install/mage"
    prefix = prefix.resolve()
    prefix.mkdir(parents=True, exist_ok=True)
    environment = prefix / "venv"
    if not (environment / "bin/python3").is_file():
        venv.EnvBuilder(with_pip=False).create(environment)
    python = environment / "bin/python3"
    pip = subprocess.run([str(python), "-m", "pip", "--version"],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if pip.returncode:
        with tempfile.TemporaryDirectory(prefix="mage-pip-") as directory:
            bootstrap = Path(directory) / "get-pip.py"
            with urllib.request.urlopen("https://bootstrap.pypa.io/get-pip.py", timeout=60) as response:
                bootstrap.write_bytes(response.read())
            subprocess.run([str(python), str(bootstrap)], check=True)
    subprocess.run([str(python), "-m", "pip", "install", "--disable-pip-version-check",
                    "numpy", "matplotlib", "scipy", "pypdf"], check=True)
    architecture = {"x86_64": "x64", "aarch64": "arm64"}.get(platform.machine())
    if sys.platform != "linux" or architecture is None:
        raise RuntimeError("Install Codex on PATH for this platform and set MAGE_AGENT_COMMAND")
    executable = prefix / "bin/codex"
    executable.parent.mkdir(exist_ok=True)
    version_file = prefix / "agent-version.json"
    try:
        complete = json.loads(version_file.read_text(encoding="utf-8")).get("complete", False)
    except (OSError, ValueError):
        complete = False
    if not complete or not executable.is_file() or not (prefix / "bin/codex-code-mode-host").is_file():
        registry = "https://registry.npmjs.org/@openai%2Fcodex/"
        with urllib.request.urlopen(registry + "latest", timeout=60) as response:
            release = json.load(response)
        alias = release["optionalDependencies"]["@openai/codex-linux-" + architecture]
        if not alias.startswith("npm:@openai/codex@"):
            raise RuntimeError("Unexpected Codex platform package alias")
        version = alias.split("@")[-1]
        with urllib.request.urlopen(registry + version, timeout=60) as response:
            metadata = json.load(response)
        archive = prefix / ("agent-" + metadata["version"] + ".tgz")
        if not archive.is_file():
            with tempfile.TemporaryDirectory(prefix="mage-download-", dir=prefix) as directory:
                download = Path(directory) / "agent.tgz"
                with urllib.request.urlopen(metadata["dist"]["tarball"], timeout=120) as response:
                    with download.open("wb") as stream:
                        shutil.copyfileobj(response, stream)
                download.replace(archive)
        algorithm, encoded = metadata["dist"]["integrity"].split("-", 1)
        digest = hashlib.new(algorithm)
        with archive.open("rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(chunk)
        if base64.b64encode(digest.digest()).decode() != encoded:
            archive.unlink()
            raise RuntimeError("Codex package integrity check failed; retry installation")
        with tarfile.open(archive) as package:
            members = [member for member in package.getmembers()
                       if member.isfile() and member.name.endswith("/bin/codex")]
            if len(members) != 1:
                raise RuntimeError("Unexpected Codex package executable inventory")
            vendor = PurePosixPath(members[0].name).parent.parent
            for member in package.getmembers():
                if not member.isfile():
                    continue
                try:
                    relative = PurePosixPath(member.name).relative_to(vendor)
                except ValueError:
                    continue
                if ".." in relative.parts:
                    raise RuntimeError("Invalid runtime package path")
                destination = prefix / str(relative)
                destination.parent.mkdir(parents=True, exist_ok=True)
                with tempfile.NamedTemporaryFile(dir=destination.parent, delete=False) as output:
                    temporary = Path(output.name)
                    try:
                        with package.extractfile(member) as stream:
                            shutil.copyfileobj(stream, output)
                    except BaseException:
                        temporary.unlink()
                        raise
                temporary.chmod(member.mode & 0o777)
                temporary.replace(destination)
        temporary = prefix / "agent-version.json.tmp"
        temporary.write_text(json.dumps({"package": metadata["name"],
                             "version": metadata["version"], "complete": True}, indent=2),
                             encoding="utf-8")
        temporary.replace(version_file)
    if args.agent_command is not None:
        command = shlex.split(args.agent_command)
        if not command:
            parser.error("--agent-command must not be empty")
        configuration = prefix / "agent-config.json.tmp"
        configuration.write_text(json.dumps({"agent_command": command}, indent=2), encoding="utf-8")
        configuration.replace(prefix / "agent-config.json")
    subprocess.run([str(executable), "--version"], check=True)
    print("MAGE runtime installed at " + str(prefix))
    print("The agent uses the caller's existing Codex authentication.")


if __name__ == "__main__":
    main()
