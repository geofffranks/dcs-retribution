"""Run repository-owned Lua unit scripts under Lua 5.1 without DCS."""

from pathlib import Path
import subprocess

from lupa.lua51 import LuaRuntime
import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
# Keys are the scripts this harness knows how to run. Values are any UTF-8
# fixtures each script needs injected into its fresh Lua runtime.
LUA_TESTS: dict[str, dict[str, str]] = {
    "tests/missiongenerator/land_relocate_test.lua": {},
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
