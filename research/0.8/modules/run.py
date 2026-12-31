"""Replay the bounded module-lifetime workload with a specified Trealla build."""
from pathlib import Path
import argparse
import os
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tpl", type=Path, help="Trealla executable with sibling library/")
    parser.add_argument("output", type=Path, help="new file for combined output")
    args = parser.parse_args()
    tpl = args.tpl.resolve(strict=True)
    lib = tpl.parent / "library"
    if not (lib / "builtins.pl").is_file():
        parser.error("missing matching Trealla library")
    with tempfile.TemporaryDirectory() as tmp:
        for folder in (HERE.parents[2], HERE):
            for source in folder.glob("*.pl"):
                shutil.copyfile(source, Path(tmp) / source.name)
        with args.output.open("xb") as log:
            result = subprocess.run(
                [tpl, "-q", "watched.pl", "-g", "(outcomes(1800,32,500)->halt;halt(1))."],
                env=dict(os.environ, TPL_LIBRARY_PATH=str(lib)), cwd=tmp,
                stdout=log, stderr=subprocess.STDOUT, timeout=240)
    markers = [f"at({n})" for n in range(100, 1801, 100)]
    markers += ["writer_done", "done(outcomes,1800,32,500)"]
    if result.returncode or args.output.read_text().splitlines() != markers:
        raise SystemExit(f"Unexpected workload output or exit {result.returncode}. See {args.output}")
    print("All checkpoints, writer join and completion marker observed.")


if __name__ == "__main__":
    main()
