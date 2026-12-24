"""Validate per-client Recon behavior and serialized export compatibility.

The Lua harness exercises client isolation, deterministic menus and clustering,
stale-offer rejection, cross-site reports, occupancy changes, and finalization.
These tests assert the payload emitted through the bundled JSON encoder under
both supported Lua interpreters.
"""

import json
import shutil
import subprocess
from pathlib import Path
from typing import Any

import pytest

REPO_ROOT = Path(__file__).parents[1]
HARNESS = REPO_ROOT / "tests" / "resources" / "lua" / "recon_reporting_harness.lua"
RUNTIME = REPO_ROOT / "resources" / "plugins" / "base" / "recon_reporting.lua"
JSON_LIB = REPO_ROOT / "resources" / "plugins" / "base" / "json.lua"
INTERPRETERS = [
    interpreter
    for name in ("lua", "luajit")
    if (interpreter := shutil.which(name)) is not None
]

pytestmark = pytest.mark.skipif(
    not INTERPRETERS,
    reason="no Lua interpreter available for the stub harness",
)


@pytest.fixture(
    scope="module",
    params=INTERPRETERS,
    ids=lambda value: Path(value).name,
)
def harness_output(request: pytest.FixtureRequest) -> dict[str, Any]:
    result = subprocess.run(
        [request.param, str(HARNESS), str(RUNTIME), str(JSON_LIB)],
        capture_output=True,
        text=True,
        timeout=30,
        check=False,
    )
    assert (
        result.returncode == 0
    ), f"Recon Lua harness failed:\nstdout: {result.stdout}\nstderr: {result.stderr}"
    return json.loads(result.stdout.strip().splitlines()[-1])


def test_cross_site_cluster_preserves_site_report_schema(
    harness_output: dict[str, Any],
) -> None:
    assert harness_output["ok"] is True
    export = harness_output["cross_site"]
    reports = export["reports"]
    assert [report["site"] for report in reports] == ["site-a", "site-b"]
    assert all(report["flights"] == ["Recon 1"] for report in reports)
    assert [[unit["name"] for unit in report["units"]] for report in reports] == [
        ["Alpha", "Beta"],
        ["Cross"],
    ]
    assert reports[0]["units"][0]["health"] == pytest.approx(0.5)
    assert export["targeted_sorties"] in ([], {})


def test_moved_aircraft_rejects_stale_offer_and_reclusters(
    harness_output: dict[str, Any],
) -> None:
    movement = harness_output["movement"]
    assert movement["stale_rejected"] is True
    assert movement["old_seed"] == "Alpha"
    assert movement["new_seed"] == "Beta"
    assert movement["generation_increased"] is True
    assert movement["submitted"] == ["Beta", "Cross"]


def test_static_contact_lookup_and_lifecycle(harness_output: dict[str, Any]) -> None:
    static = harness_output["static"]
    assert static["detected"] is True
    assert static["reported"] is True
    assert static["alive"] is True
    assert "health" not in static


def test_finalization_preserves_targeted_sortie_and_unknowns(
    harness_output: dict[str, Any],
) -> None:
    export = harness_output["final"]
    assert export["reports"] in ([], {})
    sorties = export["targeted_sorties"]
    assert len(sorties) == 1
    sortie = sorties[0]
    assert sortie["group"] == "Recon 1"
    assert sortie["site"] == "site-a"
    units = {unit["name"]: unit for unit in sortie["units"]}
    assert set(units) == {"Alpha", "Beta", "Chain", "Far", "Never Seen", "Static SAM"}
    assert units["Alpha"]["type"] == "SA-8"
    assert units["Beta"]["type"] == "ZSU"
    assert units["Far"]["type"] == "unknown"
    assert units["Never Seen"]["type"] == "unknown"
