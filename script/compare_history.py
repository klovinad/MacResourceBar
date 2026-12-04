"""Run from the repository root. Emit alternating optimized trials as JSON lines."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile


def compile_core(root, binary):
    files = sorted(path for directory in ("Models", "Utilities", "Services", "ViewModels")
                   for path in (root / "NetworkMenuMonitor" / directory).glob("*.swift"))
    subprocess.run(["swiftc", "-O", "-whole-module-optimization", "-parse-as-library",
                    *files, "script/measure_history.swift", "-o", binary], check=True)


def trial(binary, seconds, pair):
    result = json.loads(subprocess.check_output([binary, str(seconds)]))
    print(json.dumps(dict(result, version=binary.name, pair=pair)), flush=True)
    return result["checksum"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", help="Git revision with compatible history API")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        archive = root / "baseline.tar"
        subprocess.run(["git", "archive", "-o", archive, args.baseline, "NetworkMenuMonitor"], check=True)
        subprocess.run(["tar", "-xf", archive, "-C", root], check=True)
        a, b = root / "baseline", root / "current"
        compile_core(root, a)
        compile_core(Path.cwd(), b)
        for pair in range(1, 8):
            first, second = (a, b) if pair % 2 else (b, a)
            if trial(first, 18000, pair) != trial(second, 18000, pair):
                raise ValueError("Replay checksums differ")
        trial(b, 604800, None)


if __name__ == "__main__":
    main()
