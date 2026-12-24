from __future__ import annotations

import shutil
import subprocess
from pathlib import Path
from types import SimpleNamespace
from typing import Any, cast
from uuid import UUID

import pytest
from dcs.unit import Unit

from game.ato import FlightType
from game.ato.flight import Flight
from game.ato.flightwaypointtype import FlightWaypointType
from game.data.units import UnitClass
from game.missiongenerator.aircraft.flightdata import FlightData
from game.missiongenerator.luagenerator import LuaData
from game.missiongenerator.missiondata import MissionData
from game.missiongenerator.reportingmetadata import ReportingMetadataGenerator
from game.theater import TheaterUnit
from game.theater.player import Player
from game.unitmap import FlyingUnit, TheaterUnitMapping, UnitMap

REPO_ROOT = Path(__file__).parents[1]
HARNESS = (
    REPO_ROOT / "tests" / "resources" / "lua" / "recon_kicas_integrated_harness.lua"
)
REPORTING = REPO_ROOT / "resources" / "plugins" / "base" / "recon_reporting.lua"
KICAS = REPO_ROOT / "resources" / "plugins" / "base" / "kicas.lua"
INTERPRETERS = [
    interpreter
    for name in ("lua", "luajit")
    if (interpreter := shutil.which(name)) is not None
]

pytestmark = pytest.mark.skipif(
    not INTERPRETERS,
    reason="no Lua interpreter available for the integrated stub harness",
)


def generated_metadata_lua() -> str:
    """Serialize metadata through the production generator/LuaData path."""
    site_id = UUID("11111111-1111-1111-1111-111111111111")
    unknown_site_id = UUID("22222222-2222-2222-2222-222222222222")

    def ground_object(uuid: UUID, x: float, y: float) -> Any:
        return SimpleNamespace(
            id=uuid,
            position=SimpleNamespace(x=x, y=y),
            control_point=SimpleNamespace(captured=Player.RED),
            is_friendly=lambda to_player: False,
        )

    site = ground_object(site_id, 1000, 1000)
    unknown_site = ground_object(unknown_site_id, 50000, 50000)
    classes = [
        ("AAA observed", UnitClass.AAA),
        ("SAM observed", UnitClass.SHORAD),
        ("Armor observed", UnitClass.TANK),
        ("Building observed", UnitClass.FORTIFICATION),
        ("AAA sibling unseen", UnitClass.AAA),
        ("Unknown contact", UnitClass.AAA),
    ]
    unit_map = UnitMap()
    for index, (name, unit_class) in enumerate(classes, start=101):
        theater_unit = cast(
            TheaterUnit,
            SimpleNamespace(
                ground_object=site,
                unit_type=SimpleNamespace(unit_class=unit_class),
                id=index + 1000,
                type=SimpleNamespace(id=name.replace(" observed", "-type")),
                is_anti_air=unit_class in {UnitClass.AAA, UnitClass.SHORAD},
            ),
        )
        dcs_unit = cast(Unit, SimpleNamespace(name=name, id=index))
        unit_map.theater_objects[name] = TheaterUnitMapping(theater_unit, dcs_unit)
    unknown_theater_unit = cast(
        TheaterUnit,
        SimpleNamespace(
            ground_object=unknown_site,
            unit_type=SimpleNamespace(unit_class=UnitClass.AAA),
            id=2006,
            type=SimpleNamespace(id="AAA-hidden-type"),
            is_anti_air=True,
        ),
    )
    unit_map.theater_objects["Unknown contact"] = TheaterUnitMapping(
        unknown_theater_unit,
        cast(Unit, SimpleNamespace(name="Unknown contact", id=106)),
    )
    unit_map.aircraft["Recon KICAS-1"] = FlyingUnit(
        flight=cast(Flight, SimpleNamespace(group_id=41)), pilot=None
    )
    flight_unit_player = SimpleNamespace(name="Recon KICAS-1", is_human=lambda: True)
    flight_unit_ai = SimpleNamespace(name="Recon KICAS-2", is_human=lambda: False)
    flight = cast(
        FlightData,
        SimpleNamespace(
            friendly=Player.BLUE,
            units=[flight_unit_player, flight_unit_ai],
            client_units=[flight_unit_player],
            flight_type=FlightType.KICAS,
            callsign="KICAS 1",
            package=SimpleNamespace(target=None),
            waypoints=[
                SimpleNamespace(
                    waypoint_type=FlightWaypointType.TAKEOFF,
                    position=SimpleNamespace(x=1000, y=1000),
                ),
                SimpleNamespace(
                    waypoint_type=FlightWaypointType.JOIN,
                    position=SimpleNamespace(x=4200, y=7300),
                ),
            ],
            cockpit_waypoint2=(4200, 7300),
        ),
    )
    generator = ReportingMetadataGenerator(MissionData(flights=[flight]), unit_map)
    generator.generate()
    lua_data = LuaData("dcsRetribution")
    generator.add_to(lua_data)
    return lua_data.create_operations_lua()


def test_generated_metadata_excludes_friendly_and_neutral_threats() -> None:
    unit_map = UnitMap()
    site_ids = {
        Player.BLUE: UUID("33333333-3333-3333-3333-333333333333"),
        Player.NEUTRAL: UUID("44444444-4444-4444-4444-444444444444"),
        Player.RED: UUID("55555555-5555-5555-5555-555555555555"),
    }
    threat_classes = (UnitClass.AAA, UnitClass.SHORAD, UnitClass.TANK)
    names_by_owner: dict[Player, list[str]] = {owner: [] for owner in site_ids}
    for owner, site_id in site_ids.items():
        site = SimpleNamespace(
            id=site_id,
            position=SimpleNamespace(x=1000, y=1000),
            control_point=SimpleNamespace(captured=owner),
            is_friendly=lambda to_player, current=owner: current == to_player,
        )
        for index, unit_class in enumerate(threat_classes, start=1):
            name = f"{owner.value} {unit_class.value}"
            names_by_owner[owner].append(name)
            theater_unit = cast(
                TheaterUnit,
                SimpleNamespace(
                    ground_object=site,
                    unit_type=SimpleNamespace(unit_class=unit_class),
                    id=index,
                    type=SimpleNamespace(id=f"{owner.value}-{unit_class.value}"),
                    is_anti_air=unit_class in {UnitClass.AAA, UnitClass.SHORAD},
                ),
            )
            unit_map.theater_objects[name] = TheaterUnitMapping(
                theater_unit, cast(Unit, SimpleNamespace(name=name, id=index))
            )

    generator = ReportingMetadataGenerator(MissionData(flights=[]), unit_map)
    generator.generate()
    lua_data = LuaData("dcsRetribution")
    generator.add_to(lua_data)
    metadata_lua = lua_data.create_operations_lua()

    assert set(generator.sites) == {site_ids[Player.RED]}
    hostile_units = generator.sites[site_ids[Player.RED]].units
    assert {unit.category for unit in hostile_units} == {"aaa", "sam", "armor"}
    for owner, names in names_by_owner.items():
        for name in names:
            assert (name in metadata_lua) == (owner == Player.RED)


@pytest.mark.parametrize(
    "interpreter", INTERPRETERS, ids=lambda value: Path(value).name
)
def test_generated_metadata_flows_through_reporting_and_kicas(
    tmp_path: Path, interpreter: str
) -> None:
    metadata_path = tmp_path / "generated_metadata.lua"
    metadata_path.write_text(generated_metadata_lua(), encoding="utf-8")
    # The configurator emits cockpit waypoint 2 (the second flight-plan point)
    # for the runtime proximity prompt; flights with fewer than two plan points
    # carry None and the generated keys are omitted.
    metadata_text = metadata_path.read_text(encoding="utf-8")
    assert 'waypoint2X = "4200"' in metadata_text
    assert 'waypoint2Z = "7300"' in metadata_text
    result = subprocess.run(
        [interpreter, str(HARNESS), str(metadata_path), str(REPORTING), str(KICAS)],
        capture_output=True,
        text=True,
        timeout=30,
        check=False,
    )
    assert (
        result.returncode == 0
    ), f"Lua harness failed:\n{result.stdout}\n{result.stderr}"
    assert "RECON-KICAS-INTEGRATED-OK" in result.stdout
