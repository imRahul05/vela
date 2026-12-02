#!/usr/bin/env python3
"""Changelog helper for Vela (python3 stdlib only; run with `python3 -I`).

  changelog.py extract VERSION                print a version's section body (exit 2 if missing/empty)
  changelog.py generate VERSION --since TAG   build a section from merged PRs since TAG (needs `gh`)
  changelog.py check [--base REF]             CI: a version bump in Info.plist needs a CHANGELOG section
  changelog.py selftest                       run the built-in parser checks
"""
import argparse
import json
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CHANGELOG = os.path.join(ROOT, "CHANGELOG.md")
PLIST = "Resources/Info.plist"
REPO = os.environ.get("GITHUB_REPOSITORY", "imRahul05/vela")

HEADING = re.compile(r"^## \[(?P<ver>[^\]]+)\](?P<rest>.*)$")
LINK_REF = re.compile(r"^\[[^\]]+\]:\s+\S+")


def extract_section(text, version):
    """Return the body of `## [version]` (heading excluded), or None if the heading is absent."""
    lines = text.splitlines()
    start = None
    for i, line in enumerate(lines):
        m = HEADING.match(line)
        if m and m.group("ver") == version:
            start = i + 1
            break
    if start is None:
        return None
    body = []
    for line in lines[start:]:
        if line.startswith("## [") or LINK_REF.match(line):
            break
        body.append(line)
    return "\n".join(body).strip("\n").strip()


def read_changelog():
    with open(CHANGELOG, encoding="utf-8") as f:
        return f.read()


def cmd_extract(args):
    try:
        body = extract_section(read_changelog(), args.version)
    except OSError as e:
        print(f"cannot read CHANGELOG.md: {e}", file=sys.stderr)
        return 2
    if not body:
        print(f"no non-empty CHANGELOG section for {args.version}", file=sys.stderr)
        return 2
    print(body)
    return 0


def run(cmd):
    return subprocess.run(cmd, check=True, capture_output=True, text=True, cwd=ROOT).stdout


def pr_notes(pr):
    """Feature headings from a PR body's summary when present, else just the title."""
    body = pr.get("body") or ""
    heads = [m.group(1).strip() for m in re.finditer(r"^###\s+(.+)$", body, re.M)]
    skip = re.compile(r"test plan|verification|size impact|^sizes?$|what.s included", re.I)
    heads = [h for h in heads if not skip.search(h)]
    return heads


def build_generated(prs):
    lines = ["### Changes"]
    for pr in prs:
        lines.append(f"- {pr['title']} (#{pr['number']})")
        for h in pr_notes(pr):
            lines.append(f"  - {h}")
    return "\n".join(lines)


def cmd_generate(args):
    try:
        since = run(["git", "log", "-1", "--format=%cI", args.since]).strip()
        raw = run(["gh", "api", "--paginate", f"repos/{REPO}/pulls?state=closed&base=main&per_page=100"])
        # --paginate concatenates JSON arrays; decode them one after another.
        dec, idx, prs = json.JSONDecoder(), 0, []
        raw = raw.strip()
        while idx < len(raw):
            obj, end = dec.raw_decode(raw, idx)
            prs.extend(obj)
            idx = end
            while idx < len(raw) and raw[idx].isspace():
                idx += 1
    except (subprocess.CalledProcessError, OSError, ValueError) as e:
        print(f"generate failed: {e}", file=sys.stderr)
        return 1
    merged = [p for p in prs if p.get("merged_at") and p["merged_at"] > since]
    merged.sort(key=lambda p: p["merged_at"])
    if not merged:
        print(f"no merged PRs since {args.since}", file=sys.stderr)
        return 1
    print(build_generated(merged))
    return 0


def plist_version(text):
    m = re.search(r"<key>CFBundleShortVersionString</key>\s*<string>([^<]+)</string>", text)
    return m.group(1).strip() if m else None


def cmd_check(args):
    with open(os.path.join(ROOT, PLIST), encoding="utf-8") as f:
        cur = plist_version(f.read())
    if not cur:
        print(f"could not read version from {PLIST}", file=sys.stderr)
        return 1
    try:
        base = plist_version(run(["git", "show", f"{args.base}:{PLIST}"]))
    except subprocess.CalledProcessError:
        base = None
    if base == cur:
        print(f"version unchanged ({cur}); no changelog section required")
        return 0
    body = extract_section(read_changelog(), cur)
    if not body:
        print(
            f"Info.plist version changed ({base} -> {cur}) but CHANGELOG.md has no non-empty "
            f"'## [{cur}] - Unreleased' section. Add one.",
            file=sys.stderr,
        )
        return 1
    print(f"version {base} -> {cur}: CHANGELOG section present")
    return 0


SAMPLE = """# Changelog

## [2.0.0] - Unreleased

### Added
- New thing

## [1.9.0] - 2026-01-01

### Fixed
- Old thing

## [1.8.0] - 2025-12-01

## [1.7.0] - 2025-11-01
- Last

[2.0.0]: https://example.com/a
[1.9.0]: https://example.com/b
"""

PLIST_SAMPLE = "<dict><key>CFBundleShortVersionString</key>\n\t<string>1.10.0</string></dict>"


def cmd_selftest(_):
    failures = []

    def expect(name, got, want):
        if got != want:
            failures.append(f"{name}: got {got!r}, want {want!r}")

    expect("top", extract_section(SAMPLE, "2.0.0"), "### Added\n- New thing")
    expect("middle", extract_section(SAMPLE, "1.9.0"), "### Fixed\n- Old thing")
    expect("empty", extract_section(SAMPLE, "1.8.0"), "")
    expect("last stops at links", extract_section(SAMPLE, "1.7.0"), "- Last")
    expect("missing", extract_section(SAMPLE, "9.9.9"), None)
    expect("no prefix match", extract_section(SAMPLE, "1.9"), None)
    expect("plist", plist_version(PLIST_SAMPLE), "1.10.0")
    pr = {"number": 7, "title": "feat: x", "body": "## Summary\n### Hover\n- a\n### Test plan\n- b"}
    expect("pr heads", pr_notes(pr), ["Hover"])
    expect("pr fallback", pr_notes({"number": 1, "title": "t", "body": None}), [])
    expect("generated", build_generated([pr]), "### Changes\n- feat: x (#7)\n  - Hover")
    if failures:
        print("\n".join(failures), file=sys.stderr)
        return 1
    print("selftest: 10 checks passed")
    return 0


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    e = sub.add_parser("extract")
    e.add_argument("version")
    e.set_defaults(fn=cmd_extract)
    g = sub.add_parser("generate")
    g.add_argument("version")
    g.add_argument("--since", required=True)
    g.set_defaults(fn=cmd_generate)
    c = sub.add_parser("check")
    c.add_argument("--base", default="origin/main")
    c.set_defaults(fn=cmd_check)
    s = sub.add_parser("selftest")
    s.set_defaults(fn=cmd_selftest)
    args = p.parse_args()
    sys.exit(args.fn(args))


if __name__ == "__main__":
    main()
