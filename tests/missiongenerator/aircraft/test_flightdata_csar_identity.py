"""Regression tests for the FlightData identity fields CSAR serialization reads.

generate_csar_data emits each client flight's DCS group name and each AI slot's
campaign pilot identity into the dcsRetribution CSAR table. Both fields are
produced by FlightGroupConfigurator.configure(); when the fields (or their
population) are missing, mission generation crashes with an AttributeError or
silently emits empty identities.

The tests drive the real configure() path — real pydcs group/units, real
radio/mission data registries, mock flight/plans following the established
pattern in test_ai_wingmen_unlimited_fuel.py — for a flight with a human pilot
in the lead slot and an AI wingman behind it. The returned FlightData is then
serialized through the real LuaGenerator.generate_csar_data, asserting the
client group name and AI pilot reach the Lua table while the human pilot does
not.
"""

from datetime import datetime, timedelta
from typing import Any
from unittest.mock import MagicMock
from types import SimpleNamespace

from dcs import Mission, Point
from dcs.countries import USA
from dcs.flyingunit import FlyingUnit
from dcs.helicopters import UH_1H
from dcs.point import MovingPoint
from dcs.terrain import Caucasus
from dcs.unitgroup import FlyingGroup

from game.ato import FlightType
from game.ato.flightplans.patrolling import (
    PatrollingFlightPlan,
    PatrollingLayout,
)
from game.ato.flightwaypoint import FlightWaypoint
from game.ato.flightwaypointtype import FlightWaypointType
from game.ato.flightmember import FlightMember
from game.ato.starttype import StartType
from game.missiongenerator.aircraft.flightgroupconfigurator import (
    FlightGroupConfigurator,
)
from game.missiongenerator.luagenerator import LuaData, LuaGenerator
from game.missiongenerator.missiondata import MissionData
from game.radio.datalink import DataLinkRegistry
from game.radio.radios import RadioRegistry
from game.radio.tacan import TacanRegistry
from game.squadrons import Pilot
from game.theater.player import Player
from game.utils import feet, knots, nautical_miles

NOW = datetime(2024, 5, 1, 9)
GROUP_NAME = "Enfield 1|15|7|UH-1H|"
HUMAN_PILOT_NAME = "Player One"
AI_PILOT_NAME = "Frank Ames"


def _terrain() -> Caucasus:
    return Caucasus()


def _wp(name: str, wtype: FlightWaypointType, x: float, y: float) -> FlightWaypoint:
    return FlightWaypoint(name, wtype, Point(x, y, _terrain()))


def _configure_flight_mock(flight: Any) -> None:
    """Shared mock-flight attributes for WaypointGenerator compatibility."""
    flight.manually_timed = False
    flight.manual_takeoff_time = None
    flight.unit_type.max_speed = knots(500)
    flight.unit_type.fuel_consumption = None


class _FakePatrolPlan(PatrollingFlightPlan[Any]):
    """Minimal concrete PatrollingFlightPlan, as in the fuel tests."""

    def __init__(self, tot: datetime) -> None:
        self._tot = tot
        self.flight = MagicMock()
        _configure_flight_mock(self.flight)

    @property
    def tot(self) -> datetime:
        return self._tot

    @property
    def patrol_duration(self) -> timedelta:
        return timedelta(minutes=30)

    @property
    def patrol_speed(self) -> Any:
        return knots(300)

    @property
    def engagement_distance(self) -> Any:
        return nautical_miles(10)

    def takeoff_time(self) -> datetime:
        return self._tot


def _patrol_plan() -> _FakePatrolPlan:
    plan = _FakePatrolPlan(NOW + timedelta(minutes=30))
    plan.layout = PatrollingLayout(
        departure=_wp("DEP", FlightWaypointType.TAKEOFF, 0, 0),
        custom_waypoints=[],
        arrival=_wp("ARR", FlightWaypointType.LANDING_POINT, 900, 0),
        divert=None,
        bullseye=_wp("BULL", FlightWaypointType.BULLSEYE, 1500, 0),
        nav_to=[],
        nav_from=[],
        patrol_start=_wp("RACETRACK START", FlightWaypointType.PATROL_TRACK, 500, 0),
        patrol_end=_wp("RACETRACK END", FlightWaypointType.PATROL, 700, 0),
    )
    return plan


def _flight(client_count: int) -> Any:
    flight = MagicMock()
    flight.flight_type = FlightType.TARCAP
    flight.client_count = client_count
    flight.is_helo = True
    for coalition in (flight.squadron.coalition, flight.coalition):
        settings = coalition.game.settings
        settings.ai_unlimited_fuel = False
        settings.ai_vertical_takoff_landing = False
        settings.ai_jettison_empty_tanks = False
        settings.silence_ai_radios = False
        settings.limit_ai_radios = False
        settings.never_delay_player_flights = False
        settings.plugins = {}
        coalition.doctrine.rtb_speed = knots(300)
        coalition.doctrine.escort_engagement_range = nautical_miles(10)
        coalition.doctrine.escort_spacing = feet(3000)
    flight.squadron.livery_set = None
    flight.squadron.use_livery_set = False
    flight.squadron.livery = None
    flight.squadron.coalition.faction.liveries_overrides = {}
    flight.unit_type.default_livery = None
    flight.manually_timed = False
    flight.manual_takeoff_time = None
    flight.start_type = StartType.WARM
    flight.departure.is_fleet = False
    flight.departure.dcs_airport = None
    flight.arrival.position = Point(900, 0, _terrain())
    flight.frequency = None
    flight.package.frequency = None
    flight.squadron.radio_presets = None
    flight.state.estimate_fuel.return_value = 0.9
    flight.flight_plan = _patrol_plan()
    flight.points = [
        _wp("DEP", FlightWaypointType.TAKEOFF, 0, 0),
        _wp("JOIN", FlightWaypointType.JOIN, 100, 0),
        _wp("RACETRACK START", FlightWaypointType.PATROL_TRACK, 500, 0),
        _wp("RACETRACK END", FlightWaypointType.PATROL, 700, 0),
        _wp("SPLIT", FlightWaypointType.SPLIT, 800, 0),
        _wp("ARR", FlightWaypointType.LANDING_POINT, 900, 0),
    ]
    flight.divert = None
    flight.custom_name = None
    return flight


def _generated_group_and_data() -> tuple[FlyingGroup[Any], Any]:
    group: FlyingGroup[Any] = FlyingGroup(1, name=GROUP_NAME)
    spawn = MovingPoint(Point(0, 0, _terrain()))
    spawn.name = "SPAWN"
    group.points.append(spawn)
    unit_names = [f"{GROUP_NAME} Pilot #1", f"{GROUP_NAME} Pilot #2"]
    for idx, name in enumerate(unit_names, start=1):
        group.add_unit(FlyingUnit(idx, name, UH_1H, _terrain(), USA()))

    human_pilot = Pilot(HUMAN_PILOT_NAME, player=True)
    ai_pilot = Pilot(AI_PILOT_NAME)
    members = [
        FlightMember(human_pilot, MagicMock()),
        FlightMember(ai_pilot, MagicMock()),
    ]
    for member, loadout in zip(members, members):
        member.loadout.pylons = {}
        member.loadout.pylon_settings = {}

    flight = _flight(client_count=1)
    _configure_flight_mock(flight)
    flight.iter_members.side_effect = lambda: iter(members)
    flight.roster = SimpleNamespace(
        members=members, iter_pilots=lambda: iter([human_pilot, ai_pilot])
    )

    game = MagicMock()
    game.settings.restrict_props_by_date = False
    game.settings.restrict_weapons_by_date = False

    flight_data = FlightGroupConfigurator(
        flight,
        group,
        game,
        Mission(_terrain()),
        NOW,
        RadioRegistry(),
        TacanRegistry(),
        DataLinkRegistry(),
        MissionData(),
        dynamic_runways={},
        use_client=True,
    ).configure()
    return group, flight_data


def test_configure_supplies_csar_identity_fields() -> None:
    group, flight_data = _generated_group_and_data()

    assert flight_data.group_name == GROUP_NAME
    assert flight_data.ai_pilot_names == {
        f"{GROUP_NAME} Pilot #2": AI_PILOT_NAME,
    }


def test_csar_serialization_carries_generated_identities() -> None:
    group, flight_data = _generated_group_and_data()

    game = MagicMock()
    game.settings.csar_enabled = True
    game.settings.csar_enabled_red = False
    game.settings.csar_rescue_ai_pilots = True
    game.settings.csar_require_open_doors = False
    game.settings.csar_player_hover_height = 20
    game.settings.csar_player_hover_distance = 10
    game.settings.csar_cluster_radius = 3000
    game.settings.csar_hover_extraction = True
    game.blue.player = Player.BLUE
    game.blue.downed_pilots = []
    game.blue.faction.country.id = 15
    game.red.player = Player.RED
    game.red.downed_pilots = []
    game.red.faction.country.id = 18

    mission_data = MissionData()
    mission_data.csar_pilot_templates = {}
    mission_data.csar_pilot_groups = {}
    mission_data.flights = [flight_data]

    generator = LuaGenerator.__new__(LuaGenerator)
    generator.game = game
    generator.mission_data = mission_data
    generator.radio_registry = RadioRegistry()

    lua_data = LuaData("dcsRetribution")
    generator.generate_csar_data(lua_data)
    serialized = lua_data.serialize()

    assert f'"{GROUP_NAME}"' in serialized
    assert f"{GROUP_NAME} Pilot #2" in serialized
    assert AI_PILOT_NAME in serialized
    assert HUMAN_PILOT_NAME not in serialized
    assert f"{GROUP_NAME} Pilot #1" not in serialized
