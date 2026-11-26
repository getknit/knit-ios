#!/usr/bin/env python3
"""
Speak the sample chats' voice notes with Kokoro-82M (Apache-2.0) and write them to App/SampleMedia (ADR 2026-11.9847).

The voices are synthetic on purpose, as knit-next's demo calls are (its .private/scripts/make-demo-voices.py): no
recording of a real person, and a licence that lets the clips ship in every build. Each clip is encoded as the iPhone's
recorder makes a note (ADR 2026-10.ue3y): AAC-LC in ADTS, mono, 16 kHz, 32 kbps constant.

Setup (once; the model is about 310 MB, kept out of the repo):
    V=~/.cache/knit-kokoro
    python3 -m venv "$V/venv" && "$V/venv/bin/pip" install kokoro-onnx soundfile
    curl -L -o "$V/kokoro-v1.0.onnx" \
        https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/kokoro-v1.0.onnx
    curl -L -o "$V/voices-v1.0.bin" \
        https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/voices-v1.0.bin
Run (from the repo root; needs ffmpeg):
    "$V/venv/bin/python" scripts/make-sample-voices.py --model "$V/kokoro-v1.0.onnx" --voices "$V/voices-v1.0.bin"
Keep CLIPS in step with DemoSpeech in Sources/KnitAppCore/Demo/DemoCast+Voice.swift.
"""

import argparse
import pathlib
import shutil
import subprocess
import sys
import tempfile

# DemoSpeech's raw value -> (Kokoro voice, speed, text). The voices are knit-next's for the same people: Sam is
# am_michael and Dani is bf_emma.
CLIPS = {
    "voice-bottle": ("am_michael", 1.05, "It's the blue one with all the stickers, right? I'll bring it to camp tonight."),
    "voice-headlamp": ("bf_emma", 1.0, "Bring a headlamp. It's dark on the trail until six, and the first mile is steep."),
}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--model", required=True)
    ap.add_argument("--voices", required=True)
    ap.add_argument("--repo", default=".")
    args = ap.parse_args()

    import espeakng_loader  # noqa: PLC0415 - only in the venv
    import soundfile as sf  # noqa: PLC0415
    from kokoro_onnx import EspeakConfig, Kokoro  # noqa: PLC0415

    # espeak-ng copies its data path into a buffer of about 160 bytes and silently falls back to the path its build baked
    # in when the copy is cut short, as a venv under a deep directory is. A copy at a short path keeps it whole.
    short = pathlib.Path.home() / ".cache" / "knit-espeak-data"
    if not (short / "phontab").exists():
        shutil.copytree(espeakng_loader.get_data_path(), short, dirs_exist_ok=True)
    kokoro = Kokoro(args.model, args.voices, espeak_config=EspeakConfig(data_path=str(short)))
    out = pathlib.Path(args.repo).resolve() / "App" / "SampleMedia"
    with tempfile.TemporaryDirectory() as scratch:
        for name, (voice, speed, text) in CLIPS.items():
            samples, rate = kokoro.create(text, voice=voice, speed=speed, lang="en-us")
            wav = pathlib.Path(scratch) / f"{name}.wav"
            sf.write(wav, samples, rate)
            aac = out / f"{name}.aac"
            # A quarter second of air either side, as a note held to a phone opens and closes, and a level a phone's
            # speaker plays clearly. -map_metadata -1 and -fflags +bitexact keep the encoder's name and any date out.
            command = ["ffmpeg", "-loglevel", "error", "-y", "-i", str(wav)]
            command += ["-af", "adelay=250|250,apad=pad_dur=0.25,loudnorm=I=-18:TP=-2"]
            command += ["-ar", "16000", "-ac", "1", "-c:a", "aac", "-profile:a", "aac_low", "-b:a", "32k"]
            command += ["-map_metadata", "-1", "-fflags", "+bitexact", "-f", "adts", str(aac)]
            subprocess.run(command, check=True)
            print(f"{aac.name}: {aac.stat().st_size} bytes  {voice}  \"{text}\"")
    return 0


if __name__ == "__main__":
    sys.exit(main())
