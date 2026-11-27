"""Keep the bundled MOOSE API compatible with shipped mission plugins."""

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
MOOSE = ROOT / "resources" / "plugins" / "base" / "Moose.lua"


def test_moose_bundle_exposes_plugin_apis_and_initializes_database() -> None:
    source = MOOSE.read_text(encoding="utf-8")

    # Include the dispatcher and detection classes used by Intercept.
    for class_name in (
        "AI_A2A_DISPATCHER",
        "AIRBASE",
        "BASE",
        "DATABASE",
        "DETECTION_AREAS",
        "EVENT",
        "GROUP",
        "MESSAGE",
        "SET_GROUP",
        "SPAWN",
        "TIMER",
        "UNIT",
        "UTILS",
        "ZONE",
    ):
        assert re.search(rf"(?m)^{class_name}\s*=\s*\{{", source), class_name

    # The initial registrations feed group/unit lookups used by plugins.
    assert re.search(r"(?m)^_DATABASE\s*=\s*DATABASE:New\(\)", source)
    assert re.search(r"(?m)^_DATABASE:_RegisterCargos\(\)", source)
    assert re.search(r"(?m)^_DATABASE:_RegisterZones\(\)", source)
    assert re.search(r"(?m)^_DATABASE:_RegisterAirbases\(\)", source)
    assert re.search(r"(?m)^_SETTINGS\s*=\s*SETTINGS:Set\(\)", source)
