#!/usr/bin/env python3
"""Refresh versions.json with the Eclipse Theia IDE releases.

Releases are discovered from the download.eclipse.org directory listing, which
is where the official binaries live. The theia-ide GitHub repository only has
a handful of rolling/pre-release "releases" and inconsistently named tags, so
it is not a reliable source.

Hashes are taken from the electron-builder update manifest (latest-linux.yml)
that is published next to every AppImage, so new versions are added without
downloading ~400 MB each. Nix verifies the hash on every fetch, and --verify
downloads everything again to cross-check.
"""

import argparse
import base64
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.request

MIN_VERSION = (1, 47, 0)

LISTING_URLS = [
    "https://download.eclipse.org/theia/ide/",
    "https://archive.eclipse.org/theia/ide/",
]

# Per system: (directory template, AppImage file name, update manifest name).
# The first directory that serves the file wins.
SOURCES = {
    "x86_64-linux": {
        "dirs": [
            "https://download.eclipse.org/theia/ide/{version}/linux/",
            "https://archive.eclipse.org/theia/ide/{version}/linux/",
        ],
        "file": "TheiaIDE.AppImage",
        "manifest": "latest-linux.yml",
    },
}

VERSION_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")
USER_AGENT = "eclipse-theia-flake-updater"
TIMEOUT = 60


def log(msg):
    print(msg, file=sys.stderr, flush=True)


def parse_version(v):
    m = VERSION_RE.match(v)
    return tuple(int(x) for x in m.groups()) if m else None


def http_get(url):
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:
        return resp.read().decode("utf-8", errors="replace")


def http_exists(url):
    req = urllib.request.Request(url, method="HEAD", headers={"User-Agent": USER_AGENT})
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:
            return resp.status == 200
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return False
        raise


def discover_versions():
    found = set()
    for listing in LISTING_URLS:
        try:
            html = http_get(listing)
        except urllib.error.HTTPError as e:
            # archive.eclipse.org only has the directory once releases get archived.
            if e.code != 404:
                log(f"warning: cannot read {listing}: {e}")
            continue
        except (urllib.error.URLError, TimeoutError) as e:
            log(f"warning: cannot read {listing}: {e}")
            continue
        for name in re.findall(r"href=['\"]/theia/ide/([^/'\"]+)/?['\"]", html):
            if parse_version(name):
                found.add(name)
    return found


def manifest_sha512(manifest_text, file_name):
    """Return the sha512 of file_name from an electron-builder update manifest."""
    current = None
    for raw in manifest_text.splitlines():
        line = raw.strip()
        if line.startswith("- url:"):
            current = line.split(":", 1)[1].strip()
        elif line.startswith("sha512:") and current == file_name:
            return line.split(":", 1)[1].strip()
        elif line.startswith("path:"):
            current = line.split(":", 1)[1].strip()
    return None


def sri_from_base64_sha512(b64):
    raw = base64.b64decode(b64, validate=True)
    if len(raw) != 64:
        raise ValueError("not a sha512 digest")
    return "sha512-" + base64.b64encode(raw).decode()


def nix_prefetch(url, hash_type):
    out = subprocess.run(
        [
            "nix",
            "--extra-experimental-features",
            "nix-command",
            "store",
            "prefetch-file",
            "--json",
            "--hash-type",
            hash_type,
            url,
        ],
        check=True,
        capture_output=True,
        text=True,
    ).stdout
    return json.loads(out)["hash"]


def hash_type_of(sri):
    return sri.split("-", 1)[0]


def resolve_source(version, system):
    """Find the URL and hash of a version for a system, or None if unavailable."""
    spec = SOURCES[system]
    for template in spec["dirs"]:
        base = template.format(version=version)
        url = base + spec["file"]
        try:
            if not http_exists(url):
                continue
        except (urllib.error.URLError, TimeoutError) as e:
            log(f"warning: {url}: {e}")
            continue
        sri = None
        try:
            b64 = manifest_sha512(http_get(base + spec["manifest"]), spec["file"])
            if b64:
                sri = sri_from_base64_sha512(b64)
        except (urllib.error.URLError, TimeoutError, ValueError) as e:
            log(f"warning: no usable {spec['manifest']} for {version}: {e}")
        if sri is None:
            log(f"prefetching {url}")
            sri = nix_prefetch(url, "sha512")
        return {"url": url, "hash": sri}
    return None


def load(path):
    if not os.path.exists(path):
        return {"latest": None, "versions": {}}
    with open(path) as f:
        return json.load(f)


def dump(path, data):
    versions = data["versions"]
    ordered = {
        v: {s: dict(sorted(versions[v][s].items())) for s in sorted(versions[v])}
        for v in sorted(versions, key=parse_version, reverse=True)
    }
    with open(path, "w") as f:
        json.dump({"latest": data["latest"], "versions": ordered}, f, indent=2)
        f.write("\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--file", default="versions.json", help="path to versions.json")
    parser.add_argument(
        "--verify",
        action="store_true",
        help="download every pinned binary and fail if a hash does not match",
    )
    parser.add_argument("--summary-file", help="write a markdown summary of the changes here")
    args = parser.parse_args()

    if not os.path.exists(args.file) and not os.path.exists("flake.nix"):
        sys.exit(f"error: {args.file} not found; run this from the repository root")

    data = load(args.file)
    versions = data["versions"]
    added = []

    available = sorted(
        (v for v in discover_versions() if parse_version(v) >= MIN_VERSION),
        key=parse_version,
    )
    if not available:
        sys.exit("error: no releases found, refusing to touch versions.json")

    for version in available:
        for system in SOURCES:
            if system in versions.get(version, {}):
                continue
            log(f"resolving {version} ({system})")
            source = resolve_source(version, system)
            if source is None:
                log(f"warning: no binary for {version} ({system}), skipping")
                continue
            versions.setdefault(version, {})[system] = source
            added.append(f"{version} ({system})")

    mismatches = []
    if args.verify:
        for version in sorted(versions, key=parse_version):
            for system, source in versions[version].items():
                log(f"verifying {version} ({system})")
                actual = nix_prefetch(source["url"], hash_type_of(source["hash"]))
                if actual != source["hash"]:
                    mismatches.append(f"{version} ({system}): expected {source['hash']}, got {actual}")

    linux = [v for v in versions if "x86_64-linux" in versions[v]]
    data["latest"] = max(linux, key=parse_version) if linux else None
    dump(args.file, data)

    summary = []
    if added:
        summary.append("Added Theia IDE versions:\n")
        summary += [f"- {a}" for a in added]
        summary.append(f"\nLatest: {data['latest']}")
    else:
        summary.append("No new Theia IDE versions.")
    text = "\n".join(summary) + "\n"
    print(text, end="")
    if args.summary_file:
        with open(args.summary_file, "w") as f:
            f.write(text)

    if mismatches:
        log("hash mismatches:\n" + "\n".join(mismatches))
        sys.exit(1)


if __name__ == "__main__":
    main()
