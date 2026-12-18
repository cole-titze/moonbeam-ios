#!/usr/bin/env python3
"""Check the libraries Moonbeam bundles against known vulnerabilities.

Nothing else scans these: the prebuilt static libraries in libs/ (FreeRDP,
SDL2, FFmpeg, opus), the Swift packages in Package.resolved (OpenSSL and
friends) and the git submodules. Versions are read from the repo itself (the
version headers, the strings compiled into the .a files, Package.resolved,
the submodule commits), so the check follows every library bump.

Two sources, because neither covers everything:
  - OSV (api.osv.dev), queried by the exact upstream commit. Good for
    OpenSSL and FFmpeg, but weeks behind on FreeRDP.
  - GitHub repository security advisories, compared against the version.
    FreeRDP, SDL and most Swift packages publish theirs there first.

Exits 1 if anything is found. Writes a table to $GITHUB_STEP_SUMMARY when set.
Needs GITHUB_TOKEN (or GH_TOKEN) for the GitHub API.
"""

import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RESOLVED = ROOT / "VoidLink.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
TOKEN = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")


def http_json(url, body=None, want_next=False):
    headers = {"Accept": "application/vnd.github+json", "User-Agent": "moonbeam-library-advisories"}
    if TOKEN and url.startswith("https://api.github.com/"):
        headers["Authorization"] = f"Bearer {TOKEN}"
    data = None
    if body is not None:
        data = json.dumps(body).encode()
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=headers)
    with urllib.request.urlopen(req, timeout=60) as resp:
        data = json.load(resp)
        if not want_next:
            return data
        m = re.search(r'<([^>]+)>;\s*rel="next"', resp.headers.get("Link", ""))
        return data, m.group(1) if m else None


def github_commit(repo, ref):
    """Full commit SHA for a tag, branch or short SHA."""
    return http_json(f"https://api.github.com/repos/{repo}/commits/{ref}")["sha"]


def osv_by_commit(commit):
    ids, token = set(), None
    while True:
        body = {"commit": commit}
        if token:
            body["page_token"] = token
        resp = http_json("https://api.osv.dev/v1/query", body)
        for v in resp.get("vulns", []):
            if not v.get("withdrawn"):
                ids.add(v["id"])
                ids.update(a for a in v.get("aliases", []) if a.startswith("GHSA-"))
        token = resp.get("next_page_token")
        if not token:
            return ids


def vtuple(v):
    nums = re.findall(r"\d+", v)
    return tuple(int(n) for n in nums[:4]) if nums else None


def in_range(version, spec):
    """True if version matches a GHSA range like '>= 3.0.0, < 3.34.0';
    None if the range is free text ("N/A", "3.27.1 and HEAD")."""
    ver = vtuple(version)
    for part in spec.split(","):
        m = re.match(r"\s*(<=|>=|<|>|=)?\s*v?([\w.\-]+)\s*$", part)
        if not m:
            return None
        op, bound = m.group(1) or "=", vtuple(m.group(2))
        if bound is None:
            return None
        ok = {"<": ver < bound, "<=": ver <= bound, ">": ver > bound,
              ">=": ver >= bound, "=": ver == bound}[op]
        if not ok:
            return False
    return True


def is_patched(version, patched):
    """patched_versions lists one fix per branch ("2.11.8, 3.5.0"): use this
    version's major branch, else the lowest fix."""
    fixes = [vtuple(p) for p in patched.split(",") if vtuple(p)]
    if not fixes:
        return False
    ver = vtuple(version)
    same = [f for f in fixes if f[0] == ver[0]]
    return ver >= min(same or fixes)


def github_advisories(repo, version):
    """Published repository advisories whose range covers version, and those
    whose range is free text (listed as warnings to read by hand)."""
    found, unclear = {}, []
    url = f"https://api.github.com/repos/{repo}/security-advisories?state=published&per_page=100"
    while url:
        try:
            batch, url = http_json(url, want_next=True)
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return found, unclear
            raise
        for adv in batch:
            if adv.get("withdrawn_at"):
                continue
            for vuln in adv.get("vulnerabilities") or [{}]:
                rng = (vuln.get("vulnerable_version_range") or "").strip()
                patched = (vuln.get("patched_versions") or "").strip()
                if not re.search(r"\d", patched):  # "N/A"
                    patched = ""
                # Ranges are often open-ended (">= 2.0.0") with the fix only in
                # patched_versions, so both have to say "affected"
                affected = in_range(version, rng) if rng else bool(patched)
                if affected is None and not patched:
                    unclear.append(f"{adv['ghsa_id']} (range \"{rng}\"): {adv.get('summary', '')}")
                    break
                if affected is not False and not is_patched(version, patched):
                    found[adv["ghsa_id"]] = adv.get("cve_id")
                    break
    return found, unclear


def read(path):
    return (ROOT / path).read_text(errors="replace")


def first_match(pattern, text, what):
    m = re.search(pattern, text)
    if not m:
        sys.exit(f"Could not find the {what} version ({pattern})")
    return m


def binary_string(path, pattern, what):
    return first_match(pattern, (ROOT / path).read_bytes().decode("latin-1"), what)


def libraries():
    """(name, version shown, GitHub repo, version for advisories, commit or None)."""
    libs = []

    v = first_match(r'FREERDP_VERSION_FULL\s+"([\d.]+)"',
                    read("libs/FreeRDP/include/freerdp3/freerdp/version.h"), "FreeRDP").group(1)
    libs.append(("FreeRDP", v, "FreeRDP/FreeRDP", v, github_commit("FreeRDP/FreeRDP", v)))

    h = read("libs/SDL2/include/SDL_version.h")
    v = ".".join(first_match(rf"define SDL_{k}\s+(\d+)", h, "SDL2").group(1)
                 for k in ("MAJOR_VERSION", "MINOR_VERSION", "PATCHLEVEL"))
    libs.append(("SDL2", v, "libsdl-org/SDL", v, github_commit("libsdl-org/SDL", f"release-{v}")))

    short = binary_string("libs/FFmpeg/lib/iOS/libavutil.a",
                          r"FFmpeg version N-\d+-g([0-9a-f]+)", "FFmpeg").group(1)
    libs.append(("FFmpeg", f"N-…-g{short}", "FFmpeg/FFmpeg", None, github_commit("FFmpeg/FFmpeg", short)))

    v = binary_string("libs/opus/lib/iOS/libopus.a", r"libopus (\d+\.\d+(?:\.\d+)?)", "opus").group(1)
    libs.append(("opus", v, "xiph/opus", v, github_commit("xiph/opus", f"v{v}")))

    for pin in json.loads(RESOLVED.read_text())["pins"]:
        m = re.search(r"github\.com/([^/]+/[^/.]+)", pin["location"])
        if not m:
            continue
        repo, ver, rev = m.group(1), pin["state"].get("version"), pin["state"]["revision"]
        if repo.lower() == "krzyzanowskim/openssl-package":
            # Binary xcframework wrapper: 3.3.2000 is OpenSSL 3.3.2 (build 000)
            a, b, c = (int(x) for x in ver.split("."))
            v = f"{a}.{b}.{c // 1000}"
            libs.append((f"OpenSSL (OpenSSL-Package {ver})", v, "openssl/openssl", v,
                         github_commit("openssl/openssl", f"openssl-{v}")))
        else:
            libs.append((repo.split("/")[1], ver or rev[:10], repo, ver, rev))

    tree = subprocess.run(["git", "-C", str(ROOT), "ls-tree", "-r", "HEAD"],
                          capture_output=True, text=True, check=True).stdout
    for line in tree.splitlines():
        meta, path = line.split("\t", 1)
        mode, kind, sha = meta.split()
        if kind == "commit":
            libs.append((f"{path} (submodule)", sha[:10], None, None, sha))
    return libs


def main():
    rows, warnings, total = [], [], 0
    for name, shown, repo, version, commit in libraries():
        ids = osv_by_commit(commit) if commit else set()
        if repo and version:
            found, unclear = github_advisories(repo, version)
            warnings += [f"{name} {shown}: {u}" for u in unclear]
            for ghsa, cve in found.items():
                if not (cve and cve in ids):
                    ids.add(ghsa)
        ids = sorted(ids)
        total += len(ids)
        print(f"{name} {shown}: {len(ids)} known" + (f" — {' '.join(ids)}" if ids else ""))
        listed = ", ".join(ids[:15]) + (f", … ({len(ids) - 15} more in the log)" if len(ids) > 15 else "")
        rows.append(f"| {name} | {shown} | {len(ids)} | {listed or '—'} |")

    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a") as f:
            f.write("## Bundled library advisories\n\n| Library | Version | Known | IDs |\n|---|---|---|---|\n")
            f.write("\n".join(rows) + "\n")
            if warnings:
                f.write("\n### Advisories with no usable version range (read by hand)\n\n")
                f.write("\n".join(f"- {w}" for w in warnings) + "\n")
    for w in warnings:
        print(f"::warning title=Advisory with no version range::{w}")
    if total:
        print(f"\n{total} known vulnerabilities in bundled libraries", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
