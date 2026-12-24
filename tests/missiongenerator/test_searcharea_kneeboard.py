"""Search-area kneeboard page content tests.

The page locates the rectangular assignment: exact center, the four
corners, and the box size. It must not include any target information,
because the search area is not derived from any target.
"""

from unittest.mock import MagicMock

import pytest
from dcs import Point
from dcs.terrain import Caucasus, Terrain

from game.ato import FlightType
from game.missiongenerator.kneeboard import SearchAreaTaskPage
from game.theater import KICAS_SEARCH_AREA_SIZE, RECON_SEARCH_AREA_SIZE, SearchArea
from game.utils import Distance

TERRAIN: Terrain = Caucasus()


def _area(role: FlightType, size: Distance) -> SearchArea:
    return SearchArea(
        "Test search area",
        Point(0, 0, TERRAIN),
        size,
        size,
        MagicMock(),
        role=role,
    )


def test_boundary_rows_locate_center_and_corners() -> None:
    area = _area(FlightType.KICAS, KICAS_SEARCH_AREA_SIZE)
    rows = SearchAreaTaskPage._boundary_rows(area)
    assert [row[0] for row in rows] == [
        "Center",
        "NE corner",
        "SE corner",
        "SW corner",
        "NW corner",
        "Box size",
    ]
    for row in rows[:-1]:
        assert isinstance(row[1], str)
        assert row[1]


def test_boundary_rows_report_box_size_by_role() -> None:
    recon = SearchAreaTaskPage._boundary_rows(
        _area(FlightType.RECON, RECON_SEARCH_AREA_SIZE)
    )
    assert recon[-1] == ["Box size", "50 NM x 50 NM"]
    kicas = SearchAreaTaskPage._boundary_rows(
        _area(FlightType.KICAS, KICAS_SEARCH_AREA_SIZE)
    )
    assert kicas[-1] == ["Box size", "30 NM x 30 NM"]
