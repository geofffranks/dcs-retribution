#!/usr/bin/env python3
"""One entry point for the automated test suite.

Runs the suite layer by layer, each layer as its own stage with its own
output, and prints a summary. Every selected stage runs even when an earlier
stage fails; the command exits non-zero if any stage fails.

Stages:
    python         top-level and in-package pytest suite
    lua            Lua-driven tests, run as the pytest wrapper module
                   tests/missiongenerator/test_lua_scripts.py
    react          Jest suite through the client's npm test runner
    integration    no-DCS cross-component suites (pytest -m integration)
    ui-acceptance  browser/Qt acceptance tests (pytest -m ui_acceptance)
    dcs            tests that need a real DCS install (pytest -m dcs)

Without --stage the default suite is python, lua, react and integration.
The lua stage runs the wrapper file directly; every other pytest stage
ignores that file. Only the integration stage may collect zero tests; any
other stage that collects nothing fails.

The whole run shares one throwaway profile: child processes get HOME,
USERPROFILE, HOMEDRIVE/HOMEPATH, LOCALAPPDATA, APPDATA and the XDG_*
directories pointed inside it, so a run never reads or writes the real user
profile. The root conftest.py applies the same isolation for plain pytest runs.
The dcs stage is opt-in and real-DCS tests must take their install and
fixture locations from explicitly provided settings or environment
variables, never from the redirected profile. On headless POSIX systems the
runner also sets QT_QPA_PLATFORM=offscreen for Qt tests, and the react stage
always runs with CI=true so Jest never opens watch mode.

With --coverage the pytest stages record coverage of the top-level game and
qt_ui packages into coverage.xml at the repository root (later pytest stages
append, and the raw .coverage data file lives inside the run's temporary
profile so stale runs can't leak in); the react stage writes Jest coverage
with lcov.info under client/coverage/.

Requires only the Python standard library to orchestrate; the stages
themselves need the repository's development dependencies installed.
"""

from __future__ import annotations

import argparse
import importlib.util
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]

STAGE_ORDER: tuple[str, ...] = (
    "python",
    "lua",
    "react",
    "integration",
    "ui-acceptance",
    "dcs",
)
DEFAULT_STAGES: tuple[str, ...] = ("python", "lua", "react", "integration")
PYTEST_STAGES: tuple[str, ...] = (
    "python",
    "lua",
    "integration",
    "ui-acceptance",
    "dcs",
)
STAGE_MARKERS: dict[str, str] = {
    "python": "not fuzztest and not integration and not ui_acceptance and not dcs",
    "integration": "integration and not fuzztest and not ui_acceptance and not dcs",
    "ui-acceptance": "ui_acceptance",
    "dcs": "dcs",
}
LUA_STAGE = "lua"
REACT_STAGE = "react"
INTEGRATION_STAGE = "integration"
PYTHON_STAGE = "python"
LUA_WRAPPER = Path("tests") / "missiongenerator" / "test_lua_scripts.py"
CLIENT_DIR = Path("client")
COVERAGE_TARGETS: tuple[str, ...] = ("game", "qt_ui")
COVERAGE_DATA_FILE = ".coverage"
ISOLATED_HOME_ENV = "RUN_TESTS_ISOLATED_HOME"
STAGE_ENV = "RUN_TESTS_STAGE"
PYTEST_NO_TESTS_COLLECTED = 5


def say(message: str) -> None:
    """Print immediately so stage headers keep their place around child output."""
    print(message, flush=True)


def select_stages(requested: list[str] | None) -> list[str]:
    """Return the requested stages in canonical order, deduplicated."""
    chosen = set(requested) if requested else set(DEFAULT_STAGES)
    return [stage for stage in STAGE_ORDER if stage in chosen]


def pytest_test_paths(repo_root: Path) -> list[Path]:
    """Collectible test roots relative to the repo root.

    tests plus any in-package game/**/tests directory that exists.
    """
    roots = [repo_root / "tests"]
    roots.extend(sorted((repo_root / "game").glob("**/tests")))
    return [path.relative_to(repo_root) for path in roots if path.is_dir()]


def pytest_command(
    stage: str,
    repo_root: Path,
    coverage: bool,
    append_coverage: bool,
) -> list[str]:
    """Build the pytest invocation for a stage, relative to the repo root."""
    command = [sys.executable, "-m", "pytest", "-ra"]
    if stage == LUA_STAGE:
        command.append(LUA_WRAPPER.as_posix())
    else:
        command.extend(path.as_posix() for path in pytest_test_paths(repo_root))
        command.extend(["--ignore", LUA_WRAPPER.as_posix()])
        command.extend(["-m", STAGE_MARKERS[stage]])
    if coverage:
        command.extend(f"--cov={target}" for target in COVERAGE_TARGETS)
        if append_coverage:
            command.append("--cov-append")
    return command


def npm_executable_name() -> str:
    """The npm launcher name for this operating system."""
    return "npm.cmd" if os.name == "nt" else "npm"


def react_command(coverage: bool) -> list[str] | None:
    """Build the Jest invocation, or None when npm is unavailable."""
    npm = shutil.which(npm_executable_name())
    if npm is None:
        return None
    command = [
        npm,
        "test",
        "--",
        "--watch=false",
        "--watchAll=false",
        "--runInBand",
    ]
    if coverage:
        command.append("--coverage")
    return command


def apply_profile_isolation(env: dict[str, str], profile_root: Path) -> None:
    """Redirect user profile locations in env into profile_root.

    Shared by this runner for its child processes and by the root conftest.py
    for plain pytest runs, so both isolate identically. HOMEDRIVE/HOMEPATH
    matter on Windows only; elsewhere they mirror HOME harmlessly.
    """
    home = profile_root / "home"
    appdata = profile_root / "appdata"
    home.mkdir(parents=True, exist_ok=True)
    appdata.mkdir(parents=True, exist_ok=True)
    env["HOME"] = str(home)
    env["USERPROFILE"] = str(home)
    env["HOMEDRIVE"], env["HOMEPATH"] = os.path.splitdrive(str(home))
    env["LOCALAPPDATA"] = str(appdata)
    env["APPDATA"] = str(appdata)
    xdg_dirs = {
        "XDG_CACHE_HOME": "cache",
        "XDG_CONFIG_HOME": "config",
        "XDG_DATA_HOME": "data",
        "XDG_RUNTIME_DIR": "runtime",
        "XDG_STATE_HOME": "state",
    }
    for env_name, folder in xdg_dirs.items():
        directory = profile_root / folder
        if env_name == "XDG_RUNTIME_DIR":
            directory.mkdir(mode=0o700, exist_ok=True)
        else:
            directory.mkdir(exist_ok=True)
        env[env_name] = str(directory)
    env[ISOLATED_HOME_ENV] = str(home)


def isolated_child_environment(
    stage: str,
    profile_root: Path,
) -> dict[str, str]:
    """Child environment for one stage, isolated into the run's profile.

    When ISOLATED_HOME_ENV is set, the root conftest.py skips its own isolation
    so the runner and conftest stay consistent.
    """
    env = dict(os.environ)
    apply_profile_isolation(env, profile_root)
    env[STAGE_ENV] = stage
    if os.name != "nt" and not (env.get("DISPLAY") or env.get("WAYLAND_DISPLAY")):
        env.setdefault("QT_QPA_PLATFORM", "offscreen")
    return env


def run_stage(
    stage: str,
    repo_root: Path,
    env: dict[str, str],
    coverage: bool,
) -> tuple[bool, str]:
    """Run one stage and report (passed, detail)."""
    if stage == REACT_STAGE:
        command = react_command(coverage)
        if command is None:
            return False, "npm not found on PATH"
        workdir = repo_root / CLIENT_DIR
        env["CI"] = "true"
    else:
        if stage == LUA_STAGE and not (repo_root / LUA_WRAPPER).is_file():
            return False, f"missing Lua test wrapper: {LUA_WRAPPER.as_posix()}"
        command = pytest_command(
            stage,
            repo_root,
            coverage,
            append_coverage=stage != PYTHON_STAGE,
        )
        workdir = repo_root
    try:
        completed = subprocess.run(command, cwd=workdir, env=env)
    except OSError as error:
        return False, f"failed to launch {command[0]}: {error}"
    if completed.returncode == 0:
        return True, ""
    if completed.returncode == PYTEST_NO_TESTS_COLLECTED and stage in PYTEST_STAGES:
        if stage == INTEGRATION_STAGE:
            return True, "no integration tests collected yet"
        return False, "collected no tests"
    return False, f"exit code {completed.returncode}"


def coverage_prerequisites_missing(selected: list[str], coverage: bool) -> str | None:
    """Name a missing coverage dependency, if any."""
    if not coverage or not any(stage in PYTEST_STAGES for stage in selected):
        return None
    for module in ("pytest_cov", "coverage"):
        if importlib.util.find_spec(module) is None:
            return module
    return None


def write_coverage_xml(repo_root: Path, profile_root: Path) -> tuple[bool, str]:
    """Combine the pytest stage coverage data into coverage.xml.

    The raw data lives at COVERAGE_FILE inside the run's profile, which
    starts clean each run, so stale .coverage files never leak in.
    """
    env = dict(os.environ)
    env["COVERAGE_FILE"] = str(profile_root / COVERAGE_DATA_FILE)
    try:
        completed = subprocess.run(
            [sys.executable, "-m", "coverage", "xml", "-o", "coverage.xml"],
            cwd=repo_root,
            env=env,
        )
    except OSError as error:
        return False, f"failed to run coverage: {error}"
    if completed.returncode != 0:
        return False, f"coverage xml failed with exit code {completed.returncode}"
    return True, "wrote coverage.xml"


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Run the automated test suite stage by stage.",
    )
    parser.add_argument(
        "--stage",
        action="append",
        choices=STAGE_ORDER,
        metavar="NAME",
        help="stage to run; repeatable, default: " + " ".join(DEFAULT_STAGES),
    )
    parser.add_argument(
        "--coverage",
        action="store_true",
        help="record coverage: coverage.xml for pytest stages, "
        "client/coverage/lcov.info for the react stage",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None, repo_root: Path | None = None) -> int:
    args = parse_args(argv)
    root = repo_root if repo_root is not None else REPO_ROOT
    selected = select_stages(args.stage)
    coverage = args.coverage

    missing = coverage_prerequisites_missing(selected, coverage)
    if missing is not None:
        say(f"error: --coverage requires the '{missing}' module")
        return 2
    pytest_selected = any(stage in PYTEST_STAGES for stage in selected)
    if coverage and not pytest_selected:
        say(
            "note: --coverage selected without a pytest stage; coverage.xml "
            "is not generated"
        )

    results: list[tuple[str, bool, str]] = []
    profile_root = Path(tempfile.mkdtemp(prefix="liberation_test_profile_"))
    try:
        for stage in selected:
            say(f"== {stage} stage ==")
            env = isolated_child_environment(stage, profile_root)
            if coverage and stage in PYTEST_STAGES:
                env["COVERAGE_FILE"] = str(profile_root / COVERAGE_DATA_FILE)
            passed, detail = run_stage(stage, root, env, coverage)
            results.append((stage, passed, detail))
            say("")
        if coverage and pytest_selected:
            results.append(("coverage", *write_coverage_xml(root, profile_root)))
    finally:
        shutil.rmtree(profile_root, ignore_errors=True)

    say("== summary ==")
    failed = False
    for stage, passed, detail in results:
        status = "PASS" if passed else "FAIL"
        suffix = f" ({detail})" if detail else ""
        say(f"{stage}: {status}{suffix}")
        failed = failed or not passed
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
