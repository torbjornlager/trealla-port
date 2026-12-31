"""Re-run matched local Web Prolog workloads against pinned source snapshots."""
import argparse
import csv
import shutil
import statistics
import subprocess
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
SWI = {"swi_old": "186146c9ef296b720119c36ea558888dd175b898",
       "swi": "b1eeb7dc774707933ee14b4ea380f5f0a4326dc6"}
TPL = {"port": None, "direct": "actors.patch", "span": "experiments/span.patch"}
GROUPS = {name: [*TPL, *SWI] for name in ("core", "live", "depth")}


def prepare(root, port, variants):
    for name, patch in variants.items():
        dest = root / name
        dest.mkdir()
        for file in port.glob("*.pl"):
            shutil.copyfile(file, dest / file.name)
        for change in ("source_text.patch", "toplevel_actors.patch", patch):
            if change:
                with (HERE / change).open() as f:
                    subprocess.run(["patch", "-p0", "-s"], cwd=dest, stdin=f, check=True)


def substitute(source, old, new):
    if source.count(old) != 1:
        raise ValueError(f"Check benchmark source at {old}")
    return source.replace(old, new)


def install(root, repo, rev, subdir, label=None):
    dest = root / (label or rev)
    dest.mkdir()
    with tempfile.TemporaryFile() as f:
        subprocess.run(["git", "-C", repo, "archive", rev, subdir], stdout=f, check=True)
        f.seek(0)
        subprocess.run(["tar", "-xf", "-"], cwd=dest, stdin=f, check=True)
    return dest / subdir


def setup(root, args, versions):
    dirs = {}
    if any(v in TPL for v in versions):
        port = install(root, args.port, "47b9e1db8996749b09c11a3932d3016a1c4f96cc", ".")
        prepare(root, port, {v: TPL[v] for v in versions if v in TPL})
    for v in versions:
        swi = v not in TPL
        dest = install(root, args.swi, SWI[v], "prolog", v) / "web_prolog" if swi else root / v
        dirs[v] = dest
        for name in ("busy", "contention", "bursts"):
            source = (HERE / (name + ".pl")).read_text()
            if swi:
                source = source.replace("'$monotonic_time'", "get_time")
                if name == "busy":
                    source = substitute(source, "spawn_runtime(", "spawn(")
                    source = substitute(source, ",'$entry_context'(caller)", "")
            (dest / (name + ".pl")).write_text(source)
    return dirs


def cases(group):
    if group == "live":
        for case in cases("core"):
            if case[0] in ("live_pattern", "live_predicate"):
                yield case
        return
    if group == "depth":
        for skip in (0, 1, 4, 8, 16, 32):
            yield f"key_{skip}_128", f"bursts:run(key,{skip},128,10)", "select_us drain_us", "burst_us"
        return
    for layout, p in (("shared", 1), ("shared", 8), ("separate", 8)):
        yield f"send_{layout}_{p}", f"contention:run({layout},queued,{p},{8192//p},0)", "send_ms total_ms", "send_ms"
    for shape in ("block", "pattern", "guard"):
        yield shape, f"busy:run(drain,{shape},8,1024,0,0)", "send_ms read_ms total_ms", "read_ms"
    yield "wide", "busy:run(drain,any,8,256,64,0)", "send_ms read_ms total_ms", "read_ms"
    for shape, skip in (("any", 0), ("pattern", 64), ("predicate", 64)):
        yield f"live_{shape}", f"busy:run(live,{shape},8,256,0,{skip})", "send_ms read_ms total_ms", "total_ms"
    for shape, skip, n, reps in (("predicate", 2, 2, 200), ("predicate", 8, 2, 200),
                                 ("key", 64, 128, 5), ("predicate", 64, 128, 5)):
        yield f"{shape}_{skip}_{n}", f"bursts:run({shape},{skip},{n},{reps})", "select_us drain_us", "burst_us"


def sample(args, dest, v, goal, fields):
    source = goal.split(":")[0] + ".pl"
    query = f"(({goal})->write(verified),nl,halt;halt(1))"
    if v in TPL:
        cmd = [args.tpl, "-q", "actors.pl", source, "-g", query + "."]
    else:
        cmd = [args.swipl, "-q", "-f", "none", "-s", source, "-g", query, "-t", "halt(1)"]
    r = subprocess.run(cmd, cwd=dest, timeout=90, capture_output=True, text=True)
    words = r.stdout.split()
    if (r.returncode or len(words) != len(fields.split()) + 1 or words[-1] != "verified"
            or "ERROR" in r.stderr or "Warning" in r.stderr):
        raise RuntimeError(f"{v} {goal}: exit {r.returncode}, {r.stdout[:800]} {r.stderr[:500]}")
    values = dict(zip(fields.split(), map(float, words[:-1])))
    if "select_us" in values:
        values["burst_us"] = values["select_us"] + values["drain_us"]
    return values


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tpl", type=Path)
    parser.add_argument("--swipl", default=shutil.which("swipl"))
    parser.add_argument("--port", type=Path, default=HERE.parents[2])
    parser.add_argument("--swi", type=Path, default=Path.home() / "swi-prolog-node")
    parser.add_argument("--group", choices=GROUPS, default="core")
    parser.add_argument("--repeats", type=int)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    args.tpl = args.tpl.resolve()
    versions = GROUPS[args.group]
    if args.repeats is None:
        args.repeats = len(versions) * 2
    if args.repeats < 1:
        parser.error("--repeats must be positive")
    if not args.output:
        suffix = "" if args.group == "core" else "_" + args.group
        args.output = Path("comparison" + suffix + ".csv")
    with tempfile.TemporaryDirectory(prefix="wp-compare-") as tmp, args.output.open("x") as f:
        dirs = setup(Path(tmp), args, versions)
        log = csv.writer(f, lineterminator="\n")
        log.writerow(["case", "goal", "trial", "position", "variant", "metric", "value"])
        for case, goal, fields, primary in cases(args.group):
            results = {v: [] for v in versions}
            for i in range(args.repeats):
                k = i % len(versions)
                order = versions[k:] + versions[:k]
                if (i // len(versions)) % 2:
                    order.reverse()
                for pos, v in enumerate(order):
                    values = sample(args, dirs[v], v, goal, fields)
                    for metric, val in values.items():
                        log.writerow([case, goal, i+1, pos+1, v, metric, val])
                    f.flush()
                    results[v].append(values[primary])
            print(case, primary, *(f"{v} {statistics.median(xs):.3f}" for v, xs in results.items()), flush=True)


if __name__ == "__main__":
    main()
