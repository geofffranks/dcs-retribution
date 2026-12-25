"""Radio preset channel allocation tests for required and optional presets.

Required presets retain their channels when a radio is nearly full. Optional
tanker and divert presets use the remaining channels and are dropped without
displacing required assignments. Customized squadron presets bypass automatic
mission-frequency allocation.
"""

from types import SimpleNamespace
from typing import Any, cast

from game.missiongenerator.aircraft.flightdata import FlightData
from game.missiongenerator.missiondata import MissionData
from game.radio.channels import CommonRadioChannelAllocator, NoOpChannelAllocator


class _Frequency:
    """Identity-comparable stand-in for a RadioFrequency."""

    def __init__(self, name: str) -> None:
        self.name = name

    def __repr__(self) -> str:
        return self.name


AWACS = _Frequency("AWACS")
JTAC = _Frequency("JTAC")
TANKER = _Frequency("Tanker")


def make_flight(num_channels: int = 20, radio_presets: Any = None) -> Any:
    assigned: list[tuple[int, int, Any]] = []

    def assign_channel(radio_id: int, channel_id: int, frequency: Any) -> None:
        assigned.append((radio_id, channel_id, frequency))

    flight = cast(
        FlightData,
        SimpleNamespace(
            client_units=[SimpleNamespace(is_human=lambda: True)],
            squadron=SimpleNamespace(radio_presets=radio_presets),
            intra_flight_channel=_Frequency("intra-flight"),
            departure=SimpleNamespace(atc=_Frequency("departure ATC")),
            arrival=SimpleNamespace(atc=None),
            divert=None,
            package=SimpleNamespace(frequency=None),
            num_radio_channels=lambda radio_id: num_channels,
            assign_channel=assign_channel,
        ),
    )
    return flight, assigned


def make_mission_data(**overrides: Any) -> Any:
    values: dict[str, Any] = {
        "awacs": [],
        "jtacs": [],
        "tankers": [],
    }
    values.update(overrides)
    return cast(MissionData, SimpleNamespace(**values))


def test_required_and_optional_presets_use_sequential_channels() -> None:
    allocator = CommonRadioChannelAllocator(
        inter_flight_radio_index=2, intra_flight_radio_index=1
    )
    flight, assigned = make_flight()
    flight.package.frequency = _Frequency("package")
    flight.arrival = SimpleNamespace(atc=_Frequency("arrival ATC"))
    flight.divert = SimpleNamespace(atc=_Frequency("divert ATC"))
    mission_data = make_mission_data(
        awacs=[SimpleNamespace(freq=AWACS)],
        jtacs=[SimpleNamespace(freq=JTAC)],
        tankers=[SimpleNamespace(freq=TANKER)],
    )

    allocator.assign_channels_for_flight(flight, mission_data)

    assert assigned == [
        (1, 1, flight.intra_flight_channel),
        (2, 1, flight.departure.atc),
        (2, 2, AWACS),
        (2, 3, JTAC),
        (2, 4, flight.package.frequency),
        (2, 5, flight.arrival.atc),
        (2, 6, TANKER),
        (2, 7, flight.divert.atc),
    ]


def test_nearly_full_radio_drops_optional_not_required_presets() -> None:
    allocator = CommonRadioChannelAllocator(
        inter_flight_radio_index=2, intra_flight_radio_index=1
    )
    flight, assigned = make_flight(num_channels=3)
    flight.divert = SimpleNamespace(atc=_Frequency("divert ATC"))
    mission_data = make_mission_data(
        awacs=[SimpleNamespace(freq=AWACS)],
        jtacs=[SimpleNamespace(freq=JTAC)],
        tankers=[SimpleNamespace(freq=TANKER)],
    )

    allocator.assign_channels_for_flight(flight, mission_data)

    assert assigned == [
        (1, 1, flight.intra_flight_channel),
        (2, 1, flight.departure.atc),
        (2, 2, AWACS),
        (2, 3, JTAC),
    ]


def test_customized_squadron_presets_bypass_automatic_assignment() -> None:
    allocator = CommonRadioChannelAllocator(
        inter_flight_radio_index=2, intra_flight_radio_index=1
    )
    preset_frequency = _Frequency("squadron preset")
    flight, assigned = make_flight(radio_presets={"inter_flight": [preset_frequency]})
    mission_data = make_mission_data(
        awacs=[SimpleNamespace(freq=AWACS)],
        tankers=[SimpleNamespace(freq=TANKER)],
    )

    allocator.assign_channels_for_flight(flight, mission_data)

    assert assigned == [(2, 1, preset_frequency)]


def test_shared_radio_starts_inter_flight_presets_at_channel_two() -> None:
    allocator = CommonRadioChannelAllocator(
        inter_flight_radio_index=1, intra_flight_radio_index=1
    )
    flight, assigned = make_flight()
    mission_data = make_mission_data(tankers=[SimpleNamespace(freq=TANKER)])

    allocator.assign_channels_for_flight(flight, mission_data)

    assert assigned == [
        (1, 1, flight.intra_flight_channel),
        (1, 2, flight.departure.atc),
        (1, 3, TANKER),
    ]


def test_noop_allocator_assigns_nothing() -> None:
    flight, assigned = make_flight()

    NoOpChannelAllocator().assign_channels_for_flight(flight, make_mission_data())

    assert assigned == []
