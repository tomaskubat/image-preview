#!/usr/bin/env python3
"""Run Image Preview's release thumbnail pipeline on temporary JPEG fixtures."""

import argparse
import json
import platform
import statistics
import subprocess
import tempfile
from pathlib import Path


COUNTS = (100, 1_000, 10_000)
REPEATS = 5
SCREENSHOTS = 280
SCREENSHOT_VIEWPORT = 56
SCREENSHOT_PIXELS = 320
MIB = 1024 * 1024


def command(*args: str) -> str:
    return subprocess.check_output(args, text=True).strip()


def describe(*args: str) -> str:
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    return result.stdout.strip() if result.returncode == 0 else "Unavailable"


def summary(numbers: list[float]) -> str:
    return f"{statistics.median(numbers):.2f} / {max(numbers):.2f}"


def positive_integer(value: str) -> int:
    number = int(value)
    if number < 1:
        raise argparse.ArgumentTypeError("expected a positive integer")
    return number


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("worker", type=Path, help="path to the optimized Swift benchmark executable")
    parser.add_argument("--viewport", type=positive_integer, default=30, help="visible cells (default: 30)")
    parser.add_argument("--max-pixels", type=positive_integer, default=512, help="thumbnail limit (default: 512)")
    options = parser.parse_args()
    worker = str(options.worker.resolve())

    print(f"macOS {platform.mac_ver()[0]} ({platform.machine()})")
    print(f"Mac model: {describe('sysctl', '-n', 'hw.model')}")
    print(f"Main display: {describe(worker, 'display')}")
    print(f"Viewport: {options.viewport} cells, thumbnail long edge at most {options.max_pixels} px")
    print(f"{REPEATS} optimized trials per folder. A cold trial starts a fresh process and application cache.")
    print("A warm trial returns from a neighboring folder in the same process. System cache follows normal OS behavior.")
    print("Times include folder listing and thumbnail delivery. UI rendering and scrolling are measured separately.")

    with tempfile.TemporaryDirectory(prefix="image-preview-benchmark-") as directory:
        print(describe("df", "-h", directory), flush=True)
        for count in COUNTS:
            with tempfile.TemporaryDirectory(prefix=f"{count}-", dir=directory) as fixture:
                info = json.loads(command(worker, "prepare", fixture, str(count)))
                print(
                    f"\n{count:,} JPEGs · {info['width']} × {info['height']} px · "
                    f"{info['minimumBytes']:,}–{info['maximumBytes']:,} bytes/file · "
                    f"{info['totalBytes'] / MIB:.1f} MiB total",
                    flush=True,
                )
                trials = [
                    json.loads(command(worker, "measure", fixture, str(count), str(options.viewport), str(options.max_pixels)))
                    for _ in range(REPEATS)
                ]
                print(f"{'Cache':<8} {'First (ms)':>18} {'Viewport (ms)':>18} (median / max)")
                for cache in ("cold", "warm"):
                    first = summary([trial[cache]["firstMilliseconds"] for trial in trials])
                    viewport = summary([trial[cache]["viewportMilliseconds"] for trial in trials])
                    print(f"{cache:<8} {first:>18} {viewport:>18}")
                peaks = [trial["peakRSSBytes"] / MIB for trial in trials]
                print(f"Peak process RSS per cold/return trial, MiB (median / max): {summary(peaks)}", flush=True)

        # Large RGBA PNGs cost a full decode per thumbnail. Returning to the top must not decode them again.
        with tempfile.TemporaryDirectory(prefix="screenshots-", dir=directory) as fixture:
            info = json.loads(command(worker, "prepare-screenshots", fixture, str(SCREENSHOTS)))
            print(
                f"\n{SCREENSHOTS} PNG screenshots with alpha · {info['width']} × {info['height']} px · "
                f"{info['minimumBytes']:,}–{info['maximumBytes']:,} bytes/file · {info['totalBytes'] / MIB:.1f} MiB total",
                flush=True,
            )
            print(f"Viewport: {SCREENSHOT_VIEWPORT} cells, thumbnail long edge at most {SCREENSHOT_PIXELS} px")
            trials = [
                json.loads(command(
                    worker, "scroll", fixture, str(SCREENSHOTS), str(SCREENSHOT_VIEWPORT), str(SCREENSHOT_PIXELS)
                ))
                for _ in range(REPEATS)
            ]
            for label, key in (
                ("First viewport", "firstViewportMilliseconds"),
                ("Whole folder, viewport by viewport", "wholeFolderMilliseconds"),
                ("Return to the first viewport", "returnMilliseconds"),
            ):
                print(f"{label + ' (ms)':<42} {summary([trial[key] for trial in trials]):>18} (median / max)")
            peaks = [trial["peakRSSBytes"] / MIB for trial in trials]
            print(f"Peak process RSS, MiB (median / max): {summary(peaks)}", flush=True)


if __name__ == "__main__":
    main()
