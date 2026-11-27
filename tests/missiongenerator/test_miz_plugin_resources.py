from __future__ import annotations

import re
import zipfile
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest
from dcs import Mission

from game.missiongenerator.luagenerator import LuaGenerator
from game.missiongenerator.missiondata import MissionData
from game.plugins import LuaPluginManager
from game.settings import Settings
from game.pretense.pretenseluagenerator import PretenseLuaGenerator


@pytest.fixture
def enabled_plugins(monkeypatch: pytest.MonkeyPatch) -> list[Any]:
    monkeypatch.setattr(LuaPluginManager, "_plugins_loaded", False)
    monkeypatch.setattr(LuaPluginManager, "_plugins", {})
    plugins = LuaPluginManager.plugins()
    settings = Settings()
    for plugin in plugins:
        plugin.set_settings(settings)
        if plugin.identifier in {"base", "ctld", "airboss"}:
            plugin.set_value(True)
    return plugins


def _pretense_game() -> SimpleNamespace:
    return SimpleNamespace(
        settings=SimpleNamespace(
            pretense_maxdistfromfront_distance=100,
            pretense_controllable_carrier=False,
            pretense_extra_zone_connections=0,
            player_skill="High",
            enemy_vehicle_skill="High",
        ),
        theater=SimpleNamespace(controlpoints=[]),
        pretense_air={1: {}, 2: {}},
        pretense_ground_supply={1: {}, 2: {}},
        pretense_ground_assault={1: {}, 2: {}},
        pretense_air_groups={},
        pretense_carrier_zones=[],
        blue=SimpleNamespace(),
        red=SimpleNamespace(),
        coalitions=[],
    )


@pytest.mark.parametrize("pretense", [False, True], ids=["normal", "pretense"])
def test_production_lua_bootstrap_saves_miz_with_plugin_scripts_and_assets(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    enabled_plugins: list[Any],
    pretense: bool,
) -> None:
    mission = Mission()
    mission_data = MissionData()
    generator: LuaGenerator | PretenseLuaGenerator
    if pretense:
        generator = PretenseLuaGenerator.__new__(PretenseLuaGenerator)
        monkeypatch.setattr(generator, "game", _pretense_game(), raising=False)
        generator.mission = mission
        generator.mission_data = mission_data
        generator.plugin_scripts = []
        # These methods only build campaign-specific payload. Keep the production
        # Pretense bootstrap, compiled script, init trigger, and plugin injection.
        monkeypatch.setattr(
            generator,
            "generate_pretense_ground_groups",
            lambda _side: "",
        )
        monkeypatch.setattr(
            generator,
            "generate_pretense_ground_livery_overrides",
            lambda: "",
        )
    else:
        generator = LuaGenerator.__new__(LuaGenerator)
        monkeypatch.setattr(
            generator,
            "game",
            SimpleNamespace(settings=Settings(), theater=SimpleNamespace()),
            raising=False,
        )
        generator.mission = mission
        generator.mission_data = mission_data
        generator.plugin_scripts = []

    # Mission-specific data is unrelated to plugin startup wiring; retain the
    # production LuaGenerator.generate() flow and all manifest work orders.
    monkeypatch.setattr(generator, "generate_plugin_data", lambda: None)
    generator.generate()

    output = tmp_path / ("pretense.miz" if pretense else "normal.miz")
    mission.save(output)
    with zipfile.ZipFile(output) as miz:
        names = miz.namelist()
        mission_text = miz.read("mission").decode("utf-8")
        map_resource = miz.read("l10n/DEFAULT/mapResource").decode("utf-8")
        resources = dict(
            re.findall(r'\["(ResKey_\d+)"\]\s*=\s*"([^"]+)"', map_resource)
        )
        trigger_actions = re.search(
            r'\["trig"\]\s*=\s*\{(.*?)\n\s*\},\s*\["trigrules"\]',
            mission_text,
            re.DOTALL,
        )
        assert trigger_actions is not None
        trigger_text = trigger_actions.group(1)
        trigger_offset = trigger_actions.start(1)
        startup_actions = list(
            re.finditer(
                r'a_do_script_file\(getValueResourceByKey\(\\?"(ResKey_\d+)\\?"\)\);',
                trigger_text,
            )
        )
        startup_keys = [match.group(1) for match in startup_actions]

        def startup_position(resource: str) -> int:
            matching_keys = [
                key for key, filename in resources.items() if filename == resource
            ]
            assert len(matching_keys) == 1, f"Expected one map resource for {resource}"
            key = matching_keys[0]
            matching_actions = [
                action for action in startup_actions if action.group(1) == key
            ]
            assert (
                len(matching_actions) == 1
            ), f"Expected one startup action for {resource}"
            return trigger_offset + matching_actions[0].start()

        assert sum(name.endswith("/Moose.lua") for name in names) == 1
        assert startup_position("Moose.lua") < startup_position("retribution_utils.lua")
        assert startup_position("retribution_utils.lua") < startup_position("CTLD.lua")
        assert startup_position("CTLD.lua") < startup_position("airboss.lua")
        assert any(name.endswith("AIRBOSS-Noise.ogg") for name in names)
        mist_keys = {
            key for key, filename in resources.items() if "mist" in filename.lower()
        }
        assert not mist_keys, "MIST must not appear in mapResource"
        mist_action_keys = [
            key for key in startup_keys if "mist" in resources.get(key, "").lower()
        ]
        assert not mist_action_keys, "MIST must not have a startup action"
        assert not any("mist" in name.lower() for name in names)
        if pretense:
            compiled_position = startup_position("pretense_compiled.lua")
            pretense_init_position = mission_text.index("local savefile =")
            assert startup_position("Moose.lua") < compiled_position
            assert startup_position("retribution_utils.lua") < compiled_position
            assert compiled_position < pretense_init_position
