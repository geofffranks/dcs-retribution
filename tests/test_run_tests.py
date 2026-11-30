"""Regression tests for scripts/run_tests.py and the root conftest.py."""

from __future__ import annotations

import contextlib
import importlib.util
import io
import os
import subprocess
import sys
import tempfile
from pathlib import Path
from types import ModuleType

import pytest

REPO_ROOT = Path(__file__).resolve().parents[1]
RUNNER_PATH = REPO_ROOT / "scripts" / "run_tests.py"
CONFTEST_PATH = REPO_ROOT / "conftest.py"

SAMPLE_TEST = "import game\n\n\ndef test_ok() -> None:\n    assert True\n"
FAILING_TEST = "def test_bad() -> None:\n    assert False\n"
PASSING_WRAPPER = "def test_lua_wrapper_runs() -> None:\n    assert True\n"
FAILING_WRAPPER = "def test_wrapper_must_not_run() -> None:\n    assert False\n"

ISOLATION_CHECK_TEMPLATE = """import os
import tempfile


def test_profile_is_isolated() -> None:
    temp_root = tempfile.gettempdir()
    assert os.environ["HOME"].startswith(temp_root)
    assert os.environ["USERPROFILE"] == os.environ["HOME"]
    assert os.environ["{isolated_env}"] == os.environ["HOME"]
    assert os.environ["XDG_DATA_HOME"].startswith(temp_root)
    assert os.environ["XDG_RUNTIME_DIR"].startswith(temp_root)
    assert os.environ["HOMEPATH"].endswith("home")
    assert os.environ["{stage_env}"] == "{stage}"
"""


@pytest.fixture(scope="session")
def runner() -> ModuleType:
    """The scripts/run_tests.py module loaded directly from its file."""
    spec = importlib.util.spec_from_file_location("run_tests_regression", RUNNER_PATH)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def load_conftest() -> ModuleType:
    """Load the repo-root conftest as a fresh module object."""
    spec = importlib.util.spec_from_file_location("conftest_regression", CONFTEST_PATH)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def make_repo(tmp_path: Path) -> Path:
    """A minimal fake checkout: one passing test and a game package."""
    repo = tmp_path / "repo"
    (repo / "game").mkdir(parents=True)
    (repo / "game" / "__init__.py").write_text("", encoding="utf-8")
    tests = repo / "tests"
    tests.mkdir()
    (tests / "test_sample.py").write_text(SAMPLE_TEST, encoding="utf-8")
    return repo


def add_wrapper(repo: Path, source: str) -> None:
    wrapper_dir = repo / "tests" / "missiongenerator"
    wrapper_dir.mkdir()
    (wrapper_dir / "test_lua_scripts.py").write_text(source, encoding="utf-8")


def run_runner(runner: ModuleType, argv: list[str], repo_root: Path) -> tuple[int, str]:
    stdout = io.StringIO()
    with contextlib.redirect_stdout(stdout):
        code = runner.main(list(argv), repo_root=repo_root)
    return code, stdout.getvalue()


def test_default_stages(runner: ModuleType) -> None:
    assert runner.DEFAULT_STAGES == ("python", "lua", "react", "integration")
    assert runner.select_stages(None) == [
        "python",
        "lua",
        "react",
        "integration",
    ]


def test_select_stages_is_canonical_and_deduplicated(runner: ModuleType) -> None:
    assert runner.select_stages(["react", "dcs", "python"]) == [
        "python",
        "react",
        "dcs",
    ]
    assert runner.select_stages(["lua", "lua"]) == ["lua"]


def test_unknown_stage_is_rejected(runner: ModuleType) -> None:
    with pytest.raises(SystemExit) as excinfo:
        runner.parse_args(["--stage", "bogus"])
    assert excinfo.value.code == 2


def test_stage_flag_is_repeatable(runner: ModuleType) -> None:
    args = runner.parse_args(["--stage", "python", "--stage", "integration"])
    assert args.stage == ["python", "integration"]


def test_python_stage_command(runner: ModuleType, tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    command = runner.pytest_command("python", repo, False, append_coverage=False)
    assert command == [
        sys.executable,
        "-m",
        "pytest",
        "-ra",
        "tests",
        "--ignore",
        "tests/missiongenerator/test_lua_scripts.py",
        "-m",
        "not fuzztest and not integration and not ui_acceptance and not dcs",
    ]


def test_python_stage_includes_existing_package_tests(
    runner: ModuleType, tmp_path: Path
) -> None:
    repo = make_repo(tmp_path)
    (repo / "game" / "plugins" / "tests").mkdir(parents=True)
    (repo / "game" / "missiongenerator" / "tests").mkdir(parents=True)
    command = runner.pytest_command("python", repo, False, append_coverage=False)
    roots = command[4 : command.index("--ignore")]
    assert roots == [
        "tests",
        "game/missiongenerator/tests",
        "game/plugins/tests",
    ]


def test_lua_stage_command(runner: ModuleType, tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    command = runner.pytest_command("lua", repo, False, append_coverage=True)
    assert command == [
        sys.executable,
        "-m",
        "pytest",
        "-ra",
        "tests/missiongenerator/test_lua_scripts.py",
    ]


@pytest.mark.parametrize(
    ("stage", "marker"),
    [
        (
            "integration",
            "integration and not fuzztest and not ui_acceptance and not dcs",
        ),
        ("ui-acceptance", "ui_acceptance"),
        ("dcs", "dcs"),
    ],
)
def test_marker_stage_commands(
    runner: ModuleType, tmp_path: Path, stage: str, marker: str
) -> None:
    repo = make_repo(tmp_path)
    command = runner.pytest_command(stage, repo, False, append_coverage=False)
    assert "--ignore" in command
    assert command[-2:] == ["-m", marker]


@pytest.mark.parametrize(
    ("mark", "stage"), [("dcs", "dcs"), ("ui_acceptance", "ui-acceptance")]
)
def test_integration_does_not_run_opt_in_tests(
    runner: ModuleType, tmp_path: Path, mark: str, stage: str
) -> None:
    repo = make_repo(tmp_path)
    (repo / "pytest.ini").write_text(
        "[pytest]\nmarkers =\n    integration: integration\n"
        "    dcs: real DCS\n    ui_acceptance: UI acceptance\n",
        encoding="utf-8",
    )
    (repo / "tests" / "test_opt_in.py").write_text(
        f"import pytest\n@pytest.mark.integration\n@pytest.mark.{mark}\n"
        "def test_opt_in():\n    raise AssertionError('opt-in test ran')\n",
        encoding="utf-8",
    )
    code, output = run_runner(runner, ["--stage", "integration"], repo)
    assert code == 0 and "no integration tests collected" in output
    code, output = run_runner(runner, ["--stage", stage], repo)
    assert code == 1 and f"{stage}: FAIL" in output


@pytest.mark.parametrize(
    ("directory", "stage"), [("real_dcs", "dcs"), ("ui_acceptance", "ui-acceptance")]
)
def test_host_only_paths_are_not_imported_without_opt_in(
    runner: ModuleType, tmp_path: Path, directory: str, stage: str
) -> None:
    repo = make_repo(tmp_path)
    (repo / "scripts").mkdir()
    (repo / "scripts" / RUNNER_PATH.name).write_bytes(RUNNER_PATH.read_bytes())
    (repo / CONFTEST_PATH.name).write_bytes(CONFTEST_PATH.read_bytes())
    opt_in = repo / "tests" / directory
    opt_in.mkdir()
    (opt_in / "conftest.py").write_text(
        "raise RuntimeError('host prerequisite is missing')\n", encoding="utf-8"
    )
    (opt_in / "test_host.py").write_text(PASSING_WRAPPER, encoding="utf-8")
    code, output = run_runner(
        runner, ["--stage", "python", "--stage", "integration"], repo
    )
    assert code == 0 and "python: PASS" in output
    assert "integration: PASS (no integration tests collected" in output
    code, output = run_runner(runner, ["--stage", stage], repo)
    assert code == 1 and f"{stage}: FAIL (exit code 2)" in output


def test_coverage_flags(runner: ModuleType, tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    python_command = runner.pytest_command("python", repo, True, append_coverage=False)
    assert "--cov=game" in python_command
    assert "--cov=qt_ui" in python_command
    assert "--cov-append" not in python_command
    integration_command = runner.pytest_command(
        "integration", repo, True, append_coverage=True
    )
    assert "--cov-append" in integration_command
    plain_command = runner.pytest_command("python", repo, False, append_coverage=False)
    assert not any(arg.startswith("--cov") for arg in plain_command)


def test_react_command_shape(
    runner: ModuleType, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(runner.shutil, "which", lambda name: "npm")
    assert runner.react_command(False) == [
        "npm",
        "test",
        "--",
        "--watch=false",
        "--watchAll=false",
        "--runInBand",
    ]
    assert runner.react_command(True) == [
        "npm",
        "test",
        "--",
        "--watch=false",
        "--watchAll=false",
        "--runInBand",
        "--coverage",
    ]


def test_react_resolves_os_specific_npm(
    runner: ModuleType, monkeypatch: pytest.MonkeyPatch
) -> None:
    requested: list[str] = []

    def fake_which(name: str) -> str:
        requested.append(name)
        return "/usr/bin/npm"

    monkeypatch.setattr(runner.shutil, "which", fake_which)
    assert runner.react_command(False) == [
        "/usr/bin/npm",
        "test",
        "--",
        "--watch=false",
        "--watchAll=false",
        "--runInBand",
    ]
    assert requested == [runner.npm_executable_name()]
    monkeypatch.setattr(runner.os, "name", "nt")
    assert runner.npm_executable_name() == "npm.cmd"


def test_profile_isolation_redirects_user_locations(
    runner: ModuleType, tmp_path: Path
) -> None:
    env: dict[str, str] = {}
    runner.apply_profile_isolation(env, tmp_path)
    home = str(tmp_path / "home")
    appdata = str(tmp_path / "appdata")
    assert env["HOME"] == home
    assert env["USERPROFILE"] == home
    assert env[runner.ISOLATED_HOME_ENV] == home
    assert env["LOCALAPPDATA"] == appdata
    assert env["APPDATA"] == appdata
    drive, tail = os.path.splitdrive(home)
    assert env["HOMEDRIVE"] == drive
    assert env["HOMEPATH"] == tail
    for env_name, folder in (
        ("XDG_CACHE_HOME", "cache"),
        ("XDG_CONFIG_HOME", "config"),
        ("XDG_DATA_HOME", "data"),
        ("XDG_RUNTIME_DIR", "runtime"),
        ("XDG_STATE_HOME", "state"),
    ):
        assert env[env_name] == str(tmp_path / folder)
    assert (tmp_path / "runtime").is_dir()


def test_profile_isolation_is_reusable_across_stages(
    runner: ModuleType, tmp_path: Path
) -> None:
    env_a: dict[str, str] = {}
    env_b: dict[str, str] = {}
    runner.apply_profile_isolation(env_a, tmp_path)
    runner.apply_profile_isolation(env_b, tmp_path)
    assert env_a["HOME"] == env_b["HOME"]
    assert env_a[runner.ISOLATED_HOME_ENV] == env_b[runner.ISOLATED_HOME_ENV]


def test_child_environment_sets_stage_and_headless_qt(
    runner: ModuleType, tmp_path: Path
) -> None:
    env = runner.isolated_child_environment("python", tmp_path)
    assert env[runner.STAGE_ENV] == "python"
    assert env[runner.ISOLATED_HOME_ENV] == env["HOME"]
    if os.name != "nt" and not (env.get("DISPLAY") or env.get("WAYLAND_DISPLAY")):
        assert env["QT_QPA_PLATFORM"] == "offscreen"


def test_coverage_prerequisites(
    runner: ModuleType, monkeypatch: pytest.MonkeyPatch
) -> None:
    assert runner.coverage_prerequisites_missing(["python"], False) is None
    assert runner.coverage_prerequisites_missing(["react"], True) is None

    def no_modules(name: str) -> ModuleType | None:
        return None

    monkeypatch.setattr(runner.importlib.util, "find_spec", no_modules)
    assert runner.coverage_prerequisites_missing(["python"], True) == "pytest_cov"


def test_python_stage_passes(runner: ModuleType, tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    code, output = run_runner(runner, ["--stage", "python"], repo)
    assert code == 0
    assert "python: PASS" in output


def test_python_stage_failure_is_reported(runner: ModuleType, tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    (repo / "tests" / "test_bad.py").write_text(FAILING_TEST, encoding="utf-8")
    code, output = run_runner(runner, ["--stage", "python"], repo)
    assert code == 1
    assert "python: FAIL" in output


def test_integration_stage_allows_empty(runner: ModuleType, tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    code, output = run_runner(runner, ["--stage", "integration"], repo)
    assert code == 0
    assert "integration: PASS (no integration tests collected yet)" in output


def test_python_stage_empty_collection_fails(
    runner: ModuleType, tmp_path: Path
) -> None:
    repo = tmp_path / "repo"
    (repo / "tests").mkdir(parents=True)
    code, output = run_runner(runner, ["--stage", "python"], repo)
    assert code == 1
    assert "python: FAIL (collected no tests)" in output


def test_every_selected_stage_runs_despite_failures(
    runner: ModuleType, tmp_path: Path
) -> None:
    repo = make_repo(tmp_path)
    (repo / "tests" / "test_bad.py").write_text(FAILING_TEST, encoding="utf-8")
    code, output = run_runner(
        runner, ["--stage", "integration", "--stage", "python"], repo
    )
    assert code == 1
    assert output.index("== python stage ==") < output.index("== integration stage ==")
    assert "python: FAIL" in output
    assert "integration: PASS (no integration tests collected yet)" in output


def test_default_selection_runs_all_default_stages(
    runner: ModuleType, tmp_path: Path
) -> None:
    repo = make_repo(tmp_path)
    code, output = run_runner(runner, [], repo)
    assert code == 1  # the lua wrapper and the client project don't exist here
    assert "python: PASS" in output
    assert "lua: FAIL (missing Lua test wrapper" in output
    assert "react: FAIL" in output
    assert "integration: PASS (no integration tests collected yet)" in output


def test_lua_stage_without_wrapper_fails(runner: ModuleType, tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    code, output = run_runner(runner, ["--stage", "lua"], repo)
    assert code == 1
    assert "lua: FAIL (missing Lua test wrapper:" in output


def test_lua_stage_runs_only_the_wrapper(runner: ModuleType, tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_wrapper(repo, PASSING_WRAPPER)
    (repo / "tests" / "test_bad.py").write_text(FAILING_TEST, encoding="utf-8")
    code, output = run_runner(runner, ["--stage", "lua"], repo)
    assert code == 0
    assert "lua: PASS" in output


def test_python_stage_ignores_the_wrapper(runner: ModuleType, tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_wrapper(repo, FAILING_WRAPPER)
    code, output = run_runner(runner, ["--stage", "python"], repo)
    assert code == 0
    assert "python: PASS" in output


def test_child_processes_get_an_isolated_profile(
    runner: ModuleType, tmp_path: Path, capfd: pytest.CaptureFixture[str]
) -> None:
    repo = make_repo(tmp_path)
    source = ISOLATION_CHECK_TEMPLATE.format(
        isolated_env=runner.ISOLATED_HOME_ENV,
        stage_env=runner.STAGE_ENV,
        stage="python",
    )
    (repo / "tests" / "test_isolation.py").write_text(source, encoding="utf-8")
    code, output = run_runner(runner, ["--stage", "python"], repo)
    assert code == 0
    child_output = capfd.readouterr().out
    assert "2 passed" in child_output
    assert os.environ["HOME"].startswith(tempfile.gettempdir())


def test_react_stage_without_npm_fails(
    runner: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    repo = make_repo(tmp_path)
    monkeypatch.setattr(runner.shutil, "which", lambda name: None)
    code, output = run_runner(runner, ["--stage", "react"], repo)
    assert code == 1
    assert "react: FAIL (npm not found on PATH)" in output


def test_stage_launch_errors_abort_the_stage(
    runner: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    repo = make_repo(tmp_path)

    def raise_oserror(
        *args: object, **kwargs: object
    ) -> subprocess.CompletedProcess[str]:
        raise OSError("launch denied")

    monkeypatch.setattr(runner.subprocess, "run", raise_oserror)
    code, output = run_runner(runner, ["--stage", "python"], repo)
    assert code == 1
    assert "python: FAIL (failed to launch" in output


def test_exit_five_semantics_scoped_to_pytest_stages(
    runner: ModuleType, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    completed: subprocess.CompletedProcess[object] = subprocess.CompletedProcess(
        args=[], returncode=5
    )
    monkeypatch.setattr(runner.subprocess, "run", lambda *args, **kwargs: completed)
    assert runner.run_stage("react", tmp_path, {}, False) == (False, "exit code 5")
    assert runner.run_stage("python", tmp_path, {}, False) == (
        False,
        "collected no tests",
    )
    assert runner.run_stage("integration", tmp_path, {}, False) == (
        True,
        "no integration tests collected yet",
    )


def test_coverage_combines_clean_data_into_xml(
    runner: ModuleType, tmp_path: Path
) -> None:
    repo = make_repo(tmp_path)
    code, output = run_runner(
        runner, ["--stage", "python", "--stage", "integration", "--coverage"], repo
    )
    assert code == 0
    assert (repo / "coverage.xml").is_file()
    assert not (repo / ".coverage").exists()
    assert "coverage: PASS (wrote coverage.xml)" in output
    assert "integration: PASS (no integration tests collected yet)" in output


def test_coverage_without_pytest_stage_is_skipped(
    runner: ModuleType, tmp_path: Path
) -> None:
    repo = tmp_path / "repo"
    (repo / "client").mkdir(parents=True)
    code, output = run_runner(runner, ["--stage", "react", "--coverage"], repo)
    assert "coverage.xml is not generated" in output


def test_conftest_isolates_plain_runs(monkeypatch: pytest.MonkeyPatch) -> None:
    runner_module = load_conftest().run_tests
    monkeypatch.delenv(runner_module.ISOLATED_HOME_ENV, raising=False)
    monkeypatch.setenv("HOME", "/definitely/real/home")
    monkeypatch.setenv("USERPROFILE", "/definitely/real/home")
    load_conftest()
    home = os.environ["HOME"]
    assert home.startswith(tempfile.gettempdir())
    assert home != "/definitely/real/home"
    assert os.environ["USERPROFILE"] == home
    assert os.environ[runner_module.ISOLATED_HOME_ENV] == home


def test_conftest_defers_to_runner_isolation(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    runner_module = load_conftest().run_tests
    monkeypatch.setenv(runner_module.ISOLATED_HOME_ENV, str(tmp_path / "preset"))
    before = os.environ.get("HOME")
    load_conftest()
    assert os.environ.get("HOME") == before


def test_conftest_ignores_lua_wrapper_except_lua_stage(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    runner_module = load_conftest().run_tests
    monkeypatch.delenv(runner_module.ISOLATED_HOME_ENV, raising=False)
    monkeypatch.delenv(runner_module.STAGE_ENV, raising=False)
    ignored = ["tests/ui_acceptance", "tests/real_dcs"]
    default_ignored = [runner_module.LUA_WRAPPER.as_posix(), *ignored]
    assert load_conftest().collect_ignore == default_ignored
    monkeypatch.setenv(runner_module.STAGE_ENV, runner_module.LUA_STAGE)
    assert load_conftest().collect_ignore == ignored
    monkeypatch.setenv(runner_module.STAGE_ENV, "python")
    assert load_conftest().collect_ignore == default_ignored
