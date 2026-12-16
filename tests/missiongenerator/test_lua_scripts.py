"""Run repository-owned Lua under Lua 5.1 without DCS.

This module is the runner's lua stage: scripts/run_tests.py passes exactly
this file to pytest, and every other pytest stage ignores it, so Lua-driven
checks report under the Lua layer only. Every repository-owned ``*_test.lua``
is registered one-to-one below and the discovery check keeps that list
honest. The shipped plugin scripts get their own guardrails: every plugin
script must at least compile as Lua 5.1 (the interpreter DCS runs mission
scripts on), none may depend on MIST any more, and Pretense must not
overwrite MOOSE classes.
"""

from __future__ import annotations

import re
import subprocess
from pathlib import Path
from typing import Any

import pytest
from lupa.lua51 import LuaRuntime

REPO_ROOT = Path(__file__).resolve().parents[2]
PLUGINS_DIR = REPO_ROOT / "resources" / "plugins"

# Keys are the scripts this harness knows how to run. Values are any UTF-8
# fixtures each script needs injected into its fresh Lua runtime.
LUA_TESTS: dict[str, dict[str, str]] = {
    "tests/missiongenerator/airboss_awacs_deferred_start_test.lua": {},
    "tests/missiongenerator/ctld_aircraft_menus_test.lua": {},
    "tests/missiongenerator/dcs_retribution_ejection_test.lua": {},
    "tests/missiongenerator/dcs_retribution_events_test.lua": {},
    "tests/missiongenerator/intercept_timer_test.lua": {},
    "tests/missiongenerator/land_relocate_test.lua": {},
    "tests/missiongenerator/menu_command_binding_test.lua": {
        # The test extracts inspected MOOSE definitions out of the bundled
        # source instead of executing the full mission initialization.
        "MOOSE_SOURCE": "resources/plugins/base/Moose.lua",
    },
    "tests/missiongenerator/moose_csar_menu_test.lua": {},
    "tests/missiongenerator/opscsar_abandoned_client_test.lua": {},
    "tests/missiongenerator/opscsar_dynamic_survivor_test.lua": {},
    "tests/missiongenerator/opscsar_multiclient_test.lua": {},
    "tests/missiongenerator/opscsar_pilot_identity_test.lua": {},
    "tests/missiongenerator/opscsar_rescue_evidence_test.lua": {},
    "tests/missiongenerator/qra_filter_test.lua": {},
    "tests/missiongenerator/retribution_utils_test.lua": {},
}


def test_all_lua_scripts_have_a_runner() -> None:
    # Git does not recurse into submodules; its standard exclusions cover
    # ignored dependencies, virtual environments and linked worktrees.
    output = subprocess.check_output(
        [
            "git",
            "ls-files",
            "--cached",
            "--others",
            "--exclude-standard",
            "-z",
            "--",
            ":(glob)**/*_test.lua",
            ":(exclude,glob)**/node_modules/**",
            ":(exclude,glob)**/.worktrees/**",
            ":(exclude,glob)**/.venv/**",
        ],
        cwd=REPO_ROOT,
    )
    discovered = set(output.decode("utf-8").split("\0")) - {""}
    registered = set(LUA_TESTS)
    assert discovered == registered, (
        f"Lua scripts with no runner: {sorted(discovered - registered)}; "
        f"registered Lua scripts not discovered: {sorted(registered - discovered)}"
    )


@pytest.mark.parametrize("script", LUA_TESTS, ids=lambda path: Path(path).stem)
def test_lua_script(script: str, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.chdir(REPO_ROOT)
    lua = LuaRuntime(unpack_returned_tuples=True)
    for global_name, fixture in LUA_TESTS[script].items():
        lua.globals()[global_name] = (REPO_ROOT / fixture).read_text(encoding="utf-8")
    lua.execute((REPO_ROOT / script).read_text(encoding="utf-8-sig"), name=f"@{script}")


# The Pretense init script is assembled from these fragments by
# PretenseLuaGenerator (with generated Lua in between), so they only compile
# once concatenated.
PRETENSE_INIT_FRAGMENTS = (
    "init_header.lua",
    "init_body_1.lua",
    "init_body_2.lua",
    "init_body_3.lua",
    "init_footer.lua",
)

MIST_REFERENCE = re.compile(r"\bmist\s*\.\s*\w+|\bmist\s*\[")
MOOSE_CLASS_DEFINITION = re.compile(r"^([A-Z][A-Z0-9_]*)\s*=\s*\{\s*$", re.MULTILINE)
GLOBAL_ASSIGNMENT = re.compile(r"^\s*([A-Za-z_]\w*)\s*=[^=]", re.MULTILINE)


def _plugin_scripts() -> list[Path]:
    return sorted(
        path
        for path in PLUGINS_DIR.rglob("*.lua")
        if path.name not in PRETENSE_INIT_FRAGMENTS
    )


def _read(path: Path) -> str:
    return path.read_text(encoding="utf-8-sig", errors="replace")


def _compile(source: str, chunk_name: str) -> Any:
    """Compiles Lua source without running it; returns the error message or None."""
    lua = LuaRuntime(unpack_returned_tuples=True)
    compile_chunk = lua.eval(
        "function(source, name) local chunk, err = loadstring(source, name) "
        "return err end"
    )
    return compile_chunk(source, f"@{chunk_name}")


@pytest.mark.parametrize(
    "script", _plugin_scripts(), ids=lambda p: p.relative_to(PLUGINS_DIR).as_posix()
)
def test_plugin_script_compiles_as_lua_5_1(script: Path) -> None:
    assert _compile(_read(script), script.name) is None


def test_pretense_init_fragments_compile_when_assembled() -> None:
    source = "\n".join(
        _read(PLUGINS_DIR / "pretense" / fragment)
        for fragment in PRETENSE_INIT_FRAGMENTS
    )
    assert _compile(source, "pretense_init") is None


@pytest.mark.parametrize(
    "script",
    [p for p in PLUGINS_DIR.rglob("*.lua") if p.name != "Moose.lua"],
    ids=lambda p: p.relative_to(PLUGINS_DIR).as_posix(),
)
def test_plugin_script_does_not_use_mist(script: Path) -> None:
    code_lines = [
        line
        for line in _read(script).splitlines()
        if not line.lstrip().startswith("--")
    ]
    offenders = [line.strip() for line in code_lines if MIST_REFERENCE.search(line)]
    assert not offenders, f"{script.name} still calls MIST: {offenders[:5]}"


def test_mist_is_not_shipped() -> None:
    assert not list(PLUGINS_DIR.rglob("mist*.lua"))


def test_pretense_does_not_overwrite_moose_classes() -> None:
    """Pretense missions load MOOSE first, so a Pretense global named like a
    MOOSE class (SEAD, CSAR, ...) would replace that class for every later
    script."""
    moose = _read(PLUGINS_DIR / "base" / "Moose.lua")
    moose_classes = set(MOOSE_CLASS_DEFINITION.findall(moose))
    moose_classes = {name for name in moose_classes if f'ClassName="{name}"' in moose}
    assert {"SEAD", "CSAR", "SPAWN"} <= moose_classes
    clashes = {
        f"{script.name}: {name}"
        for script in (PLUGINS_DIR / "pretense").glob("*.lua")
        for name in GLOBAL_ASSIGNMENT.findall(_read(script))
        if name in moose_classes
    }
    assert not clashes
