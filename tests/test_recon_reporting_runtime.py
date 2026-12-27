"""Validate per-client Recon behavior and serialized export compatibility.

The Lua harness exercises client isolation, deterministic menus and clustering,
stale-offer rejection, cross-site reports, submission lifecycle and health
refreshes, occupancy changes, check-in prompts, and finalization. These tests
assert the payload emitted through the bundled JSON encoder under both
supported Lua interpreters.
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


def test_targeted_sortie_participation_matrix(harness_output: dict[str, Any]) -> None:
    export = harness_output["participation"]
    sorties = {sortie["group"]: sortie["site"] for sortie in export["targeted_sorties"]}
    assert sorties == {
        "Flown landed": "site-a",
        "Airstart": "site-b",
        "AI only air": "site-a",
    }
    assert export["reports"] in ([], {})


def test_submitted_state_lifecycle_and_same_site_aggregation(
    harness_output: dict[str, Any],
) -> None:
    lifecycle = harness_output["lifecycle"]
    assert lifecycle["callback_sites"] == ["site-a", "site-a"]
    assert lifecycle["responses"] == 2

    initial_report = lifecycle["initial"]["reports"][0]
    assert initial_report["site"] == "site-a"
    assert initial_report["x"] == 1000
    assert initial_report["z"] == 2000
    assert initial_report["time"] == 100
    assert initial_report["flights"] == ["Recon 1", "Recon 2"]
    assert {unit["name"]: unit["type"] for unit in initial_report["units"]} == {
        "Alpha": "SA-8",
        "Beta": "ZSU",
    }

    assert lifecycle["rejoin_report_offer"] is False
    assert lifecycle["stale_callback_delta"] == 0
    assert lifecycle["refresh_dirty"] is True
    assert lifecycle["menu_churn"] == 0
    refreshed_report = lifecycle["refreshed"]["reports"][0]
    refreshed_units = {unit["name"]: unit for unit in refreshed_report["units"]}
    assert refreshed_units["Alpha"]["health"] == pytest.approx(0.25)

    final_report = lifecycle["final"]["reports"][0]
    final_units = {unit["name"]: unit for unit in final_report["units"]}
    assert final_report["time"] == 100
    assert final_units["Alpha"]["health"] == pytest.approx(0.25)
    assert final_units["Beta"]["alive"] is False
    assert "health" not in final_units["Beta"]
    assert lifecycle["responses"] == 2
    assert [sortie["group"] for sortie in lifecycle["final"]["targeted_sorties"]] == [
        "Recon 1"
    ]


def test_report_wire_content_and_response_locations(
    harness_output: dict[str, Any],
) -> None:
    unknown = harness_output["wire_unknown"]
    unknown_report = unknown["export"]["reports"][0]
    assert unknown_report["site"] == "site-b"
    assert unknown_report["x"] == 9000
    assert unknown_report["z"] == 8000
    assert unknown_report["time"] == 100
    assert [(unit["name"], unit["type"]) for unit in unknown_report["units"]] == [
        ("Cross", "unknown")
    ]
    assert unknown["response"]["line"] == "Warden – Red One – Contact Cross at AB04."
    assert unknown["response"]["reply"] == "Red One – Warden – Report received."
    assert unknown["response"]["unit"] == "Pilot One"

    upgraded = harness_output["wire_upgraded"]
    assert upgraded["identified_before_visual"] is False
    assert upgraded["identified_after_visual"] is True
    upgraded_report = upgraded["export"]["reports"][0]
    assert upgraded_report["site"] == "site-a"
    assert upgraded_report["x"] == 1000
    assert upgraded_report["z"] == 2000
    assert upgraded_report["time"] == 110
    assert {unit["name"]: unit["type"] for unit in upgraded_report["units"]} == {
        "Alpha": "SA-8",
        "Beta": "ZSU",
    }
    assert upgraded["response"]["line"] == "Warden – Red One – Contact Alpha at CZ43."
    assert upgraded["response"]["unit"] == "Pilot One"


def test_checkin_duplicate_suppression_and_empty_root_persistence(
    harness_output: dict[str, Any],
) -> None:
    checkin = harness_output["checkin"]
    assert checkin["text"] == (
        "Warden – Red One – Checking in for recon mission site-a.\n"
        "Red One – Warden – Cleared to proceed with mission as fragged. Happy hunting."
    )
    assert checkin["unit_name"] == "Pilot One"
    assert checkin["display_time"] == 20
    assert checkin["text_delta"] == 1
    assert checkin["duplicate_text_delta"] == 0
    assert checkin["text_after_checkin"] == checkin["text_after_prompt"] + 1
    assert checkin["text_after_repoll"] == checkin["text_before_repoll"]
    assert checkin["labels_after_checkin"] == ["Report nearest enemy units (2)"]
    assert checkin["labels_after_submit"] in ([], {})
    assert all(
        checkin[key]
        for key in (
            "root_after_contacts",
            "root_after_checkin",
            "root_after_submit",
            "root_after_repoll",
        )
    )
    assert checkin["poll_churn"] == 0


def test_waypoint_prompt_boundary_copy_duration_and_f10(
    harness_output: dict[str, Any],
) -> None:
    waypoint = harness_output["waypoint"]
    assert waypoint["outside_messages"] == 0
    assert waypoint["boundary_messages"] == 1
    assert waypoint["repeated_messages"] == 1
    assert waypoint["boundary_text"] == (
        "To check in, select F10 → Warden Intel - Red One → Check in with Warden."
    )
    assert waypoint["boundary_labels"] == ["Check in with Warden"]
    assert waypoint["boundary_slot_label"] == "Warden Intel - Red One"
    assert waypoint["checked_in_labels"] in ([], {})
    assert waypoint["checked_in_messages"] == 2
    assert waypoint["checkin_text"] == (
        "Warden – Red One – Checking in for recon mission site-a.\n"
        "Red One – Warden – Cleared to proceed with mission as fragged. Happy hunting."
    )
    assert waypoint["boundary_unit_id"] == waypoint["prompt_player_unit_id"]
    assert waypoint["boundary_display_time"] == 20
