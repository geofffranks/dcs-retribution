"""Shared pytest configuration: user-profile isolation and stage selection.

scripts/run_tests.py owns the stage definitions and the profile isolation;
this module applies the same isolation for plain pytest runs and excludes
stage-specific paths before pytest imports them.
"""

from __future__ import annotations

import atexit
import importlib.util
import os
import shutil
import tempfile
from pathlib import Path
from types import ModuleType

_RUNNER_PATH = Path(__file__).resolve().parent / "scripts" / "run_tests.py"
_runner_spec = importlib.util.spec_from_file_location("_run_tests_config", _RUNNER_PATH)
assert _runner_spec is not None and _runner_spec.loader is not None
run_tests: ModuleType = importlib.util.module_from_spec(_runner_spec)
_runner_spec.loader.exec_module(run_tests)

if not os.environ.get(run_tests.ISOLATED_HOME_ENV):
    _profile_root = Path(tempfile.mkdtemp(prefix="liberation_test_profile_"))
    run_tests.apply_profile_isolation(os.environ, _profile_root)
    atexit.register(shutil.rmtree, _profile_root, ignore_errors=True)

_stage = os.environ.get(run_tests.STAGE_ENV)
collect_ignore = [
    path
    for stage, path in (
        (run_tests.LUA_STAGE, run_tests.LUA_WRAPPER.as_posix()),
        ("ui-acceptance", "tests/ui_acceptance"),
        ("dcs", "tests/real_dcs"),
    )
    if stage != _stage
]
