#!/usr/bin/env python3
"""Generate Warden's offline, packaged fragment banks.

The JSON source is keyed by voice role and stable fragment key. Dynamic callsigns,
unit names, and coordinates are selected by Lua and are never synthesized from
arbitrary display text at runtime. Piper and its voice models are optional
build-only inputs: ``--source`` can instead tempo-process an existing OGG bank.
Generated OGGs are mission resources.
"""

from __future__ import annotations

import argparse
import json
import math
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

import numpy as np
import soundfile  # type: ignore[import-untyped]
from numpy.typing import NDArray
from scipy.signal import resample_poly  # type: ignore[import-untyped]

ROOT = Path(__file__).resolve().parents[1]
PHRASES = ROOT / "resources/plugins/base/recon_kicas_audio_phrases.json"
OUTPUT = ROOT / "resources/plugins/base/SoundFiles"
MANIFEST = ROOT / "resources/plugins/base/recon_kicas_audio_durations.json"
SAMPLE_RATE = 24000
DEFAULT_SPEED = 1.5
DASH_DURATION = 0.35


def load_phrases() -> dict[str, dict[str, str]]:
    phrases: Any = json.loads(PHRASES.read_text(encoding="utf-8"))
    if not isinstance(phrases, dict) or set(phrases) != {
        "aircraft",
        "warden",
        "common",
    }:
        raise ValueError("phrase file must contain aircraft, warden, and common banks")
    for role, bank in phrases.items():
        if not isinstance(bank, dict) or not bank:
            raise ValueError(f"empty bank for {role}")
        for key, text in bank.items():
            if (
                not isinstance(key, str)
                or not key.isidentifier()
                or not isinstance(text, str)
                or not text.strip()
            ):
                raise ValueError(f"invalid fragment {role}:{key!r}")
    return phrases


def find_ffmpeg(explicit: Path | None = None) -> str:
    if explicit is not None:
        if not explicit.is_file():
            raise FileNotFoundError(f"FFmpeg executable not found: {explicit}")
        return str(explicit)
    discovered = shutil.which("ffmpeg")
    if discovered:
        return discovered
    try:
        import imageio_ffmpeg  # type: ignore[import-untyped]
    except ImportError as error:
        raise RuntimeError(
            "Tempo processing requires FFmpeg on PATH, --ffmpeg, or imageio-ffmpeg"
        ) from error
    return imageio_ffmpeg.get_ffmpeg_exe()


def read_mono(path: Path, resample: bool = True) -> NDArray[np.float32]:
    audio, rate = soundfile.read(path, dtype="float32", always_2d=True)
    if audio.shape[1] != 1 or not len(audio):
        raise ValueError(f"invalid mono audio: {path}")
    if rate != SAMPLE_RATE:
        if not resample:
            raise ValueError(f"expected {SAMPLE_RATE} Hz audio: {path}")
        divisor = math.gcd(rate, SAMPLE_RATE)
        audio = resample_poly(audio, SAMPLE_RATE // divisor, rate // divisor, axis=0)
    return audio


def change_tempo(
    audio: NDArray[np.float32], speed: float, ffmpeg: str
) -> NDArray[np.float32]:
    """Change duration with FFmpeg atempo, which preserves the input pitch."""
    if speed == 1:
        return audio
    if not np.any(audio):
        return np.zeros((round(len(audio) / speed), 1), dtype=audio.dtype)
    with tempfile.TemporaryDirectory(prefix="warden-tempo-") as temp:
        source = Path(temp) / "source.wav"
        processed = Path(temp) / "processed.wav"
        soundfile.write(source, audio, SAMPLE_RATE, format="WAV", subtype="FLOAT")
        subprocess.run(
            [
                ffmpeg,
                "-hide_banner",
                "-loglevel",
                "error",
                "-y",
                "-i",
                str(source),
                "-af",
                f"atempo={speed:.9g},aresample={SAMPLE_RATE}",
                "-ac",
                "1",
                "-c:a",
                "pcm_f32le",
                str(processed),
            ],
            check=True,
        )
        result = read_mono(processed)
    if not len(result):
        raise ValueError("FFmpeg produced empty audio")
    return result


def synthesize(text: str, model: Path, config: Path) -> NDArray[np.float32]:
    with tempfile.TemporaryDirectory(prefix="warden-audio-") as temp:
        wav = Path(temp) / "speech.wav"
        subprocess.run(
            [
                sys.executable,
                "-m",
                "piper",
                "--model",
                str(model),
                "--config",
                str(config),
                "--output_file",
                str(wav),
            ],
            input=(text + "\n").encode(),
            check=True,
        )
        return read_mono(wav)


def write_durations(durations: dict[str, float], manifest: Path) -> None:
    manifest.parent.mkdir(parents=True, exist_ok=True)
    manifest.write_text(
        json.dumps(durations, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )
    lua_entries = [
        "-- Generated by scripts/generate_recon_kicas_audio.py; do not edit.",
        "recon_kicas_audio_durations = {",
    ]
    for key, duration in sorted(durations.items()):
        lua_entries.append(f"    [{key!r}] = {duration:.9f},")
    lua_entries.append("}")
    manifest.with_suffix(".lua").write_text(
        "\n".join(lua_entries) + "\n", encoding="utf-8"
    )


def generate(
    aircraft_model: Path | None,
    aircraft_config: Path | None,
    warden_model: Path | None,
    warden_config: Path | None,
    output: Path,
    manifest: Path,
    overwrite: bool,
    source: Path | None = None,
    speed: float = DEFAULT_SPEED,
    ffmpeg_path: Path | None = None,
) -> None:
    if not math.isfinite(speed) or not 0.5 <= speed <= 2.0:
        raise ValueError("speed must be a finite number between 0.5 and 2.0")
    if source is not None and source.resolve() == output.resolve():
        raise ValueError("--source and --output must be different directories")
    if source is None and not all(
        (aircraft_model, aircraft_config, warden_model, warden_config)
    ):
        raise ValueError("Piper model and config paths are required without --source")

    phrases = load_phrases()
    models = {
        "aircraft": (aircraft_model, aircraft_config),
        "warden": (warden_model, warden_config),
    }
    jobs = []
    for role in ("aircraft", "warden"):
        for key, text in phrases[role].items():
            jobs.append((role, key, text))
        for key, text in phrases["common"].items():
            if key not in phrases[role]:
                jobs.append((role, key, text))

    targets = {
        (role, key): output / f"dr_warden_{role}_{key}.ogg" for role, key, _ in jobs
    }
    for target in targets.values():
        if target.exists() and not overwrite:
            raise FileExistsError(target)
    if source is not None:
        for role, key, _ in jobs:
            source_path = source / targets[(role, key)].name
            if not source_path.is_file():
                raise FileNotFoundError(source_path)

    output.mkdir(parents=True, exist_ok=True)
    ffmpeg = find_ffmpeg(ffmpeg_path) if speed != 1 else None
    durations: dict[str, float] = {}
    original_total = 0.0
    for role, key, text in jobs:
        target = targets[(role, key)]
        if source is not None:
            audio = read_mono(source / target.name)
        elif key == "dash":
            audio = np.zeros((round(SAMPLE_RATE * DASH_DURATION), 1), dtype="float32")
        else:
            model, config = models[role]
            assert model is not None and config is not None
            audio = synthesize(text, model, config)

        original_total += len(audio) / SAMPLE_RATE
        if key == "dash" and np.any(audio):
            raise ValueError(f"dash fragment is not silent: {role}:{key}")
        assert ffmpeg is not None or speed == 1
        audio = change_tempo(audio, speed, ffmpeg or "")

        soundfile.write(target, audio, SAMPLE_RATE, format="OGG", subtype="VORBIS")
        decoded = read_mono(target, resample=False)
        duration = len(decoded) / SAMPLE_RATE
        durations[f"{role}:{key}"] = duration
        print(f"{target}: {duration:.3f}s")

    write_durations(durations, manifest)
    if source is not None:
        generated_total = sum(durations.values())
        print(
            f"Processed {len(durations)} clips at {speed:g}x requested tempo; "
            f"measured aggregate speed-up: {original_total / generated_total:.6f}x"
        )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--aircraft-model", type=Path)
    parser.add_argument("--aircraft-config", type=Path)
    parser.add_argument("--warden-model", type=Path)
    parser.add_argument("--warden-config", type=Path)
    parser.add_argument(
        "--source",
        type=Path,
        help="existing OGG bank to process instead of running Piper",
    )
    parser.add_argument(
        "--speed",
        type=float,
        default=DEFAULT_SPEED,
        help="pitch-preserving tempo factor (default: %(default)s)",
    )
    parser.add_argument("--ffmpeg", type=Path, help="FFmpeg executable to use")
    parser.add_argument("--output", type=Path, default=OUTPUT)
    parser.add_argument("--manifest", type=Path, default=MANIFEST)
    parser.add_argument("--overwrite", action="store_true")
    args = parser.parse_args()
    try:
        generate(
            args.aircraft_model,
            args.aircraft_config,
            args.warden_model,
            args.warden_config,
            args.output,
            args.manifest,
            args.overwrite,
            source=args.source,
            speed=args.speed,
            ffmpeg_path=args.ffmpeg,
        )
    except (FileNotFoundError, RuntimeError, ValueError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
