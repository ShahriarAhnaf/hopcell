"""Compiles main.cpp with settings that must be refused. Run after a normal build."""
import json
import pathlib
import re
import subprocess
import sys
import tempfile

here = pathlib.Path(__file__).resolve().parent
config = here / "build" / "config"
entry = next(e for e in json.loads((here / "build" / "compile_commands.json").read_text())
             if e["file"].endswith("/halow/main/main.cpp"))
settings = (config / "sdkconfig.h").read_text()


def compile_with(text):
    with tempfile.TemporaryDirectory() as d:
        pathlib.Path(d, "sdkconfig.h").write_text(text)
        assert str(config) in entry["command"]
        command = entry["command"].replace(str(config), d)
        command = re.sub(r" -o \S+", " -o /dev/null", command)
        r = subprocess.run(command, shell=True, cwd=entry["directory"], capture_output=True, text=True)
        return r.returncode, r.stderr


failed = False
code, errors = compile_with(settings)
if code:
    print("FAIL  the normal settings don't compile\n" + errors[-1500:])
    failed = True
else:
    print("ok    normal settings accepted")

for name, value, part in [
    ("CONFIG_MM_BCF_FILE", '"bcf_mf08651_us.bin"', "HaLow module"),
    ("CONFIG_MM_BCF_FILE", '"bcf_aw_hm593.bin"', "HaLow module"),
    ("CONFIG_IDF_TARGET", '"esp32c6"', "processor"),
    ("CONFIG_HOPCELL_CHANNEL", "51", "channel"),
    ("CONFIG_HOPCELL_CHANNEL", "28", "channel"),
]:
    changed, n = re.subn(rf"(?m)^#define {name} .*$", lambda _: f"#define {name} {value}", settings)
    code, errors = compile_with(changed)
    if n == 1 and code and f"NOT CERTIFIED IN CANADA: this {part}" in errors:
        print(f"ok    refused {name} = {value}")
    else:
        print(f"FAIL  not refused: {name} = {value}\n" + errors[-1500:])
        failed = True
sys.exit(failed)
