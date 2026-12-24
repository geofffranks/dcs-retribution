"""Decoded asset, manifest, packaging, and runtime-contract checks."""

from __future__ import annotations
import importlib.util
import json
import shutil
from pathlib import Path

import numpy as np
import pytest
import soundfile

ROOT = Path(__file__).resolve().parents[1]
PLUGIN = ROOT / "resources/plugins/base"
SOUND = PLUGIN / "SoundFiles"
GENERATOR_PATH = ROOT / "scripts" / "generate_recon_kicas_audio.py"
SPEC = importlib.util.spec_from_file_location(
    "recon_kicas_audio_generator", GENERATOR_PATH
)
assert SPEC and SPEC.loader
generator = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(generator)


def test_fragment_banks_have_stable_keys_and_runtime_contract() -> None:
    banks = json.loads((PLUGIN / "recon_kicas_audio_phrases.json").read_text())
    assert set(banks) == {"aircraft", "warden", "common"}
    assert len(banks["common"]) >= 40
    for bank in banks.values():
        assert bank
        assert all(key.isidentifier() and text.strip() for key, text in bank.items())
    lua = (PLUGIN / "recon_kicas_audio.lua").read_text()
    assert "SetSenderUnitName" in lua
    assert "function recon_kicas_audio.exchange" in lua
    assert "logical.text" in lua and "logical.total" in lua
    assert "index==1 and logical.text or nil" in lua
    assert 'type(duration) ~= "number"' in lua
    assert 'dofile("l10n/DEFAULT/recon_kicas_audio_durations.lua")' not in lua
    assert "recon_kicas_audio_durations" in lua
    assert "function recon_kicas_audio.report_lines" in lua
    assert "0.5" not in lua
    assert "queue:Start(1, 0.01)" in lua


def test_every_generated_ogg_is_mono_24khz_and_matches_manifest() -> None:
    manifest = json.loads((PLUGIN / "recon_kicas_audio_durations.json").read_text())
    assets = sorted(SOUND.glob("dr_warden_*.ogg"))
    assert len(assets) == len(manifest)
    for asset in assets:
        role_key = asset.stem.removeprefix("dr_warden_").replace("_", ":", 1)
        data, rate = soundfile.read(asset, dtype="float32", always_2d=True)
        assert rate == 24000
        assert data.shape[1] == 1
        assert data.shape[0] > 0
        assert abs(data.shape[0] / rate - manifest[role_key]) <= 1 / rate


def test_packaged_bank_has_the_expected_tempo_reduction() -> None:
    manifest = json.loads((PLUGIN / "recon_kicas_audio_durations.json").read_text())
    original_total = 89.55320833333329
    assert sum(manifest.values()) == pytest.approx(original_total / 1.5, rel=0.02)
    assert manifest["aircraft:dash"] == pytest.approx(0.35 / 1.5, abs=1 / 24000)
    assert manifest["warden:dash"] == pytest.approx(0.35 / 1.5, abs=1 / 24000)


def test_package_resources_match_generated_assets_and_manifest() -> None:
    plugin = json.loads((PLUGIN / "plugin.json").read_text())
    packaged = set(plugin["otherResourceFiles"])
    expected = {str(path.relative_to(PLUGIN)) for path in SOUND.glob("dr_warden_*.ogg")}
    expected.add("recon_kicas_audio_durations.json")
    assert packaged == expected


def test_generated_lua_duration_artifact_matches_json_manifest() -> None:
    import re

    manifest = json.loads((PLUGIN / "recon_kicas_audio_durations.json").read_text())
    lua = (PLUGIN / "recon_kicas_audio_durations.lua").read_text()
    assert "recon_kicas_audio_durations = {" in lua
    entries = {
        match.group(2): float(match.group(3))
        for match in re.finditer(r"\[(['\"])([^'\"]+)\1\] = ([0-9.]+),", lua)
    }
    assert set(entries) == set(manifest)
    for key, value in entries.items():
        assert abs(value - manifest[key]) <= 1e-9


def test_plugin_load_order_keeps_existing_shared_queue_owner() -> None:
    plugin = json.loads((PLUGIN / "plugin.json").read_text())
    work_orders = [order["file"] for order in plugin["scriptsWorkOrders"]]
    assert work_orders.index("Moose.lua") < work_orders.index(
        "recon_kicas_audio_durations.lua"
    )
    assert work_orders.index("recon_kicas_audio_durations.lua") < work_orders.index(
        "recon_kicas_audio.lua"
    )
    assert work_orders.index("recon_kicas_audio.lua") < work_orders.index(
        "recon_reporting.lua"
    )
    assert work_orders.index("recon_reporting.lua") < work_orders.index("kicas.lua")


def test_atempo_shortens_speech_without_resampling_pitch() -> None:
    if shutil.which("ffmpeg") is None:
        pytest.importorskip("imageio_ffmpeg")
    rate = generator.SAMPLE_RATE
    time = np.arange(rate, dtype=np.float32) / rate
    tone = (0.25 * np.sin(2 * np.pi * 220 * time)).reshape(-1, 1)
    processed = generator.change_tempo(tone, 1.5, generator.find_ffmpeg())

    assert 0.6 < len(processed) / len(tone) < 0.75
    spectrum = np.abs(np.fft.rfft(processed[:, 0]))
    peak_hz = np.fft.rfftfreq(len(processed), 1 / rate)[spectrum.argmax()]
    assert abs(peak_hz - 220) < 2


def test_silent_fragments_are_shortened_by_the_exact_speed_factor() -> None:
    silence = np.zeros((generator.SAMPLE_RATE // 2, 1), dtype="float32")
    processed = generator.change_tempo(silence, 1.5, "")
    assert processed.shape == (generator.SAMPLE_RATE // 3, 1)
    assert not np.any(processed)


def test_existing_ogg_source_cannot_overwrite_its_input(tmp_path: Path) -> None:
    with pytest.raises(ValueError, match="must be different"):
        generator.generate(
            None,
            None,
            None,
            None,
            tmp_path,
            tmp_path / "durations.json",
            overwrite=True,
            source=tmp_path,
        )
