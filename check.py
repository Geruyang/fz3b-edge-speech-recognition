"""Validate the frozen hardware inputs plus the desktop tests, without a board."""
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parent
for command in (["pl/build.py", "verify"], ["-m", "pytest", "-q", "tests"]):
    subprocess.run([sys.executable, *command], check=True, cwd=root)
