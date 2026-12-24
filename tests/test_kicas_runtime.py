"""Exercise sequential KICAS state transitions and task safety in Lua."""

import shutil
import subprocess
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).parents[1]
HARNESS = REPO_ROOT / "tests" / "resources" / "lua" / "kicas_harness.lua"
REPORTING = REPO_ROOT / "resources" / "plugins" / "base" / "recon_reporting.lua"
KICAS = REPO_ROOT / "resources" / "plugins" / "base" / "kicas.lua"
INTERPRETERS = [
    interpreter
    for name in ("lua", "luajit")
    if (interpreter := shutil.which(name)) is not None
]

pytestmark = pytest.mark.skipif(
    not INTERPRETERS,
    reason="no Lua interpreter available for the stub harness",
)


@pytest.mark.parametrize(
    "interpreter", INTERPRETERS, ids=lambda value: Path(value).name
)
def test_kicas_state_transitions_and_task_safety(interpreter: str) -> None:
    result = subprocess.run(
        [interpreter, str(HARNESS), str(REPORTING), str(KICAS)],
        capture_output=True,
        text=True,
        timeout=30,
        check=False,
    )
    assert (
        result.returncode == 0
    ), f"KICAS Lua harness failed:\nstdout: {result.stdout}\nstderr: {result.stderr}"
    assert "KICAS-ISOLATION-OK" in result.stdout
    assert "KICAS-AUDIO-IDENTITY-OK" in result.stdout
    assert "KICAS-HARNESS-OK" in result.stdout
