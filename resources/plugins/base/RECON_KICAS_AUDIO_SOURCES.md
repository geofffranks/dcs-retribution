# Warden radio fragment source and reproduction

`recon_kicas_audio_phrases.json` is the authoritative offline source for the
`aircraft`, `warden`, and `common` banks. The generator emits one mono 24 kHz
Vorbis OGG per stable fragment key as `dr_warden_<role>_<key>.ogg`. Piper is an
optional build-only input; the voice models are never packaged. Speech tempo is
changed offline with FFmpeg's pitch-preserving `atempo` filter (libsndfile,
NumPy, and SciPy are also build-only dependencies). Silent dash fragments are
shortened by the exact requested factor. `recon_kicas_audio_durations.json`
records the decoded duration of every processed clip and is consumed by
`recon_kicas_audio.lua`.

The original Piper synthesis used:

- `piper-tts==1.9.2`, PyPI arm64 wheel
  `piper_tts-1.9.2-cp39-abi3-macosx_11_0_arm64.whl`, SHA-256
  `447eb299213b9629ca89f453934ae73f7044693332ac7e3a353a4207974d5b55`.
- Hugging Face repository `rhasspy/piper-voices`, revision
  `f91ed70ea42ea6cd64ed84e69e1d005dade0b9d7`.
- Aircraft voice: [en_US/bryce/medium](https://huggingface.co/rhasspy/piper-voices/tree/f91ed70ea42ea6cd64ed84e69e1d005dade0b9d7/en/en_US/bryce/medium).
  Its model card says the dataset license is public domain. The model/config
  SHA-256 values are retained in the build record.
- Warden voice: [en_US/ljspeech/medium](https://huggingface.co/rhasspy/piper-voices/tree/f91ed70ea42ea6cd64ed84e69e1d005dade0b9d7/en/en_US/ljspeech/medium).
  Its model card says the LJ Speech dataset license is public domain. The
  model/config SHA-256 values are retained in the build record.

The currently packaged clips were produced by applying 1.5x offline tempo
processing to the original Piper-generated OGG bank, not by synthesizing them
directly at 1.5x. To reproduce that production path, first preserve the original
OGGs in a separate directory (for example, `ORIGINAL-OGG-BANK`), then run:

```text
python scripts/generate_recon_kicas_audio.py \
  --source ORIGINAL-OGG-BANK --speed 1.5 \
  --output resources/plugins/base/SoundFiles \
  --manifest resources/plugins/base/recon_kicas_audio_durations.json --overwrite
```

FFmpeg must be on `PATH`, supplied with `--ffmpeg /path/to/ffmpeg`, or installed
through the Python `imageio-ffmpeg` package. `--source` and `--output` must be
different directories so an already processed bank cannot be accelerated again
in place. Both duration manifests are regenerated from the decoded output OGGs;
the measured aggregate speed-up for the packaged bank is 1.485230x (89.553208
seconds of source audio becomes 60.295833 seconds).

To synthesize a new source bank instead, omit `--source` and supply all four
build-only model paths:

```text
python scripts/generate_recon_kicas_audio.py \
  --aircraft-model MODEL-BRYCE.onnx --aircraft-config MODEL-BRYCE.onnx.json \
  --warden-model MODEL-LJSPEECH.onnx --warden-config MODEL-LJSPEECH.onnx.json \
  --output ORIGINAL-OGG-BANK \
  --manifest ORIGINAL-OGG-BANK/recon_kicas_audio_durations.json --speed 1 --overwrite
```

Use `--speed 1` for that synthesis step, then apply the existing-OGG command
above. This keeps the original synthesis and the packaged tempo-processing step
distinct and reproducible.

The aircraft model supplies common fragments, callsigns, units, and locations;
the Warden model supplies Warden fixed fragments. The runtime resolves all
fragments before enqueueing either line, attaches the complete subtitle and
measured total duration only to the first fragment, and uses one shared AM
`RADIOQUEUE` with the generated relay unit as sender.
