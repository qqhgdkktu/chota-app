#!/usr/bin/env python3
"""Compare the release lock to GitHub and show the source diffs to integrate."""

import argparse
import concurrent.futures
import json
from pathlib import Path
import re
import subprocess
import sys


def check(component):
    url = f'https://api.github.com/repos/{component["repository"]}/releases/latest'
    try:
        payload = subprocess.check_output(
            ["/usr/bin/curl", "--fail", "--silent", "--show-error", "--max-time", "12", url],
            text=True,
        )
        release = json.loads(payload)
    except (subprocess.CalledProcessError, ValueError):
        return {**component, "error": "Could not read the upstream release."}
    current = component["version"]
    latest = release["tag_name"]
    return {
        **component,
        "latest": latest,
        "release": release["html_url"],
        "diff": f'https://github.com/{component["repository"]}/compare/{current}...{latest}'
        if current != latest else None,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--candidate", type=Path, help="Write proposed Handy/RecognizeMe pins to a new lock file")
    args = parser.parse_args()
    lock = Path(__file__).with_name("upstreams.json")
    settings = json.loads(lock.read_text())
    components = settings["components"]
    with concurrent.futures.ThreadPoolExecutor(max_workers=len(components)) as executor:
        results = list(executor.map(check, components))
    print(json.dumps(results, indent=2, ensure_ascii=False))
    if any("error" in result for result in results):
        return 1
    if args.candidate:
        for component, result in zip(components, results, strict=True):
            if component["id"] in {"handy", "recognizeme"}:
                latest = result["latest"]
                if not re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", latest):
                    raise SystemExit(f"Review unexpected upstream tag: {latest}")
                version = lambda tag: tuple(map(int, tag.removeprefix("v").split(".")))
                if version(latest) > version(component["version"]):
                    component["version"] = latest
            elif result["diff"]:
                print(f'Source review required: {result["diff"]}', file=sys.stderr)
        with args.candidate.open("x") as file:
            json.dump(settings, file, indent=2, ensure_ascii=False)
            file.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
