#!/usr/bin/env python3
"""Render Resources/ReleaseNotes.json for one version.

The same entry the app shows in its What's New window becomes the appcast description
Sparkle displays before installing, and the body of the GitHub release. Written once,
published three ways. A beta like 1.13.0-beta.2 without an entry uses the one for 1.13.0.

    release-notes.py <version> --format html      # appcast <description>
    release-notes.py <version> --format markdown  # GitHub release body

Exits non-zero when the version has no entry, which is what stops release.sh from
publishing a release nobody wrote notes for.
"""

import argparse
import html
import json
import pathlib
import sys

NOTES = pathlib.Path(__file__).resolve().parent.parent / "Resources" / "ReleaseNotes.json"


def entry_for(version):
    try:
        document = json.loads(NOTES.read_text())
    except (OSError, ValueError) as error:
        sys.exit(f"error: could not read {NOTES}: {error}")

    entries = {entry.get("version"): entry for entry in document.get("versions", [])}
    for name in [version, version.split("-beta.")[0]]:
        if name in entries:
            return entries[name]
    sys.exit(
        f"error: {NOTES.name} has no entry for {version}.\n"
        f"       Add one before releasing — it is what the What's New window, the\n"
        f"       update prompt, and the release page all show."
    )


def as_html(entry):
    lines = []
    if entry.get("headline"):
        lines.append(f"<p>{html.escape(entry['headline'], quote=False)}</p>")
    lines.append("<ul>")
    for highlight in entry.get("highlights", []):
        # quote=False: this is element text, not an attribute value, so escaping
        # apostrophes only makes the published feed harder to read.
        title = html.escape(highlight["title"], quote=False)
        detail = html.escape(highlight["detail"], quote=False)
        if detail:
            lines.append(f"  <li><b>{title}</b><br>{detail}</li>")
        else:
            lines.append(f"  <li>{title}</li>")
    lines.append("</ul>")
    return "\n".join(lines)


def as_markdown(entry):
    lines = []
    if entry.get("headline"):
        lines.append(entry["headline"])
        lines.append("")
    for highlight in entry.get("highlights", []):
        lines.append(f"{highlight['title']}.")
        if highlight["detail"]:
            lines.append(highlight["detail"])
        lines.append("")
    return "\n".join(lines).strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version")
    parser.add_argument("--format", choices=["html", "markdown"], default="markdown")
    arguments = parser.parse_args()

    entry = entry_for(arguments.version)
    if not entry.get("highlights"):
        sys.exit(f"error: the {arguments.version} entry lists no highlights")

    if arguments.format == "html":
        print(as_html(entry))
    else:
        print(as_markdown(entry))


if __name__ == "__main__":
    main()
