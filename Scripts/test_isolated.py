"""Run Swift tests, including app refresh tests, without touching the current user's data."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

with tempfile.TemporaryDirectory(prefix="tokenmeter-tests-") as folder:
    home = str(Path(folder).resolve())
    env = {k: v for k, v in os.environ.items() if not k.startswith("TOKENMETER_")}
    env.update(HOME=home, CFFIXED_USER_HOME=home, TM_TEST_HOME=home)
    result = subprocess.run(
        ["swift", "test", *sys.argv[1:]], cwd=Path(__file__).resolve().parents[1], env=env
    )
    sys.exit(result.returncode)
